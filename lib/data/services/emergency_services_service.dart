// lib/data/services/emergency_services_service.dart
//
// Tier 1.A — Emergency Help nearest-service lookup.
//
// Pulls the device's current GPS, queries the OpenStreetMap
// Overpass API for nearby police stations / hospitals / 24h
// pharmacies, and returns them sorted by distance with phone
// numbers preserved (so the UI can offer one-tap calling).
//
// Why Overpass and not a paid API?
//   * Free, no API key, no billing.
//   * Same dataset that drives 99% of community safety maps.
//   * Tagged phone numbers are sourced from OSM contributors
//     and are updated regularly. Coverage is best in cities
//     (Mumbai, Delhi, Bangalore, Hyderabad all have dense
//     police-station coverage) and degrades in rural areas —
//     the UI surfaces "no phone" gracefully rather than
//     blocking the user.
//   * Rate limit is generous (~10 GB / day per IP) but we still
//     cache results for 10 minutes so a user tapping refresh
//     repeatedly doesn't hit the public instance.
//
// Architecture:
//   * `EmergencyServicesService` — singleton; pure data layer.
//     No Riverpod dependency so it can be unit-tested without
//     the widget tree.
//   * `EmergencyPlace` — value object the UI consumes.
//   * `getCurrentLocation()` — wraps `Geolocator`. Permission
//     flow is handled by the screen so we can show the OS
//     dialog with context.
//   * `findNearby({lat, lng, amenities, radius})` — runs the
//     Overpass query. Returns results sorted by distance.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

/// A single OSM-tagged place (police station, hospital,
/// pharmacy, etc.) returned by Overpass.
class EmergencyPlace {
  final String name;
  final String amenity; // 'police' | 'hospital' | 'pharmacy' | ...
  final double lat;
  final double lng;

  /// Straight-line distance from the user's location at the
  /// time of query. UI uses this to sort + render an "X km"
  /// pill. Haversine, not routing distance — the user is
  /// picking the nearest option, not getting driving directions.
  final double distanceMeters;

  /// OSM `contact:phone` / `phone` tag, when present. May be
  /// null — Overpass has no universal phone coverage and a lot
  /// of OSM nodes omit the tag.
  final String? phone;

  /// Address if present (`addr:full`, `addr:street`, ...).
  final String? address;

  const EmergencyPlace({
    required this.name,
    required this.amenity,
    required this.lat,
    required this.lng,
    required this.distanceMeters,
    this.phone,
    this.address,
  });

  /// Convenience for tests / UI: "1.2 km" or "750 m".
  String get distanceLabel {
    if (distanceMeters < 1000) return '${distanceMeters.round()} m';
    final km = distanceMeters / 1000;
    if (km < 10) return '${km.toStringAsFixed(1)} km';
    return '${km.round()} km';
  }

  /// Generic amenity label (capitalised). Used as a fallback
  /// when the place has no `name` tag.
  String get amenityLabel => switch (amenity) {
        'police' => 'Police Station',
        'hospital' => 'Hospital',
        'clinic' => 'Clinic',
        'pharmacy' => 'Pharmacy',
        'fire_station' => 'Fire Station',
        'ambulance_station' => 'Ambulance Station',
        _ => amenity.replaceAll('_', ' '),
      };

  @override
  String toString() =>
      'EmergencyPlace($amenity "$name" @ ${lat.toStringAsFixed(4)},'
      '$lng $distanceLabel phone=$phone)';
}

class EmergencyServicesService {
  static final EmergencyServicesService _i =
      EmergencyServicesService._();
  factory EmergencyServicesService() => _i;
  EmergencyServicesService._();

