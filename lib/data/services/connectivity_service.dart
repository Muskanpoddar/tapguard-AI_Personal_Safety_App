// lib/data/services/connectivity_service.dart
//
// Single source of truth for the device's network state. Replaces
// the polling `Connectivity().checkConnectivity()` that previously
// lived in [ContextCollector._refresh] with a stream-driven
// subscription so every consumer (risk model + SOS dispatcher +
// future UI surfaces) sees the same state.
//
// Why a wrapper layer over `connectivity_plus`?
//
//   * The raw package returns a list of [ConnectivityResult]s.
//     We collapse that into three buckets the rest of the app
//     reasons about: `online` (wifi / ethernet / vpn — assumed
//     internet), `cellularOnly` (mobile data — SMS still works
//     even if data is unreachable), `offline` (no signal at all).
//
//   * One stream + one cached current value. The risk model and
//     the SOS dispatcher no longer poll independently, so they
//     can't disagree about whether the user is online.
//
//   * Injectable factories so the state machine is unit-testable
//     without mocking the `Connectivity` plugin's internals.
//
// Lifecycle:
//
//   * `main.dart` calls `ConnectivityService.ensureInitialized()`
//     after `HiveBaselineStore.ensureInitialized()` so the first
//     UI render sees a real state, not the `unknown` default.
//   * Tests construct a fresh instance per test with their own
//     check + stream factories (see `test/sos/connectivity_service_test.dart`).

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

/// High-level network state used by the rest of the app.
///
/// * [online] -- a non-cellular connection (WiFi, ethernet, VPN)
///   is present. Assumed to carry internet; push + Firestore
///   should work.
/// * [cellularOnly] -- only mobile data. Signal is present so
///   SMS will fire even if data is unreachable; push + Firestore
///   are best-effort.
/// * [offline] -- no connection at all (`ConnectivityResult.none`).
///   SMS may still work if there's a 2G/3G signal without data,
///   but we don't know without further probing.
/// * [unknown] -- initial state before [initialize] completes.
enum ConnectivityState { online, cellularOnly, offline, unknown }

typedef CheckConnectivityFn = Future<List<ConnectivityResult>> Function();
typedef ConnectivityStreamFn = Stream<List<ConnectivityResult>> Function();

class ConnectivityService {
  ConnectivityService({
    CheckConnectivityFn? checkConnectivity,
    ConnectivityStreamFn? connectivityStream,
  })  : _checkConnectivity = checkConnectivity ?? _defaultCheck,
        _connectivityStream = connectivityStream ?? _defaultStream;

  static Future<List<ConnectivityResult>> _defaultCheck() =>
      Connectivity().checkConnectivity();

  static Stream<List<ConnectivityResult>> _defaultStream() =>
      Connectivity().onConnectivityChanged;

  final CheckConnectivityFn _checkConnectivity;
  final ConnectivityStreamFn _connectivityStream;

  final _stateCtrl = StreamController<ConnectivityState>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;

  ConnectivityState _current = ConnectivityState.unknown;
  bool _isOnWifi = false;
  bool _isOnCellular = false;
  bool _started = false;

  /// Broadcast stream of state transitions. The first event fires
  /// when the initial [checkConnectivity] resolves, then once for
  /// every subsequent change reported by the platform.
  Stream<ConnectivityState> get state => _stateCtrl.stream;

  /// Last-known state (synchronous getter). Defaults to
  /// [ConnectivityState.unknown] until [initialize] completes.
  ConnectivityState get current => _current;

  /// Convenience booleans so call sites don't switch on the enum.
  bool get isOnline => _current == ConnectivityState.online;
  bool get isCellularOnly => _current == ConnectivityState.cellularOnly;

  /// True when we know the device has no usable connection OR we
  /// haven't yet heard back from the platform. The "or unknown"
  /// is intentional: until [initialize] resolves we treat the
  /// device as offline so the SOS dispatcher defaults to the safe
  /// path (SMS + queue push).
  bool get isOffline =>
      _current == ConnectivityState.offline ||
      _current == ConnectivityState.unknown;

  /// Raw flags preserved from the underlying `connectivity_plus`
  /// result so the risk model (which reasons about WiFi vs
  /// cellular separately) keeps its feature vector stable.
  bool get isOnWifi => _isOnWifi;
  bool get isOnCellular => _isOnCellular;

  /// Idempotent. Reads the current connectivity, seeds `_current`,
  /// then subscribes to the change stream. Safe to call from
  /// `main.dart` and from a Riverpod provider's `initialize`
  /// side-effect — the second call short-circuits.
  Future<void> initialize() async {
    if (_started) return;
    _started = true;
    try {
      final results = await _checkConnectivity();
      _updateState(results);
    } catch (_) {
      // Stay in `unknown`; later stream events will correct.
    }
    _sub = _connectivityStream().listen(
      _updateState,
      onError: (Object _) {/* keep last known state */},
      cancelOnError: false,
    );
  }

  void _updateState(List<ConnectivityResult> results) {
    _isOnWifi = results.contains(ConnectivityResult.wifi);
    _isOnCellular = results.contains(ConnectivityResult.mobile);
    final newState = _classify(results);
    if (newState != _current) {
      _current = newState;
      _stateCtrl.add(newState);
    }
  }

  /// Collapse the raw `connectivity_plus` result list into one
  /// [ConnectivityState]. The mapping intentionally conflates
  /// WiFi/ethernet/VPN into [ConnectivityState.online] (we assume
  /// they carry internet), preserves cellular-only as
  /// [ConnectivityState.cellularOnly] (SMS will work even if data
  /// is unreachable), and treats `none` as [ConnectivityState.offline].
  static ConnectivityState _classify(List<ConnectivityResult> results) {
    if (results.isEmpty) return ConnectivityState.offline;
    final hasWifi = results.contains(ConnectivityResult.wifi);
    final hasCellular = results.contains(ConnectivityResult.mobile);
    final hasOther = results.any((r) =>
        r != ConnectivityResult.none &&
        r != ConnectivityResult.wifi &&
        r != ConnectivityResult.mobile);
    if (results.length == 1 && results.first == ConnectivityResult.none) {
      return ConnectivityState.offline;
    }
    if (hasWifi || hasOther) return ConnectivityState.online;
    if (hasCellular) return ConnectivityState.cellularOnly;
    return ConnectivityState.offline;
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    if (!_stateCtrl.isClosed) {
      await _stateCtrl.close();
    }
  }
}
