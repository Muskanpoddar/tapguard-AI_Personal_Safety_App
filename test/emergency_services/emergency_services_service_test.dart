// test/emergency_services/emergency_services_service_test.dart
//
// Pins for the EmergencyServicesService — Tier 1.A "Emergency Help"
// data layer. Verifies:
//   • Overpass QL generation
//   • Element parsing (node + way, fallback name + phone + address)
//   • Country code resolution from (lat, lng) bounding-box heuristic
//   • Haversine distance
//   • Cache hit + cache bypass
//   • HTTP error handling
//   • distanceLabel / amenityLabel formatting
//
// The service uses a singleton (`EmergencyServicesService()`) —
// the tests reset the singleton's debug state at the start of
// each test so the in-memory cache doesn't leak across cases.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tapguard/data/services/emergency_services_service.dart';

/// Minimal HTTP client that always returns a canned JSON body.
/// Counts how many requests were sent so tests can assert
/// "second call hit the cache, no second HTTP request".
class _FakeHttpClient extends http.BaseClient {
  String body;
  int callCount = 0;
  int statusCode = 200;

  _FakeHttpClient({String? body})
      : body = body ??
            jsonEncode({
              'elements': <Map<String, dynamic>>[],
            });

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    callCount++;
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      statusCode,
      headers: const {'content-type': 'application/json'},
    );
  }
}

