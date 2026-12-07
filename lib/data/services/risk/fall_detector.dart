// lib/data/services/risk/fall_detector.dart
//
// Tier 2 -- Fall / Crash detection.
//
// Pure algorithm layer. Consumes a stream of [MotionWindow]
// (1-second aggregates from [MotionCollector]) and emits [FallEvent]s
// when a fall-like signal is detected:
//
//   1. IMPACT    -- one window with accelMagMax above impactThreshold
//                   (default 25 m/s^2 ~= 2.5 g). Phone just hit
//                   something.
//   2. STILLNESS -- the next 3 windows (3 seconds) all have low
//                   energy (accelEnergy below stillnessEnergy) AND
//                   low stddev (accelMagStd below stillnessStd).
//                   Phone is laying still on the ground.
//   3. CONFIRMED -- both conditions observed within
//                   [confirmationWindow] of the impact. Emit
//                   [FallEventType.confirmed]. The risk service
//                   translates this into an SOS trigger.
//
// State machine:
//   idle --impact--> impactPending --3s stillness--> cooldown
//                                                  (event: confirmed)
//   impactPending --3s of motion--> idle   (no event -- false positive)
//
// After every confirmed event we enter a 30-second cooldown so we
// don't re-fire on the same incident.
//
// Why not just use `MotionWindow.isViolent` (shake threshold)?
// `isViolent` fires on vigorous shake which is a different signal --
// shake has sustained motion; fall ends in stillness. We combine
// the impact magnitude spike with the ABSENCE of motion to
// discriminate.
//
// INTEGRATION:
// The detector is wired into [RiskDetectionService]. When the user
// opts in via the privacy toggle "Fall Detection", the detector
// binds to the existing [MotionCollector] window stream. On
// [FallEventType.confirmed], the service triggers the existing
// safety-timer countdown (the same one Walk With Me uses) so the
// user gets a familiar 30s "Did you fall? Tap I'm safe or alert X"
// window. After 30s with no acknowledgement the same SOS pipeline
// that Walk With Me uses dispatches to trusted contacts. No new
// screen; no new UX surface.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'motion_collector.dart';

enum FallEventType {
  /// Impact alone -- logged but not surfaced to UI. Used for
  /// diagnostics + the factors map of a RiskResult.
  impact,

  /// Impact + 3 seconds of stillness -- confirmed fall.
  confirmed,
}

class FallEvent {
  final FallEventType type;
  final DateTime at;
  final double impactMagnitude; // peak accelMagMax from impact window
  final double stillnessScore;  // 0..1; higher = more still after impact

  const FallEvent({
    required this.type,
    required this.at,
    required this.impactMagnitude,
    required this.stillnessScore,
  });

  @override
  String toString() {
    return 'FallEvent('
        '$type @ ${at.toIso8601String()} '
        'impact=${impactMagnitude.toStringAsFixed(1)} '
        'stillness=${stillnessScore.toStringAsFixed(2)}'
        ')';
  }
}

/// State machine for the impact-pending window. Internal.
enum _FallState { idle, impactPending, cooldown }

class FallDetector {
  // Tuning knobs --------------------------------------------------------

  /// Peak accel magnitude that counts as an "impact". 25 m/s^2 ~= 2.5 g,
  /// the lower bound for a fall onto a hard surface (most real falls
  /// register 3-5 g). Adjustable for sensitivity.
  final double impactThreshold;

  /// Maximum per-window accel-energy count to count as "still".
  /// During walking, energy sits around 50-200. Lying still on the
  /// ground it drops below 5.
  final double stillnessEnergy;

  /// Maximum per-window magnitude stddev for "still". Captures the
  /// "no micro-motion" signal that distinguishes a real fall from
  /// someone setting the phone down gently.
  final double stillnessStd;

  /// Number of post-impact stillness windows required to confirm.
  /// 3 windows x 1-second flush = 3 seconds of stillness.
  final int stillnessWindowsRequired;

  /// Hard upper bound on how long after impact we wait for stillness.
  /// If the user gets up before this expires we count it as a
  /// false positive and reset. Default 8 s -- enough to confirm
  /// a real fall, short enough that a slow recovery doesn't trigger
  /// an SOS.
  final Duration confirmationWindow;

  /// Cooldown between confirmed fall events. Prevents re-firing on
  /// the same incident and gives the user time to manually cancel
  /// via the I AM SAFE button before the next event.
  final Duration cooldown;

  // Streams -------------------------------------------------------------

  final _eventCtrl = StreamController<FallEvent>.broadcast();
  Stream<FallEvent> get events => _eventCtrl.stream;

  // Internal state ------------------------------------------------------
  _FallState _state = _FallState.idle;
  DateTime? _impactAt;
  double _impactMagnitude = 0;
  int _stillnessCount = 0;
  StreamSubscription<MotionWindow>? _sub;
  DateTime? _cooldownUntil;

