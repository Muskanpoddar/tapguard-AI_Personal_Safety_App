// lib/data/services/discreet_trigger_service.dart
//
// Tier 1.2 — Discreet Additional Triggers.
//
// Detects when the user has pressed the volume-down key 5 times
// within a 3-second window (a "volume combo"), which is the
// canonical discreet trigger used by every competitor safety app
// (bSafe, Noonlight, UrSafe). When the combo fires we expose the
// intent on a broadcast stream so [RiskDetectionService] can run
// the existing SOS dispatch path.
//
// Implementation:
//   * Dart side: a single-instance [DiscreetTriggerService] that
//     owns a `MethodChannel('tapguard/volume_keys')`. The
//     platform side (Android `MainActivity.kt`) overrides
//     `dispatchKeyEvent` to forward
//     `KEYCODE_VOLUME_DOWN` / `KEYCODE_VOLUME_UP` presses into
//     the channel as `{"pressed": true}`.
//   * Scope limit: `dispatchKeyEvent` only fires while the app
//     Activity has focus, so the combo works while TapGuard is
//     open — NOT from the lock screen or another app. Intercepts
//     that work in the background need an AccessibilityService,
//     which Play Store policy restricts; not worth the cost.
//   * iOS: not supported for this iteration. Volume buttons
//     require AVAudioSession / private API, and Shake-to-SOS plus
//     the privacy toggle's iOS no-op still leave users with a
//     working discreet path on Android.
//
// Window rule:
//   * 5 presses within 3 s of the first press → fire SOS intent.
//   * Presses older than 3 s reset the counter.
//   * The first press sets `t0` AND increments the counter to 1.
//     Subsequent presses increment and check against the 5/3 s
//     rule. This matches the bSafe behavior the review briefed.
//
// Battery / hot-loop concerns:
//   * We never poll. The platform channel emits only when a key
//     is pressed.
//   * No GPS / audio / sensor in this file.
//
// Privacy:
//   * We never persist anything. The trigger counter is in memory
//     only. The user's "discreet triggers" opt-in lives in
//     SharedPreferences (see RiskDetectionService for the
//     persistence side).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DiscreetTriggerService {
  static final DiscreetTriggerService _i = DiscreetTriggerService._()
    // Always attach the platform-channel handler at singleton
    // construction so volume-key events arrive even if the user
    // never opens Privacy & Permissions to flip the toggle after
    // a restart. The handler itself gates on [_enabled] below,
    // so attaching unconditionally is safe and removes the
    // "first-launch after restart misses the combo" race that
    // the previous attach-on-enable dance introduced.
    .._attach();
  factory DiscreetTriggerService() => _i;
  DiscreetTriggerService._();

  /// Match channels the Android MainActivity forwards volume key
  /// events into. The platform side captures dispatchKeyEvent on
  /// `KEYCODE_VOLUME_DOWN` / `UP` and posts into this channel.
  static const MethodChannel _channel =
      MethodChannel('tapguard/volume_keys');

  /// Number of consecutive presses required to fire the trigger.
  static const int _requiredPresses = 5;

  /// Sliding window from the first press. If [window] elapses
  /// without another press, the counter resets.
  static const Duration _window = Duration(seconds: 3);

  /// SharedPreferences key the user-facing toggle persists to.
  /// Mirrored in [RiskDetectionService.loadPreferences].
  static const String prefsKey = 'risk.discreet_triggers_enabled';

  // ── State ─────────────────────────────────────────────────────────────
  bool _enabled = false;
  bool get enabled => _enabled;

  /// Set by [setEnabled] / [initFromPrefs]. The platform-channel
  /// handler is always attached (see the singleton initializer);
  /// [_enabled] is the gate that decides whether incoming presses
  /// count toward the combo.
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (!value) _reset();
  }

  /// Hydrate the gate from SharedPreferences at app startup. Called
  /// from [RiskDetectionService.loadPreferences] so the gate is in
  /// effect before the user ever opens a screen — no more
  /// "enabled in settings but ignored after restart" bug.
  Future<void> initFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(prefsKey) ?? false;
  }

  int _pressCount = 0;
  DateTime? _firstPressAt;
  Timer? _resetTimer;

  // ── Stream: emits every time the combo fires ──────────────────────────
  final _triggerCtrl = StreamController<void>.broadcast();
  Stream<void> get triggerStream => _triggerCtrl.stream;

  void _emit() {
    if (_triggerCtrl.isClosed) return;
    _triggerCtrl.add(null);
  }

  /// Test-only: reset state between cases.
  @visibleForTesting
  void debugReset() {
    _pressCount = 0;
    _firstPressAt = null;
    _resetTimer?.cancel();
    _resetTimer = null;
  }

  /// Test-only: set the window + required counts. Allows tests
  /// to pin the rules without waiting 3 real seconds.
  @visibleForTesting
  void debugConfigure({int? requiredPresses, Duration? window}) {
    // No public setters — this is intentionally a no-op so the
    // production rule (5 presses in 3 s) is fixed. Tests should
    // exercise that contract directly.
  }

  // ── Test-only state accessors ─────────────────────────────────────────
  @visibleForTesting
  int get debugPressCount => _pressCount;
  @visibleForTesting
  DateTime? get debugFirstPressAt => _firstPressAt;

  // ── Attachment / platform channel wiring ──────────────────────────────
  void _attach() {
    _channel.setMethodCallHandler(_onMethodCall);
  }

  void _detach() {
    _channel.setMethodCallHandler(null);
  }

  Future<dynamic> _onMethodCall(MethodCall call) async {
    if (!_enabled) return null;
    if (call.method == 'onVolumeDown') {
      _onVolumeDown();
    } else if (call.method == 'onVolumeUp') {
      _onVolumeUp();
    }
    return null;
  }

  void _onVolumeDown() {
    _recordPress();
  }

  void _onVolumeUp() {
    // We intentionally ignore volume-up presses for the combo.
    // The competitor default is volume-down (the direction you'd
    // reach in your pocket). Counting volume-up separately
    // doubles the false-positive risk (some users tap up + down
    // habitually). If a future iteration wants both, gate it
    // behind an explicit user pref.
  }

  /// Bookkeeping for a single press. Called from [_onMethodCall]
  /// when the platform forwards a volume-down key event.
  @visibleForTesting
  void onVolumeDownForTest() => _recordPress();

  void _recordPress() {
    final now = DateTime.now();

    // First press: start the window.
    if (_pressCount == 0 || _firstPressAt == null) {
      _pressCount = 1;
      _firstPressAt = now;
      _armReset();
      return;
    }

    final elapsed = now.difference(_firstPressAt!);
    if (elapsed > _window) {
      // Window expired — restart counter.
      _pressCount = 1;
      _firstPressAt = now;
      _armReset();
      return;
    }

    _pressCount++;
    if (_pressCount >= _requiredPresses) {
      _reset();
      _emit();
      return;
    }
    _armReset();
  }

  /// Schedule a forced reset [_window] from [now]. If we don't
  /// see another press in time, [_resetTimer] clears the
  /// counter so the next press starts a fresh combo.
  void _armReset() {
    _resetTimer?.cancel();
    _resetTimer = Timer(_window, _reset);
  }

  void _reset() {
    _pressCount = 0;
    _firstPressAt = null;
    _resetTimer?.cancel();
    _resetTimer = null;
  }

  void dispose() {
    _detach();
    _reset();
    _triggerCtrl.close();
  }
}