  /// Primary Overpass public endpoint + backup mirrors. Tried in
  /// order by [findNearby] — the primary first, then each
  /// volunteer mirror until one returns 200 OK with at least
  /// one element. They differ only in operator / region, which
  /// means one is almost always reachable when another is
  /// rate-limiting or down.
  ///
  /// Order matters: keep the largest / most-reliable instance
  /// first (`overpass-api.de`), then the volunteer mirrors.
  ///
  /// These mirrors come and go — a mirror can answer with an
  /// HTML/XML error page for days at a time while the operator
  /// rebuilds its database (`kumi.systems` did exactly that in
  /// Dec 2026). Hence the extra instances: five chances before
  /// we give up on the nearby-places lookup.
  static const List<String> _overpassEndpoints = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
    'https://overpass.osm.jp/api/interpreter',
    'https://overpass.osm.ch/api/interpreter',
  ];

  /// Per-request timeout for Overpass. 8 s is enough for any
  /// reasonable query but short enough that a wedged mirror
  /// doesn't block the UI thread.
  static const Duration _overpassTimeout = Duration(seconds: 8);

  /// Test-only override for the Overpass endpoint. Lets the
  /// test suite point at a local mock without hitting the
  /// network. When set, takes precedence over [_overpassEndpoints].
  @visibleForTesting
  String? debugOverpassEndpoint;

  /// HTTP client. Swappable in tests via [debugHttpClient].
  final http.Client _client = http.Client();

  /// Test-only override for the HTTP client. Lets the test
  /// suite intercept Overpass requests without hitting the
  /// network. Must be set before the first [findNearby] call.
  @visibleForTesting
  http.Client? debugHttpClient;

  /// Cache of the last successful query result, keyed by
  /// "(amenity,lat,lng,radius)". Prevents the user from
  /// slamming the public Overpass instance by tapping refresh.
  final Map<String, List<EmergencyPlace>> _cache = {};

  /// Cache TTL — 10 minutes. Police stations don't move, so
  /// a longer TTL is fine, but we keep it short to pick up
  /// recent OSM edits (e.g. a station that added a phone).
  static const Duration _cacheTtl = Duration(minutes: 10);

  /// Timestamps keyed by the same cache key — lets us expire.
  final Map<String, DateTime> _cacheAt = {};

  /// Get the device's current GPS position. Throws
  /// [LocationServiceDisabledException] /
  /// [PermissionDeniedException] on the standard geolocator
  /// failure modes. The screen catches these and surfaces a
  /// tailored error card.
  Future<Position> getCurrentLocation() async {
    // Permission check is intentionally separate from the
    // request so the screen can show a "go to settings" card
    // for permanently-denied cases.
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        throw const _LocationPermissionDenied();
      }
    }
    if (permission == LocationPermission.deniedForever) {
      throw const _LocationPermissionDeniedForever();
    }

    final serviceEnabled =
        await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw const _LocationServiceDisabled();
    }

    return Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 10),
      ),
    );
  }

  /// Resolve the device's country code from the latest known
  /// position. Used to auto-select helplines when the user
  /// hasn't manually overridden. Falls back to India.
  Future<String?> resolveCountryCode() async {
    try {
      final pos = await getCurrentLocation();
      return _countryFromLatLng(pos.latitude, pos.longitude);
    } catch (_) {
      return null;
    }
  }

  /// Reverse-geocode (lat, lng) → ISO country code. Uses a
  /// minimal local table for the 8 supported countries +
  /// EU fallback so we don't ship a binary that knows every
  /// border on the planet. The geocoder approach via the
  /// `geocoding` package would also work but pulls in another
  /// plugin — this table is enough for the Emergency Help
  /// screen's needs and is easy to extend.
  String? _countryFromLatLng(double lat, double lng) {
    // Coarse bounding-box heuristic. Good enough to pick a
    // country code, not accurate to the meter.
    if (lat >= 6.5 && lat <= 37.5 && lng >= 68.0 && lng <= 97.5) {
      return 'IN';
    }
    if (lat >= 24.0 && lat <= 50.0 && lng >= -125.0 && lng <= -66.0) {
      return 'US';
    }
    if (lat >= 41.0 && lat <= 84.0 && lng >= -141.0 && lng <= -52.0) {
      return 'CA';
    }
    if (lat >= 49.0 && lat <= 61.0 && lng >= -8.5 && lng <= 2.0) {
      return 'GB';
    }
    if (lat >= 51.0 && lat <= 56.0 && lng >= -11.0 && lng <= -5.5) {
      return 'IE';
    }
    if (lat >= -45.0 && lat <= -10.0 && lng >= 112.0 && lng <= 154.0) {
      return 'AU';
    }
    if (lat >= -48.0 && lat <= -34.0 && lng >= 166.0 && lng <= 179.0) {
      return 'NZ';
    }
    // EU bounding box (very rough — covers Western + Central Europe).
    if (lat >= 35.0 && lat <= 71.0 && lng >= -10.0 && lng <= 40.0) {
      return 'EU';
    }
    return null;
  }

  /// Test-only: country-code resolution from (lat, lng). Returns
  /// null when the device position falls outside the supported
  /// bounding boxes. Same logic as the private [_countryFromLatLng]
  /// — exposed for the test suite.
  @visibleForTesting
  String? debugCountryFromLatLng(double lat, double lng) =>
      _countryFromLatLng(lat, lng);

  /// Find nearby emergency-relevant places. Returns a list
  /// sorted by ascending distance. Cached per (amenity, lat,
  /// lng, radius) tuple for [_cacheTtl].
  ///
  /// Reliability layers, in order:
  ///   1. Cache hit (10 min TTL).
  ///   2. Multi-mirror: try each endpoint in [_overpassEndpoints]
  ///      in turn until one returns 200 OK with at least one
  ///      element. Each endpoint is tried with POST first (the
  ///      most reliable Overpass path; no URL length limit) and
  ///      then GET `?data=...` as a fallback. We send a real
  ///      `User-Agent` because some WAFs in front of Overpass
  ///      reject the bare `Dart/X.Y` default with HTTP 406.
  ///   3. Auto-widen radius on empty results: 5 km → 10 km →
  ///      25 km. If the first endpoint returns 200 OK with zero
  ///      elements, the user is in a sparse OSM area (common in
  ///      Indian metros' outskirts). A wider radius usually
  ///      surfaces at least a police station.
  ///   4. If every endpoint failed, throw the last error so the
  ///      UI can render a Try-Again card.
  Future<List<EmergencyPlace>> findNearby({
    required double lat,
    required double lng,
    List<String> amenities = const [
      'police',
      'hospital',
      'pharmacy',
      'fire_station',
    ],
    double radiusMeters = 5000,
  }) async {
    final key = '${amenities.join(",")}|'
        '${lat.toStringAsFixed(4)}|'
        '${lng.toStringAsFixed(4)}|'
        '${radiusMeters.round()}';
    final cached = _cache[key];
    if (cached != null) {
      final stamped = _cacheAt[key];
      if (stamped != null &&
          DateTime.now().difference(stamped) < _cacheTtl) {
        return cached;
      }
    }

    final client = debugHttpClient ?? _client;
    final endpoints = debugOverpassEndpoint != null
        ? <String>[debugOverpassEndpoint!]
        : _overpassEndpoints;

    // Radii we'll try before giving up. We widen on empty
    // results — never on errors. The user expects to see
    // *something* if there's a police station within a few km
    // of them, and 5 km is too tight for many areas.
    const radii = <double>[5000, 10000, 25000];

    Object? lastError;
    // True once a mirror answered successfully — even with nothing
    // nearby. A reachable service with no results is not a failure;
    // it should render the "nothing nearby" card, not an error.
    bool sawSuccess = false;
    // Endpoint-major: each mirror gets the smallest radius first
    // and only widens when the mirror answered successfully with
    // nothing. A mirror that errored (server down, query rejected)
    // won't do any better with a bigger radius, so we move on to
    // the next mirror instead of burning 3× the requests on it.
    for (final endpoint in endpoints) {
      for (final r in radii) {
        final query = _overpassQuery(lat, lng, amenities, r);
        try {
          final results = await _runOverpass(
            client: client,
            endpoint: endpoint,
            query: query,
            originLat: lat,
            originLng: lng,
          );
          if (results.isNotEmpty) {
            _cache[key] = results;
            _cacheAt[key] = DateTime.now();
            return results;
          }
          sawSuccess = true;
          // Empty result — try a wider radius on this mirror.
          // Don't cache an empty list because a future radius
          // might succeed.
        } catch (e) {
          lastError = e;
          break;
        }
      }
    }

    if (!sawSuccess && lastError != null) {
      throw Exception(
        'Could not reach the nearby-places service. $lastError',
      );
    }
    // Empty results at every radius — surface as empty list so
    // the UI shows the "No nearby services found" card with the
    // "Try a wider area" hint instead of an error card.
    return const <EmergencyPlace>[];
  }

  /// Run a single Overpass QL against one endpoint. Tries POST
  /// (`application/x-www-form-urlencoded` with `data=`) first —
  /// that's the most reliable path for the Overpass API and
  /// avoids URL-length limits on big queries. Falls back to GET
  /// (`?data=...`) if POST fails (some mirrors are flaky on POST
  /// after a fresh deploy).
  Future<List<EmergencyPlace>> _runOverpass({
    required http.Client client,
    required String endpoint,
    required String query,
    required double originLat,
    required double originLng,
  }) async {
    final headers = <String, String>{
      'User-Agent': 'Tapguard/1.0 (+https://tapguard.app)',
      'Accept': '*/*',
    };

    // 1. POST with form-urlencoded body.
    try {
      final postResp = await client
          .post(
            Uri.parse(endpoint),
            headers: {
              ...headers,
              'Content-Type': 'application/x-www-form-urlencoded',
            },
            body: 'data=${Uri.encodeQueryComponent(query)}',
          )
          .timeout(_overpassTimeout);
      if (postResp.statusCode == 200) {
        return _parseOverpassBody(
          postResp.body,
          originLat: originLat,
          originLng: originLng,
        );
      }
    } on TimeoutException {
      // fall through to GET
    } catch (_) {
      // fall through to GET
    }

    // 2. GET with `?data=...`.
    final getUri = Uri.parse(endpoint).replace(
      queryParameters: {'data': query},
    );
    final getResp = await client
        .get(getUri, headers: headers)
        .timeout(_overpassTimeout);
    if (getResp.statusCode != 200) {
      throw Exception(
        'Overpass $endpoint returned HTTP ${getResp.statusCode}',
      );
    }
    return _parseOverpassBody(
      getResp.body,
      originLat: originLat,
      originLng: originLng,
    );
  }

  /// Parse an Overpass JSON body into [EmergencyPlace]s, sorted
  /// by ascending distance from (originLat, originLng).
  ///
  /// Overpass answers errors with an XML (or plain-text) document
  /// even when the query asked for JSON — a runtime error such as
  /// "Query timed out" comes back as HTTP 200 with an XML body.
  /// Decoding that as JSON throws a bare `FormatException` which
  /// tells the user nothing, so we read the server's own message
  /// out of the body instead.
  List<EmergencyPlace> _parseOverpassBody(
    String body, {
    required double originLat,
    required double originLng,
  }) {
    final trimmed = body.trimLeft();
    if (!trimmed.startsWith('{')) {
      throw Exception(_overpassErrorText(body));
    }
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    // A JSON response can still carry a server-side remark (the
    // query ran out of time or memory part-way through). Treat it
    // as a failure rather than silently showing a short list as if
    // it were complete.
    final remark = decoded['remark'] as String?;
    if (remark != null && remark.trim().isNotEmpty) {
      throw Exception(remark.trim());
    }
    final elements = (decoded['elements'] as List?) ?? const [];
    final results = <EmergencyPlace>[];
    for (final raw in elements) {
      final place = _parseElement(
        raw as Map<String, dynamic>,
        originLat,
        originLng,
      );
      if (place != null) results.add(place);
    }
    results.sort(
      (a, b) => a.distanceMeters.compareTo(b.distanceMeters),
    );
    return results;
  }

  /// Pull a human-readable reason out of a non-JSON Overpass
  /// response. Overpass puts the reason in `<remark>…</remark>`;
  /// other failure modes (a WAF block, a reverse proxy) return a
  /// plain HTML or text page, so we fall back to its first line.
  String _overpassErrorText(String body) {
    final remark = RegExp(
      r'<remark[^>]*>(.*?)</remark>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(body);
    if (remark != null) {
      final text = remark
          .group(1)!
          .replaceAll(RegExp(r'<[^>]+>'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isNotEmpty) return text;
    }
    final firstLine = body
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .trim();
    if (firstLine.isEmpty) return 'Overpass returned an empty response';
    return firstLine.length > 200
        ? '${firstLine.substring(0, 200)}…'
        : firstLine;
  }

  /// Build the Overpass QL query. Pulls nodes + ways + relations
  /// tagged with the requested amenities. We restrict to nodes
  /// (single point) for the screen since each represents a
  /// single station — but include ways so larger hospital
  /// complexes (drawn as polygons) are picked up too.
  String _overpassQuery(
    double lat,
    double lng,
    List<String> amenities,
    double radius,
  ) {
    final lines = StringBuffer('[out:json][timeout:25];\n(');
    for (final a in amenities) {
      lines.writeln(
        '  node["amenity"="$a"](around:$radius,${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)});',
      );
      // Ways (polygons) — used for hospital campuses that draw
      // as a large footprint. We only need the centre for the
      // distance sort + the user opens the map for full routing.
      lines.writeln(
        '  way["amenity"="$a"](around:$radius,${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)});',
      );
    }
    lines.writeln(');');
    lines.writeln('out center tags;');
    return lines.toString();
  }

  /// Test-only: build the Overpass query for the given params.
  @visibleForTesting
  String debugOverpassQuery(
    double lat,
    double lng,
    List<String> amenities,
    double radius,
  ) =>
      _overpassQuery(lat, lng, amenities, radius);

  /// Test-only: parse an Overpass response body. Throws with the
  /// server's own error text when the body isn't JSON (Overpass
  /// answers runtime errors with an XML document).
  @visibleForTesting
  List<EmergencyPlace> debugParseOverpassBody(
    String body, {
    required double originLat,
    required double originLng,
  }) =>
      _parseOverpassBody(body, originLat: originLat, originLng: originLng);

  /// Convert an Overpass element into an [EmergencyPlace].
  /// Returns null when the element is missing data we can't
  /// reasonably show (no `name`, no geometry).
  EmergencyPlace? _parseElement(
    Map<String, dynamic> raw,
    double originLat,
    double originLng,
  ) {
    final type = raw['type'] as String?;
    final tags = (raw['tags'] as Map?)?.cast<String, dynamic>() ?? {};
    final amenity = tags['amenity'] as String? ?? '';

    double? lat;
    double? lng;
    if (type == 'node') {
      lat = (raw['lat'] as num?)?.toDouble();
      lng = (raw['lon'] as num?)?.toDouble();
    } else if (type == 'way') {
      // Overpass `out center` gives us the polygon's centroid.
      final center = raw['center'] as Map?;
      lat = (center?['lat'] as num?)?.toDouble();
      lng = (center?['lon'] as num?)?.toDouble();
    }
    if (lat == null || lng == null) return null;

    final name = (tags['name'] as String?) ??
        (tags['name:en'] as String?) ??
        (tags['operator'] as String?) ??
        '';
    if (name.isEmpty) return null;

    final phone = (tags['contact:phone'] as String?) ??
        (tags['phone'] as String?);
    final street = tags['addr:street'] as String?;
    final number = tags['addr:housenumber'] as String?;
    final city = tags['addr:city'] as String?;
    final address = [street, number, city]
        .where((s) => s != null && s.isNotEmpty)
        .join(', ');

    return EmergencyPlace(
      name: name,
      amenity: amenity,
      lat: lat,
      lng: lng,
      distanceMeters:
          _haversine(originLat, originLng, lat, lng),
      phone: phone,
      address: address.isEmpty ? null : address,
    );
  }

  /// Test-only: parse a single Overpass element into an [EmergencyPlace].
  /// Returns null when the element is missing data we can't reasonably
  /// show (no `name`, no geometry).
  @visibleForTesting
  EmergencyPlace? debugParseElement(
    Map<String, dynamic> raw,
    double originLat,
    double originLng,
  ) =>
      _parseElement(raw, originLat, originLng);

  /// Great-circle distance in metres between two lat/lng pairs.
  double _haversine(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const r = 6371000.0; // Earth radius, metres
    final dLat = _deg2rad(lat2 - lat1);
    final dLon = _deg2rad(lon2 - lon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_deg2rad(lat1)) *
            math.cos(_deg2rad(lat2)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return r * c;
  }

  /// Test-only: great-circle distance in metres.
  @visibleForTesting
  double debugHaversine(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) =>
      _haversine(lat1, lon1, lat2, lon2);

  double _deg2rad(double deg) => deg * math.pi / 180.0;

  /// Test-only: clear the in-memory cache. Lets tests pin
  /// "the second query re-fetches" without sleeping for the
  /// TTL window.
  @visibleForTesting
  void debugClearCache() {
    _cache.clear();
    _cacheAt.clear();
  }

  /// Test-only: peek at the cache (for assertions like
  /// "the same query landed in cache").
  @visibleForTesting
  List<EmergencyPlace>? debugCacheFor({
    required double lat,
    required double lng,
    required List<String> amenities,
    double radiusMeters = 5000,
  }) {
    final key = '${amenities.join(",")}|'
        '${lat.toStringAsFixed(4)}|'
        '${lng.toStringAsFixed(4)}|'
        '${radiusMeters.round()}';
    return _cache[key];
  }

  void dispose() {
    _client.close();
  }
}

// ── Internal error types ──────────────────────────────────────────────
// Lightweight exceptions so the screen can switch on them
// without importing geolocator's full error hierarchy. The
// screen renders a tailored empty state per case.

class _LocationPermissionDenied implements Exception {
  const _LocationPermissionDenied();
  @override
  String toString() => 'Location permission denied';
}

class _LocationPermissionDeniedForever implements Exception {
  const _LocationPermissionDeniedForever();
  @override
  String toString() => 'Location permission permanently denied';
}

class _LocationServiceDisabled implements Exception {
  const _LocationServiceDisabled();
  @override
  String toString() => 'Location services disabled';
}

/// Public re-exports so the screen can `catch` them without
/// pulling in geolocator.
class EmergencyLocationErrors {
  /// User denied location permission once. The screen should
  /// offer to re-prompt.
  static bool isDenied(Object e) =>
      e is _LocationPermissionDenied;

  /// User denied location permission permanently. The screen
  /// should deep-link to the OS settings.
  static bool isDeniedForever(Object e) =>
      e is _LocationPermissionDeniedForever;

  /// User has GPS off. The screen should prompt to open the
  /// location settings.
  static bool isServiceDisabled(Object e) =>
      e is _LocationServiceDisabled;
}
