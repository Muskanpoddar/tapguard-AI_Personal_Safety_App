// lib/providers/emergency_services_provider.dart
//
// State holder for the Emergency Help screen. Holds the
// current GPS position, the list of nearby places, and the
// loading / error state. Refresh + filter changes route
// through this notifier.
//
// The provider does NOT own the service — `EmergencyServicesService`
// is a singleton injected via `ref.read(emergencyServicesServiceProvider)`.
// That keeps the data layer pure (no Riverpod dependency) so
// it can be tested in isolation.
//
// Uses Riverpod 3.x `Notifier` (matches `lib/providers/sos_provider.dart`,
// `lib/providers/session_provider.dart`, etc.).

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/constants/helplines.dart';
import '../data/services/emergency_services_service.dart';

/// Service singleton exposed as a provider so we can swap it
/// in tests via `overrideWith`.
final emergencyServicesServiceProvider =
    Provider<EmergencyServicesService>(
  (ref) => EmergencyServicesService(),
);

/// Filter chip state — what amenity categories the user
/// currently wants to see.
enum EmergencyFilter {
  all,
  police,
  hospital,
  pharmacy;

  String get label => switch (this) {
        EmergencyFilter.all => 'All',
        EmergencyFilter.police => 'Police',
        EmergencyFilter.hospital => 'Hospitals',
        EmergencyFilter.pharmacy => 'Pharmacy',
      };

  /// OSM amenity tags the filter maps to.
  List<String> get amenities => switch (this) {
        EmergencyFilter.all => const [
            'police',
            'hospital',
            'pharmacy',
            'fire_station',
          ],
        EmergencyFilter.police => const ['police'],
        EmergencyFilter.hospital => const ['hospital'],
        EmergencyFilter.pharmacy => const ['pharmacy'],
      };
}

class EmergencyServicesState {
  /// Last-resolved device position. Null until the user grants
  /// location permission and we successfully fetch.
  final Position? position;

  /// Filtered + sorted list of nearby places. Empty until the
  /// first successful query.
  final List<EmergencyPlace> places;

  /// Active filter chip. Drives which amenities the query asks
  /// for — `all` requests four amenity tags; the other filters
  /// narrow to a single category.
  final EmergencyFilter filter;

  /// True while a query is in flight. The screen renders a
  /// spinner overlay when this is true.
  final bool loading;

  /// Tailored error message when the most recent query failed.
  /// The screen renders a card with a "Try again" CTA when
  /// this is non-null.
  final String? error;

  /// Wall-clock time of the last successful query. Used to
  /// render "Last updated 2 min ago" in the UI.
  final DateTime? queriedAt;

  /// Country code the user has manually selected, or the
  /// device-resolved country. Drives the helpline preset.
  final String countryCode;

  /// Manual country override (null = use device / default).
  final String? manualCountryOverride;

  const EmergencyServicesState({
    this.position,
    this.places = const [],
    this.filter = EmergencyFilter.all,
    this.loading = false,
    this.error,
    this.queriedAt,
    this.countryCode = kFallbackCountryCode,
    this.manualCountryOverride,
  });

  EmergencyServicesState copyWith({
    Position? position,
    List<EmergencyPlace>? places,
    EmergencyFilter? filter,
    bool? loading,
    String? error,
    DateTime? queriedAt,
    String? countryCode,
    String? manualCountryOverride,
    bool clearError = false,
  }) {
    return EmergencyServicesState(
      position: position ?? this.position,
      places: places ?? this.places,
      filter: filter ?? this.filter,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      queriedAt: queriedAt ?? this.queriedAt,
      countryCode: countryCode ?? this.countryCode,
      manualCountryOverride:
          manualCountryOverride ?? this.manualCountryOverride,
    );
  }
}