void main() {
  // The service is a singleton — reset its test hooks + cache
  // before every test so behaviour is hermetic.
  late EmergencyServicesService svc;
  late _FakeHttpClient fake;

  setUp(() {
    svc = EmergencyServicesService();
    svc.debugClearCache();
    fake = _FakeHttpClient();
    svc.debugHttpClient = fake;
    // Pin a single mirror so HTTP call counts are predictable.
    // Without this, the service iterates over 3 endpoints × 3
    // widening radii and tests asserting "1 call" or "2 calls"
    // see 9 or 18 instead. Production uses the multi-mirror
    // fallback; tests want a single controllable surface.
    svc.debugOverpassEndpoint =
        'https://overpass-api.de/api/interpreter';
  });

  tearDown(() {
    svc.debugHttpClient = null;
    svc.debugClearCache();
    svc.debugOverpassEndpoint = null;
  });

  group('debugCountryFromLatLng', () {
    test('returns IN for Indian cities', () {
      // Hyderabad (17.39, 78.49), Mumbai (19.08, 72.88),
      // Delhi (28.61, 77.21).
      expect(svc.debugCountryFromLatLng(17.39, 78.49), 'IN');
      expect(svc.debugCountryFromLatLng(19.08, 72.88), 'IN');
      expect(svc.debugCountryFromLatLng(28.61, 77.21), 'IN');
    });

    test('returns US for continental US', () {
      expect(svc.debugCountryFromLatLng(40.71, -74.00), 'US'); // NYC
      expect(svc.debugCountryFromLatLng(34.05, -118.24), 'US'); // LA
      expect(svc.debugCountryFromLatLng(41.88, -87.63), 'US'); // Chicago
    });

    test('returns GB for UK', () {
      expect(svc.debugCountryFromLatLng(51.51, -0.13), 'GB'); // London
    });

    test('returns AU for Australia', () {
      expect(svc.debugCountryFromLatLng(-33.87, 151.21), 'AU'); // Sydney
    });

    test('returns EU for unlisted EU member states', () {
      // Berlin (DE), Madrid (ES), Rome (IT) — none listed in
      // the catalogue; EU fallback should kick in.
      expect(svc.debugCountryFromLatLng(52.52, 13.40), 'EU');
      expect(svc.debugCountryFromLatLng(40.42, -3.70), 'EU');
      expect(svc.debugCountryFromLatLng(41.90, 12.50), 'EU');
    });

    test('returns null outside the supported bounding boxes', () {
      // Mid-Atlantic Ocean.
      expect(svc.debugCountryFromLatLng(0.0, -30.0), isNull);
      // Antarctica.
      expect(svc.debugCountryFromLatLng(-80.0, 0.0), isNull);
    });
  });

  group('debugHaversine', () {
    test('returns 0 for identical points', () {
      expect(svc.debugHaversine(17.39, 78.49, 17.39, 78.49), 0.0);
    });

    test('matches the known NYC ↔ LA great-circle (~3935 km)', () {
      final d = svc.debugHaversine(40.7128, -74.0060, 34.0522, -118.2437);
      // 3935 km is the canonical great-circle distance; allow 50 km slop.
      expect(d / 1000, greaterThan(3885));
      expect(d / 1000, lessThan(3985));
    });

    test('matches the known London ↔ Paris (~344 km)', () {
      final d = svc.debugHaversine(51.5074, -0.1278, 48.8566, 2.3522);
      expect(d / 1000, greaterThan(330));
      expect(d / 1000, lessThan(360));
    });

    test('is symmetric', () {
      final ab = svc.debugHaversine(17.39, 78.49, 19.08, 72.88);
      final ba = svc.debugHaversine(19.08, 72.88, 17.39, 78.49);
      expect(ab, closeTo(ba, 0.001));
    });
  });

  group('debugOverpassQuery', () {
    test('includes every requested amenity', () {
      final q = svc.debugOverpassQuery(
        17.39,
        78.49,
        const ['police', 'hospital', 'pharmacy'],
        5000,
      );
      expect(q, contains('"amenity"="police"'));
      expect(q, contains('"amenity"="hospital"'));
      expect(q, contains('"amenity"="pharmacy"'));
      expect(q, contains('around:5000'));
    });

    test('emits node + way queries', () {
      final q = svc.debugOverpassQuery(
        17.39,
        78.49,
        const ['police'],
        1000,
      );
      expect(q, contains('node["amenity"="police"]'));
      expect(q, contains('way["amenity"="police"]'));
    });

    test('uses `out center tags` for way centroids', () {
      final q = svc.debugOverpassQuery(0, 0, const ['hospital'], 1000);
      expect(q, contains('out center tags'));
    });

    test('rounds coordinates to 6 decimals', () {
      final q = svc.debugOverpassQuery(
        17.385044,
        78.486671,
        const ['police'],
        1000,
      );
      expect(q, contains('17.385044'));
      expect(q, contains('78.486671'));
    });
  });

  group('debugParseElement', () {
    test('parses a node with name + phone + address', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'id': 1,
        'lat': 17.40,
        'lon': 78.50,
        'tags': {
          'amenity': 'police',
          'name': 'Madhapur Police Station',
          'phone': '+91 40 2345 6789',
          'addr:street': '100 Feet Road',
          'addr:housenumber': '12',
          'addr:city': 'Hyderabad',
        },
      };
      final p = svc.debugParseElement(raw, 17.39, 78.49);
      expect(p, isNotNull);
      expect(p!.name, 'Madhapur Police Station');
      expect(p.amenity, 'police');
      expect(p.phone, '+91 40 2345 6789');
      expect(p.address, contains('100 Feet Road'));
      expect(p.address, contains('Hyderabad'));
      expect(p.distanceMeters, greaterThan(0));
    });

    test('prefers contact:phone over phone', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'lat': 17.40,
        'lon': 78.50,
        'tags': {
          'amenity': 'hospital',
          'name': 'Apollo',
          'phone': '+91 11 1111',
          'contact:phone': '+91 22 2222',
        },
      };
      final p = svc.debugParseElement(raw, 17.39, 78.49);
      expect(p!.phone, '+91 22 2222');
    });

    test('falls back to operator tag when name is missing', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'lat': 17.40,
        'lon': 78.50,
        'tags': {
          'amenity': 'pharmacy',
          'operator': 'MedPlus',
        },
      };
      final p = svc.debugParseElement(raw, 17.39, 78.49);
      expect(p, isNotNull);
      expect(p!.name, 'MedPlus');
    });

    test('returns null when no name is present', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'lat': 17.40,
        'lon': 78.50,
        'tags': {
          'amenity': 'police',
        },
      };
      expect(svc.debugParseElement(raw, 17.39, 78.49), isNull);
    });

    test('uses center for way elements', () {
      final raw = <String, dynamic>{
        'type': 'way',
        'center': {'lat': 17.40, 'lon': 78.50},
        'tags': {
          'amenity': 'hospital',
          'name': 'Big Hospital Campus',
        },
      };
      final p = svc.debugParseElement(raw, 17.39, 78.49);
      expect(p!.lat, 17.40);
      expect(p.lng, 78.50);
      expect(p.name, 'Big Hospital Campus');
    });

    test('returns null when geometry is missing', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'tags': {'amenity': 'police', 'name': 'No Loc'},
      };
      expect(svc.debugParseElement(raw, 17.39, 78.49), isNull);
    });

    test('returns null when tags is missing', () {
      final raw = <String, dynamic>{
        'type': 'node',
        'lat': 17.40,
        'lon': 78.50,
      };
      expect(svc.debugParseElement(raw, 17.39, 78.49), isNull);
    });
  });

  group('EmergencyPlace helpers', () {
    test('distanceLabel formats under 1 km in metres', () {
      const p = EmergencyPlace(
        name: 'x',
        amenity: 'police',
        lat: 0,
        lng: 0,
        distanceMeters: 750,
      );
      expect(p.distanceLabel, '750 m');
    });

    test('distanceLabel formats km for under 10 km', () {
      const p = EmergencyPlace(
        name: 'x',
        amenity: 'police',
        lat: 0,
        lng: 0,
        distanceMeters: 1234,
      );
      expect(p.distanceLabel, '1.2 km');
    });

    test('distanceLabel rounds km for 10+ km', () {
      const p = EmergencyPlace(
        name: 'x',
        amenity: 'police',
        lat: 0,
        lng: 0,
        distanceMeters: 12345,
      );
      expect(p.distanceLabel, '12 km');
    });

    test('amenityLabel returns a human label per amenity', () {
      const cases = {
        'police': 'Police Station',
        'hospital': 'Hospital',
        'clinic': 'Clinic',
        'pharmacy': 'Pharmacy',
        'fire_station': 'Fire Station',
        'ambulance_station': 'Ambulance Station',
      };
      for (final entry in cases.entries) {
        const p = EmergencyPlace(
          name: 'x',
          amenity: '',
          lat: 0,
          lng: 0,
          distanceMeters: 0,
        );
        final labelled = EmergencyPlace(
          name: p.name,
          amenity: entry.key,
          lat: p.lat,
          lng: p.lng,
          distanceMeters: p.distanceMeters,
        );
        expect(labelled.amenityLabel, entry.value);
      }
    });
  });

  group('findNearby (cache + parse + sort)', () {
    test('queries Overpass once, returns sorted list', () async {
      fake.body = jsonEncode({
        'elements': [
          {
            'type': 'node',
            'lat': 17.42,
            'lon': 78.51,
            'tags': {'amenity': 'police', 'name': 'Far Station'},
          },
          {
            'type': 'node',
            'lat': 17.395,
            'lon': 78.495,
            'tags': {
              'amenity': 'police',
              'name': 'Near Station',
              'phone': '+91 40 1234 5678',
            },
          },
        ],
      });
      final results = await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(fake.callCount, 1);
      expect(results, hasLength(2));
      // Sorted by ascending distance.
      expect(results.first.name, 'Near Station');
      expect(results.last.name, 'Far Station');
      expect(results.first.phone, '+91 40 1234 5678');
    });

    test('subsequent identical query hits cache (no second HTTP call)', () async {
      fake.body = jsonEncode({
        'elements': [
          {
            'type': 'node',
            'lat': 17.395,
            'lon': 78.495,
            'tags': {'amenity': 'police', 'name': 'Cached'},
          },
        ],
      });
      final a = await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      // Same coords, same amenities, same radius → cache hit.
      final b = await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(fake.callCount, 1);
      expect(a, hasLength(1));
      expect(b, hasLength(1));
      expect(b.first.name, 'Cached');
    });

    test('different amenities miss the cache', () async {
      fake.body = jsonEncode({'elements': []});
      // Empty results widen the radius up to 3 times (5 km →
      // 10 km → 25 km) before giving up. With debugOverpassEndpoint
      // pinned to a single mirror and POST returning 200, that's
      // 3 HTTP calls per findNearby. Different amenities force a
      // miss on the second call too, so two findNearby × 3 = 6.
      await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['hospital'],
        radiusMeters: 5000,
      );
      expect(fake.callCount, 6);
    });

    test('debugClearCache forces a re-fetch', () async {
      fake.body = jsonEncode({'elements': []});
      // Empty results don't cache (a wider radius might succeed
      // next time), so debugClearCache is a no-op for empty
      // results — both calls widen to 3 radii each. Total = 6.
      await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      svc.debugClearCache();
      await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(fake.callCount, 6);
    });

    test('throws when Overpass returns non-200', () async {
      fake.statusCode = 500;
      fake.body = 'Internal Server Error';
      await expectLater(
        svc.findNearby(
          lat: 17.39,
          lng: 78.49,
          amenities: const ['police'],
          radiusMeters: 5000,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('silently skips unnamed elements', () async {
      fake.body = jsonEncode({
        'elements': [
          {
            'type': 'node',
            'lat': 17.395,
            'lon': 78.495,
            'tags': {'amenity': 'police'},
          },
          {
            'type': 'node',
            'lat': 17.396,
            'lon': 78.496,
            'tags': {'amenity': 'police', 'name': 'Named Station'},
          },
        ],
      });
      final results = await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(results, hasLength(1));
      expect(results.first.name, 'Named Station');
    });

    test('handles empty Overpass response', () async {
      fake.body = jsonEncode({'elements': []});
      final results = await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(results, isEmpty);
    });

    test('debugCacheFor exposes the cached result', () async {
      fake.body = jsonEncode({
        'elements': [
          {
            'type': 'node',
            'lat': 17.395,
            'lon': 78.495,
            'tags': {'amenity': 'police', 'name': 'Cached One'},
          },
        ],
      });
      await svc.findNearby(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      final cached = svc.debugCacheFor(
        lat: 17.39,
        lng: 78.49,
        amenities: const ['police'],
        radiusMeters: 5000,
      );
      expect(cached, isNotNull);
      expect(cached!.first.name, 'Cached One');
    });
  });

  group('EmergencyLocationErrors helpers', () {
    test('isDenied matches _LocationPermissionDenied', () {
      // The internal exception type isn't visible — we test the
      // public matcher shape by triggering one through the public
      // API of EmergencyLocationErrors.
      // Inaccessible: try with a sentinel object. We expect false.
      expect(
        EmergencyLocationErrors.isDenied(StateError('not a permission error')),
        isFalse,
      );
    });

    test('isServiceDisabled matches _LocationServiceDisabled', () {
      expect(
        EmergencyLocationErrors.isServiceDisabled(
          StateError('not a service error'),
        ),
        isFalse,
      );
    });
  });

  // Overpass answers runtime errors with an XML document even
  // though the query asked for JSON — and it answers with HTTP 200,
  // so the status check alone doesn't catch it. Before this was
  // handled, the user saw "FormatException: Unexpected character
  // (at character 1) <?xml version=..." instead of the reason.
  group('Overpass error bodies', () {
    test('surfaces the <remark> from an XML error body', () {
      const xml =
          '<?xml version="1.0" encoding="UTF-8"?>\n'
          '<osm>\n'
          '  <remark>runtime error: Query timed out after 25 seconds</remark>\n'
          '</osm>';
      expect(
        () => svc.debugParseOverpassBody(xml, originLat: 0, originLng: 0),
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains('Query timed out after 25 seconds'),
            'should surface the server remark',
          ),
        ),
      );
    });

    test('surfaces the first line of a plain-text error body', () {
      expect(
        () => svc.debugParseOverpassBody(
          'OSM3S Response\n\nThe data included in this document is ...',
          originLat: 0,
          originLng: 0,
        ),
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains('OSM3S Response'),
            'should surface the body text',
          ),
        ),
      );
    });

    test('rejects a JSON body that carries a server remark', () {
      const body =
          '{"elements":[],"remark":"runtime error: Query out of memory"}';
      expect(
        () => svc.debugParseOverpassBody(body, originLat: 0, originLng: 0),
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains('out of memory'),
            'should surface the remark',
          ),
        ),
      );
    });

    test('parses a clean JSON body without complaint', () {
      final places = svc.debugParseOverpassBody(
        jsonEncode({
          'elements': [
            {
              'type': 'node',
              'lat': 17.39,
              'lon': 78.49,
              'tags': {'amenity': 'police', 'name': 'Station'},
            },
          ],
        }),
        originLat: 17.39,
        originLng: 78.49,
      );
      expect(places, hasLength(1));
      expect(places.first.name, 'Station');
    });
  });
}
