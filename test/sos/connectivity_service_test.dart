// test/sos/connectivity_service_test.dart
//
// Pins for ConnectivityService:
//   - Defaults to unknown until initialize() resolves.
//   - First check seeds the state + raw wifi/cellular flags.
//   - Stream emissions update state; duplicate events are skipped.
//   - Derived booleans (isOnline / isCellularOnly / isOffline) track the state.
//   - checkConnectivity failures leave state as unknown; subsequent
//     stream events still correct.
//   - initialize is idempotent.
//   - Stream listener survives an error event.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/connectivity_service.dart';

/// Broadcast-stream delivery in dart:async schedules a Timer for
/// the delivery (not a microtask), so neither `Future.delayed(0)`
/// nor `pumpEventQueue` reliably drain the pipeline in one tick.
/// A small wall-clock delay lets all queued timer-based
/// deliveries settle before assertions run.
Future<void> _flush() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late StreamController<List<ConnectivityResult>> changesCtrl;
  late List<ConnectivityResult> checkResult;
  late int checkCalls;
  late ConnectivityService svc;
  late List<ConnectivityState> observed;

  setUp(() {
    changesCtrl = StreamController<List<ConnectivityResult>>.broadcast();
    checkResult = [ConnectivityResult.none];
    checkCalls = 0;
    svc = ConnectivityService(
      checkConnectivity: () async {
        checkCalls++;
        return checkResult;
      },
      connectivityStream: () => changesCtrl.stream,
    );
    observed = [];
    svc.state.listen(observed.add);
  });

  tearDown(() async {
    await svc.dispose();
    await changesCtrl.close();
  });

  test('starts in unknown until initialize resolves', () {
    expect(svc.current, ConnectivityState.unknown);
    expect(svc.isOnline, isFalse);
    expect(svc.isCellularOnly, isFalse);
    expect(svc.isOffline, isTrue); // unknown counts as offline
  });

  test('initialize reads first value and seeds state', () async {
    checkResult = [ConnectivityResult.wifi];
    await svc.initialize();
    await _flush();
    expect(checkCalls, 1);
    expect(svc.current, ConnectivityState.online);
    expect(svc.isOnline, isTrue);
    expect(svc.isOnWifi, isTrue);
    expect(svc.isOnCellular, isFalse);
    expect(svc.isOffline, isFalse);
    expect(observed, [ConnectivityState.online]);
  });

  test('stream emissions update state and skip duplicates', () async {
    checkResult = [ConnectivityResult.wifi];
    await svc.initialize();
    await _flush();
    expect(observed, [ConnectivityState.online]);

    // Same state again -- no event.
    changesCtrl.add([ConnectivityResult.wifi]);
    await _flush();
    expect(observed, [ConnectivityState.online]);

    // Transition to cellular.
    changesCtrl.add([ConnectivityResult.mobile]);
    await _flush();
    expect(observed.last, ConnectivityState.cellularOnly);
    expect(svc.isOnWifi, isFalse);
    expect(svc.isOnCellular, isTrue);

    // Transition to offline.
    changesCtrl.add([ConnectivityResult.none]);
    await _flush();
    expect(observed.last, ConnectivityState.offline);
    expect(svc.isOffline, isTrue);
  });

  test('cellularOnly when only mobile is present', () async {
    checkResult = [ConnectivityResult.mobile];
    await svc.initialize();
    await _flush();
    expect(svc.current, ConnectivityState.cellularOnly);
    expect(svc.isCellularOnly, isTrue);
    expect(svc.isOffline, isFalse);
  });

  test('online when both wifi and mobile are present', () async {
    checkResult = [ConnectivityResult.wifi, ConnectivityResult.mobile];
    await svc.initialize();
    await _flush();
    expect(svc.current, ConnectivityState.online);
    expect(svc.isOnWifi, isTrue);
    expect(svc.isOnCellular, isTrue);
  });

  test('empty result list maps to offline', () async {
    checkResult = <ConnectivityResult>[];
    await svc.initialize();
    await _flush();
    expect(svc.current, ConnectivityState.offline);
    expect(svc.isOffline, isTrue);
  });

  test('unknown connection types (e.g. vpn) are treated as online', () async {
    checkResult = [ConnectivityResult.vpn];
    await svc.initialize();
    await _flush();
    expect(svc.current, ConnectivityState.online);
  });

  test('checkConnectivity failure leaves state as unknown; stream corrects',
      () async {
    svc = ConnectivityService(
      checkConnectivity: () async {
        checkCalls++;
        throw StateError('plugin missing');
      },
      connectivityStream: () => changesCtrl.stream,
    );
    observed = [];
    svc.state.listen(observed.add);
    await svc.initialize();
    await _flush();
    expect(svc.current, ConnectivityState.unknown);
    // Subsequent stream event corrects.
    changesCtrl.add([ConnectivityResult.wifi]);
    await _flush();
    expect(svc.current, ConnectivityState.online);
    expect(observed.last, ConnectivityState.online);
  });

  test('initialize is idempotent', () async {
    checkResult = [ConnectivityResult.wifi];
    await svc.initialize();
    await svc.initialize();
    await svc.initialize();
    expect(checkCalls, 1, reason: 'check should run exactly once');
  });

  test('stream listener survives an error event', () async {
    checkResult = [ConnectivityResult.wifi];
    await svc.initialize();
    await _flush();
    changesCtrl.addError(StateError('platform glitch'));
    await _flush();
    // Listener didn't crash; the previous state is still current.
    expect(svc.current, ConnectivityState.online);
    // Subsequent valid event still updates.
    changesCtrl.add([ConnectivityResult.mobile]);
    await _flush();
    expect(svc.current, ConnectivityState.cellularOnly);
  });
}