class EmergencyServicesNotifier
    extends Notifier<EmergencyServicesState> {
  static const String _overrideKey = 'emergency.country_override';

  @override
  EmergencyServicesState build() {
    // The initial render uses the fallback country code. The
    // async restore via _restoreOverride() updates the state
    // a microtask later if a manual override exists in
    // SharedPreferences. The UI shows the default country
    // briefly (a single frame) before settling on the user's
    // choice — acceptable since the override is rare and the
    // fallback is sensible (India for first-launch).
    Future<void>.microtask(_restoreOverride);
    return const EmergencyServicesState();
  }

  /// Async restore of the manual override from SharedPreferences.
  /// Called once on build via microtask.
  Future<void> _restoreOverride() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString(_overrideKey);
      if (code != null && kHelplinesByCountry.containsKey(code)) {
        state = state.copyWith(
          countryCode: code,
          manualCountryOverride: code,
        );
      }
    } catch (_) {
      // SharedPreferences unavailable (test env) — keep the
      // fallback country. Not fatal.
    }
  }

  /// Manually pick a country from the picker. Persists the
  /// choice so we don't re-prompt on next launch.
  Future<void> setCountry(String countryCode) async {
    if (!kHelplinesByCountry.containsKey(countryCode)) return;
    state = state.copyWith(
      countryCode: countryCode,
      manualCountryOverride: countryCode,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_overrideKey, countryCode);
    } catch (_) {}
  }

  /// Switch the active filter chip. The places list is
  /// refetched using the new amenity set.
  Future<void> setFilter(EmergencyFilter filter) async {
    state = state.copyWith(filter: filter);
    if (state.position != null) {
      await _query();
    }
  }

  /// Refresh button handler. Re-fetches the device location
  /// (in case the user moved) and re-queries Overpass.
  Future<void> refresh() async {
    state = state.copyWith(clearError: true);
    await _fetchAndQuery();
  }

  /// Pull the latest location + nearby places in one step.
  Future<void> _fetchAndQuery() async {
    final svc = ref.read(emergencyServicesServiceProvider);
    state = state.copyWith(loading: true, clearError: true);
    try {
      final pos = await svc.getCurrentLocation();
      state = state.copyWith(position: pos);
      // Auto-resolve the country code when the user hasn't
      // manually overridden. Cheap bounding-box heuristic;
      // saves us a network round-trip.
      if (state.manualCountryOverride == null) {
        // resolveCountryCode is async — fire-and-await so the
        // helpline preset updates immediately when the screen
        // opens.
        final code = await svc.resolveCountryCode();
        if (code != null) {
          state = state.copyWith(countryCode: code);
        }
      }
      await _query();
    } catch (e) {
      state = state.copyWith(
        loading: false,
        error: _readableError(e),
      );
    }
  }

  /// Re-query Overpass using the current position + active
  /// filter. Used by both `refresh()` and `setFilter()`.
  Future<void> _query() async {
    final pos = state.position;
    if (pos == null) return;
    final svc = ref.read(emergencyServicesServiceProvider);
    try {
      final results = await svc.findNearby(
        lat: pos.latitude,
        lng: pos.longitude,
        amenities: state.filter.amenities,
        radiusMeters: 5000,
      );
      state = state.copyWith(
        places: results,
        loading: false,
        queriedAt: DateTime.now(),
        clearError: true,
      );
    } catch (e) {
      state = state.copyWith(
        loading: false,
        error: 'Could not load nearby services.\n'
            '${_stripExceptionPrefix(e)}\n\n'
            'The quick-dial helplines above still work.',
      );
    }
  }

  /// Dart prefixes every `throw Exception('…')` with "Exception: ".
  /// Strip it so the user reads the reason, not the wrapper.
  String _stripExceptionPrefix(Object e) {
    final text = e.toString();
    return text.startsWith('Exception: ')
        ? text.substring('Exception: '.length)
        : text;
  }

  String _readableError(Object e) {
    if (EmergencyLocationErrors.isDenied(e)) {
      return 'Location permission denied. Tap to grant access.';
    }
    if (EmergencyLocationErrors.isDeniedForever(e)) {
      return 'Location permission permanently denied. Open Settings → Apps → TapGuard → Permissions.';
    }
    if (EmergencyLocationErrors.isServiceDisabled(e)) {
      return 'Location services are off. Enable GPS to find nearest help.';
    }
    return 'Something went wrong: $e';
  }
}

final emergencyServicesProvider =
    NotifierProvider<EmergencyServicesNotifier, EmergencyServicesState>(
  EmergencyServicesNotifier.new,
);
