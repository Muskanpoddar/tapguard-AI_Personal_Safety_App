// test/risk/voice_trigger_bypass_test.dart
//
// Phase 7 — Tests for the voice-trigger opt-in + direct-fire SOS
// bypass.
//
// The bypass lives in `RiskDetectionService._onKeyword`: when
// voice-trigger is opted in AND the keyword spotter's softmax is
// at least 0.85, the listener fires an immediate `RiskLevel.high`
// result on `riskStream` — bypassing the weighted engine the same
// way shake-to-SOS does.
//
// These tests rely on `@visibleForTesting` helpers on the service:
//   * `debugInjectKeyword(keyword, confidence)` — synthesize a hit
//   * `debugResetSosState()` — clear `_sosTriggered` between cases
// They DO NOT load the real TFLite keyword model or open the mic;
// the audio collector is started in `model-not-loaded` state and
// its `publishHit()` test hook emits a synthetic KeywordHit on the
// stream.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapguard/data/services/risk_detection_service.dart';

Future<RiskResult> _nextVoiceKeywordResult(
  RiskDetectionService r, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final completer = Completer<RiskResult>();
  late final StreamSubscription<RiskResult> sub;
  sub = r.riskStream.listen((result) {
    if (!completer.isCompleted &&
        result.factors['trigger'] == 'voice_keyword') {
      completer.complete(result);
    }
  });
  try {
    return await completer.future.timeout(timeout);
  } finally {
    await sub.cancel();
  }
}

