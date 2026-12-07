// lib/data/services/fake_call_service.dart
//
// Tier 1.3 — Fake Call escape tool.
//
// Schedules a fake incoming call to fire after a user-chosen delay
// (30 s, 1 min, 5 min). At the scheduled time, the service pushes
// the [FakeCallScreen] via the global navigator key. The screen
// mimics a real incoming-call UI (caller name, big accept / decline
// buttons, ring animation, vibration pulse) so the user can hold the
// phone to their ear as if a real call came in.
//
// Why this exists (review feedback):
//   bSafe + UrSafe both lead with the "Fake Call" escape tool. It's
//   their most-shared Play-Store screenshot and the canonical answer
//   to "how do I leave an uncomfortable situation without making it
//   obvious?" TapGuard previously had no equivalent.
//
// Scope of this iteration:
//   * In-app timer only. We do NOT use `flutter_local_notifications`
//     here — that would force a new dependency, native Android
//     manifest config, and a `PermissionAware` initialization that
//     is overkill for an escape-tool that is typically set up
//     seconds before it needs to fire. If the user backgrounds the
//     app between scheduling and firing, the Dart isolate is paused
//     and the call may fire late — that's an acceptable trade-off
//     for v1. The service is structured so we can swap to
//     `zonedSchedule` later without touching the screen.
//
//   * No real audio playback in this iteration (no `audioplayers`
//     dependency). We use haptic + visual ring pulses — the phone
//     still "rings" from the user's perspective because the screen
//     lights up and the device vibrates, but a recording of a
//     ringtone is intentionally out of scope. The screen layout is
//     shaped so we can add `AudioPlayer` later without breaking the
//     surface.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/routes/app_routes.dart';
import '../../main.dart' show rootNavigatorKey;

/// Caller identity + metadata for a single scheduled fake call.
/// Kept tiny on purpose — only the fields the screen actually needs.
class FakeCallConfig {
  final String callerName;

  const FakeCallConfig({required this.callerName});

  Map<String, dynamic> toMap() => {'callerName': callerName};
}

class FakeCallService {
  static final FakeCallService _i = FakeCallService._();
  factory FakeCallService() => _i;
  FakeCallService._();

  // ── State ────────────────────────────────────────────────────────────────
  Timer? _timer;
  FakeCallConfig? _config;
  DateTime? _scheduledFor;

  /// `true` between [schedule] and either [_fire] or [cancel].
  bool get isScheduled => _scheduledFor != null;

  /// Wall-clock time the call is due to fire, or `null` if nothing
  /// is scheduled.
  DateTime? get scheduledFor => _scheduledFor;

  /// Time left until the call fires. Returns `Duration.zero` once
  /// the scheduled time has passed (the UI disables the "Cancel"
  /// button in that case so the user can't cancel mid-ring).
  Duration get remaining {
    final due = _scheduledFor;
    if (due == null) return Duration.zero;
    final r = due.difference(DateTime.now());
    return r.isNegative ? Duration.zero : r;
  }

  /// Config of the currently-scheduled call, if any. Useful for the
  /// setup screen to show "Mom will call you in 0:42".
  FakeCallConfig? get currentConfig => _config;

  // ── Public API ───────────────────────────────────────────────────────────

  /// Schedule a fake call to fire after [delay]. Any previously
  /// scheduled call is cancelled first (one pending call at a time).
  ///
  /// On fire the service pushes [FakeCallScreen] via the global
  /// navigator. If the navigator isn't mounted yet (cold start),
  /// we silently no-op — there's no recovery action that's safer
  /// than dropping the call.
  void schedule({
    required Duration delay,
    required String callerName,
  }) {
    // Replace any in-flight timer — only one pending call at a time.
    _timer?.cancel();

    final sanitizedName = callerName.trim().isEmpty
        ? 'Mom'
        : callerName.trim();

    _config = FakeCallConfig(callerName: sanitizedName);
    _scheduledFor = DateTime.now().add(delay);

    _timer = Timer(delay, _fire);
  }

  /// Cancel a pending call. No-op if nothing is scheduled.
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _scheduledFor = null;
    _config = null;
  }

  // ── Internal ─────────────────────────────────────────────────────────────

  void _fire() {
    final config = _config;
    // Cancel + clear the timer reference. Without the explicit
    // cancel() the Dart Timer would still fire 30 s later even
    // though we've already shown the fake-call screen — leaking
    // a pending timer that the test framework would catch (and
    // that in production would do nothing visible but waste a
    // microtask slot).
    _timer?.cancel();
    _timer = null;
    _scheduledFor = null;
    _config = null;

    if (config == null) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      debugPrint('[FakeCall] navigator not ready — dropping fake call');
      return;
    }
    navigator.pushNamed(
      AppRoutes.fakeCall,
      arguments: config.toMap(),
    );
  }

  /// Test-only: bypass the timer and fire immediately. Lets the
  /// scheduler path be unit-tested without `fakeAsync` + real waits.
  @visibleForTesting
  void debugFire() => _fire();

  /// Test-only: returns the active timer (if any) for assertions
  /// like "schedule() created exactly one timer".
  @visibleForTesting
  Timer? get debugTimer => _timer;

  /// Test-only: vibrate the device from a non-screen context
  /// (mirrors what the real screen does). Used by service tests
  /// to confirm the haptic hook is reachable without spinning up
  /// the widget tree.
  @visibleForTesting
  Future<void> debugHaptic() => HapticFeedback.heavyImpact();

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _scheduledFor = null;
    _config = null;
  }
}