  /// Optional reference clock. Tests override this so the state
  /// machine doesn't depend on real wall time.
  final DateTime Function() _now;

  FallDetector({
    this.impactThreshold = 25.0,
    this.stillnessEnergy = 5.0,
    this.stillnessStd = 1.5,
    this.stillnessWindowsRequired = 3,
    this.confirmationWindow = const Duration(seconds: 8),
    this.cooldown = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Subscribe to a motion-window stream. Replaces any prior
  /// subscription.
  StreamSubscription<MotionWindow> bind(Stream<MotionWindow> source) {
    _sub?.cancel();
    _reset();
    _sub = source.listen(_onWindow);
    return _sub!;
  }

  /// Unbind from the source stream without disposing the controller.
  /// Lets callers disable fall detection temporarily without
  /// losing the event subscribers.
  Future<void> unbind() async {
    await _sub?.cancel();
    _sub = null;
    _reset();
  }

  void _onWindow(MotionWindow w) {
    switch (_state) {
      case _FallState.idle:
        _maybeEnterImpact(w);
        break;
      case _FallState.impactPending:
        _maybeConfirmOrAbort(w);
        break;
      case _FallState.cooldown:
        // If the cooldown just expired on this window we must also
        // re-evaluate the window for a fresh impact -- otherwise the
        // first window after cooldown is silently dropped, which
        // means a fall that lands EXACTLY at the cooldown boundary
        // is missed.
        if (_maybeExitCooldown()) {
          _maybeEnterImpact(w);
        }
        break;
    }
  }

  void _maybeEnterImpact(MotionWindow w) {
    final now = _now();
    if (_cooldownUntil != null && now.isBefore(_cooldownUntil!)) return;

    if (w.accelMagMax >= impactThreshold) {
      _state = _FallState.impactPending;
      _impactAt = now;
      _impactMagnitude = w.accelMagMax;
      _stillnessCount = 0;
      _eventCtrl.add(FallEvent(
        type: FallEventType.impact,
        at: now,
        impactMagnitude: w.accelMagMax,
        stillnessScore: 0,
      ));
    }
  }

  void _maybeConfirmOrAbort(MotionWindow w) {
    final now = _now();
    final elapsed = now.difference(_impactAt!);

    if (elapsed > confirmationWindow) {
      _reset();
      _maybeEnterImpact(w);
      return;
    }

    final isStill = w.accelEnergy < stillnessEnergy &&
        w.accelMagStd < stillnessStd;

    if (isStill) {
      _stillnessCount++;
      if (_stillnessCount >= stillnessWindowsRequired) {
        _eventCtrl.add(FallEvent(
          type: FallEventType.confirmed,
          at: now,
          impactMagnitude: _impactMagnitude,
          stillnessScore:
              (_stillnessCount / stillnessWindowsRequired).clamp(0.0, 1.0),
        ));
        _state = _FallState.cooldown;
        _cooldownUntil = now.add(cooldown);
      }
    } else {
      // Window had motion. Reset stillness counter, stay in
      // impactPending. If the user is rolling around on the ground
      // the confirmationWindow will eventually expire and abort.
      _stillnessCount = 0;
    }
  }

  /// Returns true iff the cooldown ended on this call (state was
  /// reset back to idle). The caller ([_onWindow]) uses the return
  /// to decide whether to re-process the current window for a
  /// fresh impact.
  bool _maybeExitCooldown() {
    final now = _now();
    if (_cooldownUntil != null && !now.isBefore(_cooldownUntil!)) {
      _reset();
      return true;
    }
    return false;
  }

  void _reset() {
    _state = _FallState.idle;
    _impactAt = null;
    _impactMagnitude = 0;
    _stillnessCount = 0;
  }

  /// Test-only: current state. Drives state-machine unit tests that
  /// don't need to wait for stream ticks.
  @visibleForTesting
  String get debugStateName {
    switch (_state) {
      case _FallState.idle:
        return 'idle';
      case _FallState.impactPending:
        return 'impactPending';
      case _FallState.cooldown:
        return 'cooldown';
    }
  }

  /// Test-only: current stillness counter (number of post-impact
  /// stillness windows observed).
  @visibleForTesting
  int get debugStillnessCount => _stillnessCount;

  Future<void> dispose() async {
    await _sub?.cancel();
    await _eventCtrl.close();
  }
}

/// Helper: convert a peak acceleration in m/s^2 to "g" units (where
/// 1 g = 9.80665 m/s^2). Used by the UI when rendering the impact
/// magnitude label. Lives here so the detector owns its own units.
double accelToG(double mps2) => mps2 / 9.80665;

/// Helper: computes the magnitude of a 3-axis vector. Used in tests
/// that want to construct synthetic MotionWindows without pulling
/// in dart:math at the call site.
double vector3Magnitude(double x, double y, double z) =>
    math.sqrt(x * x + y * y + z * z);