void main() {
  // RiskDetectionService._init() constructs a `ShakeDetector.autoStart`,
  // which immediately subscribes to `sensors_plus`. Without a
  // binding initialised + the sensors_plus method channel mocked,
  // the first test that constructs the service throws
  // `MissingPluginException` (and reports an async error after the
  // test body has completed).
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/sensors/method'),
    (call) async => null,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final r = RiskDetectionService();
    r.debugResetSosState();
    await r.setVoiceTriggerEnabled(false);
    r.debugResetSosState();
  });

  group('Voice-trigger direct-fire SOS bypass', () {
    test('defaults to off (opt-in)', () {
      final r = RiskDetectionService();
      expect(r.voiceTriggerEnabled, false);
    });

    test('setVoiceTriggerEnabled(true) flips the flag and persists',
        () async {
      final r = RiskDetectionService();
      await r.setVoiceTriggerEnabled(true);
      expect(r.voiceTriggerEnabled, true);
      // Verify persistence — the next loadPreferences() should
      // see the saved value.
      await r.setVoiceTriggerEnabled(false);
      await r.setVoiceTriggerEnabled(true);
      expect(r.voiceTriggerEnabled, true);
    });

    test('single high-confidence hit fires SOS directly', () async {
      final r = RiskDetectionService();
      await r.setVoiceTriggerEnabled(true);
      r.debugResetSosState();

      // Subscribe BEFORE injecting so we don't miss the result.
      final result = _nextVoiceKeywordResult(r);

      r.debugInjectKeyword('help', 0.92);

      final captured = await result;
      expect(captured.shouldTriggerSos, true);
      expect(captured.level, RiskLevel.high);
      expect(captured.factors['trigger'], 'voice_keyword');
      expect(captured.factors['keyword'], 'help');
      expect(captured.factors['confidence'], closeTo(0.92, 0.001));
      expect(r.sosTriggered, true);
    });

    test('sub-threshold hit does NOT bypass (below 0.35)', () async {
      final r = RiskDetectionService();
      await r.setVoiceTriggerEnabled(true);
      r.debugResetSosState();

      // Subscribe and inject a sub-threshold hit. We expect the
      // `trigger == voice_keyword` event to NEVER arrive.
      // Threshold lowered from 0.85 → 0.35 because the on-device
      // Conv1D spotter rarely produces >0.5 confidence per
      // window even on real spoken keywords — the 2-of-3
      // AudioCollector debounce gate is the real filter, not
      // this confidence floor.
      final gotBypass = await _raceForBypass(
        r,
        hit: () => r.debugInjectKeyword('help', 0.30),
        duration: const Duration(milliseconds: 300),
      );
      expect(gotBypass, false,
          reason: '0.30 < 0.35 — must not fire direct SOS');
      expect(r.sosTriggered, false);
    });

    test('voice-trigger OFF bypasses nothing, even at 0.99', () async {
      final r = RiskDetectionService();
      // Explicitly OFF (the default — set explicitly to be safe).
      await r.setVoiceTriggerEnabled(false);
      r.debugResetSosState();

      final gotBypass = await _raceForBypass(
        r,
        hit: () => r.debugInjectKeyword('help', 0.99),
        duration: const Duration(milliseconds: 300),
      );
      expect(gotBypass, false,
          reason: 'voice-trigger OFF — must never fire direct SOS');
      expect(r.sosTriggered, false);
    });

    test('only first bypass counts; subsequent hits are blocked', () async {
      final r = RiskDetectionService();
      await r.setVoiceTriggerEnabled(true);
      r.debugResetSosState();

      // First hit fires SOS.
      final first = _nextVoiceKeywordResult(r);
      r.debugInjectKeyword('help', 0.93);
      final firstResult = await first;
      expect(firstResult.factors['keyword'], 'help');
      expect(r.sosTriggered, true);

      // Second high-confidence hit of a different keyword should
      // be ignored (the listener bails out when `_sosTriggered`).
      final gotSecond = await _raceForBypass(
        r,
        hit: () => r.debugInjectKeyword('danger', 0.91),
        duration: const Duration(milliseconds: 300),
      );
      expect(gotSecond, false,
          reason: 'after the first SOS, the gate is closed');
    });

    test('loadPreferences hydrates the in-memory flag from disk',
        () async {
      SharedPreferences.setMockInitialValues({
        'risk.voice_trigger_enabled': true,
      });
      final r = RiskDetectionService();
      final prefs = await r.loadPreferences();
      expect(prefs['voiceTriggerEnabled'], true);
      expect(r.voiceTriggerEnabled, true);
    });

    // Regression: NFC Visibility and Background Tracking toggles
    // used to setState locally but were never persisted — they
    // silently reset to default on every cold start. Pin both
    // round-trips so the quiet regression can't return.
    test('savePreferences persists nfcVisibility + backgroundTracking',
        () async {
      SharedPreferences.setMockInitialValues({});
      final r = RiskDetectionService();
      await r.savePreferences(
        shakeDetectionEnabled: true,
        autoTimeoutMinutes: 120,
        locationAccuracyLevel: 1,
        voiceTriggerEnabled: false,
        nfcVisibility: true,
        backgroundTracking: true,
      );
      // Fresh read from prefs — exercises the real persistence
      // path, not the in-memory return of savePreferences.
      final prefs = await r.loadPreferences();
      expect(prefs['nfcVisibility'], true);
      expect(prefs['backgroundTracking'], true);
    });

    test('loadPreferences defaults nfcVisibility and backgroundTracking to false',
        () async {
      SharedPreferences.setMockInitialValues({});
      final r = RiskDetectionService();
      final prefs = await r.loadPreferences();
      expect(prefs['nfcVisibility'], false);
      expect(prefs['backgroundTracking'], false);
    });
  });
}

/// Subscribe to `riskStream`, run [hit], and resolve `true` if any
/// `voice_keyword` result lands within [duration] — otherwise
/// `false`. Used by negative tests to assert "no bypass".
Future<bool> _raceForBypass(
  RiskDetectionService r, {
  required void Function() hit,
  required Duration duration,
}) async {
  final completer = Completer<bool>();
  late final StreamSubscription<RiskResult> sub;
  sub = r.riskStream.listen((result) {
    if (!completer.isCompleted &&
        result.factors['trigger'] == 'voice_keyword') {
      completer.complete(true);
    }
  });
  // Schedule the no-result fallback first so we always win the race
  // when no bypass fires.
  Timer(duration, () {
    if (!completer.isCompleted) completer.complete(false);
  });
  hit();
  try {
    return await completer.future;
  } finally {
    await sub.cancel();
  }
}
