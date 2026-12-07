// test/risk/custom_keyword_test.dart
//
// Round-trip test for the custom-keyword wiring on
// RiskDetectionService: setCustomKeyword persists to
// SharedPreferences, re-wires the AudioCollector's label set, and
// the next loadPreferences() hydrates it back. Mirrors the
// pattern in voice_trigger_bypass_test.dart for the voice-trigger
// toggle.
//
// Free-form mode (Sept 2026): the user can now type any
// non-empty word — the validation only rejects empty /
// whitespace / over-long inputs, not membership in a fixed list.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapguard/data/services/risk_detection_service.dart';

void main() {
  // RiskDetectionService._init() constructs a `ShakeDetector.autoStart`,
  // which immediately subscribes to `sensors_plus`. Without the
  // sensors_plus method channel mocked, the first test that
  // constructs the service throws `MissingPluginException` and
  // reports an async error after the test body has completed —
  // looks like a green test with a noisy async gap.
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/sensors/method'),
    (call) async => null,
  );

  group('RiskDetectionService custom keyword (free-form)', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
    });

    test('defaults to "save" before any prefs write', () {
      final risk = RiskDetectionService();
      expect(risk.customKeyword, 'save');
    });

    test('setCustomKeyword accepts any non-empty word', () async {
      final risk = RiskDetectionService();
      await risk.setCustomKeyword('abracadabra');
      expect(risk.customKeyword, 'abracadabra');
      await risk.setCustomKeyword('redblue42');
      expect(risk.customKeyword, 'redblue42');
      // Words with spaces are trimmed before storage.
      await risk.setCustomKeyword('  pineapple  ');
      expect(risk.customKeyword, 'pineapple');
    });

    test('setCustomKeyword updates in-memory + writes to prefs',
        () async {
      final risk = RiskDetectionService();
      await risk.setCustomKeyword('abracadabra');
      expect(risk.customKeyword, 'abracadabra');
      // Re-read from the prefs layer (not the in-memory cache)
      // to confirm the side effect actually persisted.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('risk.custom_keyword'), 'abracadabra');
    });

    test('setCustomKeyword rejects empty / whitespace-only input',
        () async {
      final risk = RiskDetectionService();
      expect(() => risk.setCustomKeyword(''), throwsArgumentError);
      expect(() => risk.setCustomKeyword('   '), throwsArgumentError);
    });

    test('setCustomKeyword rejects words longer than 32 chars',
        () async {
      final risk = RiskDetectionService();
      expect(
        () => risk.setCustomKeyword('a' * 33),
        throwsArgumentError,
      );
    });

    test('setCustomKeyword is a no-op for the current word', () async {
      final risk = RiskDetectionService();
      await risk.setCustomKeyword('abracadabra');
      // Re-setting the same word must not re-fire side effects.
      // Indirectly verified: it must not throw, and the prefs
      // value must remain stable.
      await risk.setCustomKeyword('abracadabra');
      expect(risk.customKeyword, 'abracadabra');
    });

    test('loadPreferences hydrates any persisted word', () async {
      SharedPreferences.setMockInitialValues({
        'risk.custom_keyword': 'pineapple',
      });
      final risk = RiskDetectionService();
      final prefs = await risk.loadPreferences();
      expect(prefs['customKeyword'], 'pineapple');
      expect(risk.customKeyword, 'pineapple');
    });

    test('loadPreferences falls back to "save" when no value stored',
        () async {
      SharedPreferences.setMockInitialValues({});
      final risk = RiskDetectionService();
      final prefs = await risk.loadPreferences();
      expect(prefs['customKeyword'], 'save');
      expect(risk.customKeyword, 'save');
    });

    test('loadPreferences falls back to "save" for an empty value',
        () async {
      // Defensive: if a previous build persisted a blank string
      // (or something tampered with prefs), load must fall back
      // to the default rather than hand an empty label to the
      // AudioCollector.
      SharedPreferences.setMockInitialValues({
        'risk.custom_keyword': '   ',
      });
      final risk = RiskDetectionService();
      final prefs = await risk.loadPreferences();
      expect(prefs['customKeyword'], 'save');
      expect(risk.customKeyword, 'save');
    });
  });
}
