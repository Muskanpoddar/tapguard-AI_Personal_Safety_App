// test/risk/shake_detection_gate_test.dart
//
// The shake-to-SOS toggle used to be decorative. `ShakeDetector
// .autoStart` subscribed to the accelerometer inside its constructor,
// so the trigger was live from app start no matter what the user
// picked — and the persisted flag never gated anything.
//
// These tests pin the contract that replaced it:
//   1. The flag defaults to ON when nothing is persisted.
//   2. setShakeDetectionEnabled(false) flips the flag and persists it.
//   3. loadPreferences() hydrates the flag from disk.
//   4. The accelerometer subscription follows the flag — OFF means no
//      sensor subscription at all.
//   5. savePreferences() applies the gate (the Privacy screen path).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapguard/data/services/risk_detection_service.dart';

const _accelerometer = EventChannel(
  'dev.fluttercommunity.plus/sensors/accelerometer',
);
const _sensorsMethod = MethodChannel(
  'dev.fluttercommunity.plus/sensors/method',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockStreamHandler(
      _accelerometer,
      MockStreamHandler.inline(
        onListen: (Object? arguments, MockStreamHandlerEventSink events) {},
      ),
    );
    messenger.setMockMethodCallHandler(
      _sensorsMethod,
      (call) async => null,
    );
  });

  tearDown(() {
    messenger.setMockStreamHandler(_accelerometer, null);
  });

  test('defaults to on when nothing is persisted', () async {
    final r = RiskDetectionService();
    // The mock store is empty (setUp), so this exercises the "no
    // persisted value" default — loadPreferences() re-hydrates the
    // in-memory flag from disk, so any earlier case cannot leak in.
    final prefs = await r.loadPreferences();
    expect(r.shakeDetectionEnabled, true);
    expect(prefs['shakeDetection'], true);
  });

  test('setShakeDetectionEnabled(false) flips the flag and persists',
      () async {
    final r = RiskDetectionService();
    await r.setShakeDetectionEnabled(false);
    expect(r.shakeDetectionEnabled, false);

    final prefs = await r.loadPreferences();
    expect(prefs['shakeDetection'], false);
  });

  test('loadPreferences hydrates the flag from disk', () async {
    SharedPreferences.setMockInitialValues({'risk.shake_detection': false});
    final r = RiskDetectionService();
    final prefs = await r.loadPreferences();
    expect(r.shakeDetectionEnabled, false);
    expect(prefs['shakeDetection'], false);
  });

  test('the accelerometer subscription follows the flag', () async {
    final r = RiskDetectionService();

    await r.setShakeDetectionEnabled(true);
    expect(r.debugShakeListening, true,
        reason: 'opted in → the shake detector must be subscribed');

    await r.setShakeDetectionEnabled(false);
    expect(r.debugShakeListening, false,
        reason: 'opted out → the shake detector must not be subscribed');
  });

  test('savePreferences applies the gate (Privacy screen path)', () async {
    final r = RiskDetectionService();
    await r.savePreferences(
      shakeDetectionEnabled: false,
      autoTimeoutMinutes: 120,
      locationAccuracyLevel: 1,
    );
    expect(r.shakeDetectionEnabled, false);
    expect(r.debugShakeListening, false);
  });
}
