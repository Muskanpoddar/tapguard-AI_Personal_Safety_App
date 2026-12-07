// test/risk/fall_detector_test.dart
//
// Pins for the FallDetector state machine. Uses a fake clock +
// synthetic MotionWindow streams so the test suite is hermetic and
// doesn't depend on real sensor input.
//
// IMPORTANT: the detector uses `_now()` to compute elapsed time per
// window. If we set the fake clock, then queue multiple windows
// before flushing, every window will see the LATEST clock value
// (not the per-window value). To pin per-window time correctly we
// use the `_step(seconds, ...)` helper which sets the clock, adds
// the window, and flushes -- atomically per window.
//
// Coverage:
//   - Impact alone emits FallEventType.impact.
//   - Impact + 3 still windows emits FallEventType.confirmed.
//   - Impact + still + motion = stillness counter resets, no
//     confirmed event.
//   - Confirmation window expiry aborts an in-progress impact.
//   - Cooldown blocks the second confirmed event within 30s.
//   - Same fall after 31s emits a second confirmed event.
//   - Below-threshold motion is ignored (no impact event).
//   - Stillness windows must satisfy BOTH energy AND stddev caps.
//   - Helpers (accelToG, vector3Magnitude) sanity check.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/risk/fall_detector.dart';
import 'package:tapguard/data/services/risk/motion_collector.dart';

/// Synthetic MotionWindow builder. Defaults to a "still" window
/// (energy = 1.0, stddev = 0.5). Override the parameters you want
/// to flip.
MotionWindow _window({
  DateTime? at,
  double accelMagMax = 5.0, // well below impactThreshold
  double accelEnergy = 1.0,
  double accelMagStd = 0.5,
  double accelMagMean = 9.8,
  double accelJerk = 0.2,
  double gyroMagMax = 1.0,
}) {
  return MotionWindow(
    start: at ?? DateTime(2026, 9, 15, 12, 0, 0),
    sampleCount: 50,
    accelMagMean: accelMagMean,
    accelMagStd: accelMagStd,
    accelMagMax: accelMagMax,
    accelJerk: accelJerk,
    gyroMagMean: 0.5,
    gyroMagMax: gyroMagMax,
    accelEnergy: accelEnergy,
    gyroEnergy: 0.5,
  );
}

/// Advance the fake clock by [seconds], enqueue a window with the
/// given parameters, then flush. Use this instead of bare
/// `source.add(...)` so the detector sees the per-window clock
/// value, not the final flush-time clock value.
Future<void> _step(
  FallDetector _, // not used; kept to make intent obvious at call sites
  StreamController<MotionWindow> source,
  DateTime Function() getFakeNow,
  void Function(DateTime) setFakeNow,
  double seconds, {
  double accelMagMax = 5.0,
  double accelEnergy = 1.0,
  double accelMagStd = 0.5,
  double gyroMagMax = 1.0,
}) async {
  final newNow = getFakeNow().add(
    Duration(milliseconds: (seconds * 1000).round()),
  );
  setFakeNow(newNow);
  source.add(_window(
    at: newNow,
    accelMagMax: accelMagMax,
    accelEnergy: accelEnergy,
    accelMagStd: accelMagStd,
    gyroMagMax: gyroMagMax,
  ));
  // Two yields lets broadcast stream delivery fully settle.
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

void main() {
  late FallDetector detector;
  late StreamController<MotionWindow> source;
  late List<FallEvent> events;
  late DateTime fakeNow;
  late Future<void> Function(
    double, {
    double accelMagMax,
    double accelEnergy,
    double accelMagStd,
    double gyroMagMax,
  }) step;

  setUp(() {
    events = [];
    fakeNow = DateTime(2026, 9, 15, 12, 0, 0);
    detector = FallDetector(now: () => fakeNow);
    source = StreamController<MotionWindow>.broadcast();
    detector.events.listen(events.add);
    detector.bind(source.stream);
    step = (
      double seconds, {
      double accelMagMax = 5.0,
      double accelEnergy = 1.0,
      double accelMagStd = 0.5,
      double gyroMagMax = 1.0,
    }) =>
        _step(
          detector,
          source,
          () => fakeNow,
          (n) => fakeNow = n,
          seconds,
          accelMagMax: accelMagMax,
          accelEnergy: accelEnergy,
          accelMagStd: accelMagStd,
          gyroMagMax: gyroMagMax,
        );
  });

  tearDown(() async {
    await detector.dispose();
    await source.close();
  });

  test('emits FallEventType.impact when accelMagMax crosses threshold', () async {
    await step(0, accelMagMax: 30.0);
    expect(events, hasLength(1));
    expect(events.first.type, FallEventType.impact);
    expect(events.first.impactMagnitude, 30.0);
    expect(detector.debugStateName, 'impactPending');
  });

  test('confirms after 3 stillness windows post-impact', () async {
    await step(0, accelMagMax: 28.0); // impact
    await step(1, accelEnergy: 1.0, accelMagStd: 0.3); // still
    await step(1, accelEnergy: 0.5, accelMagStd: 0.4); // still
    await step(1, accelEnergy: 0.8, accelMagStd: 0.2); // still -> confirm

    expect(events, hasLength(2));
    expect(events.first.type, FallEventType.impact);
    expect(events.last.type, FallEventType.confirmed);
    expect(events.last.stillnessScore, closeTo(1.0, 0.01));
    expect(detector.debugStateName, 'cooldown');
  });

  test('does NOT confirm when a stillness window has motion', () async {
    await step(0, accelMagMax: 28.0); // impact
    await step(1, accelEnergy: 1.0, accelMagStd: 0.3); // still (count=1)
    await step(1, accelEnergy: 30.0, accelMagStd: 2.0); // motion -> resets
    await step(1, accelEnergy: 0.5, accelMagStd: 0.4); // still (count=1 again)

    expect(events.where((e) => e.type == FallEventType.confirmed), isEmpty);
    expect(detector.debugStateName, 'impactPending');
    // The last still window incremented count back to 1, not 3.
    expect(detector.debugStillnessCount, 1);
  });

  test('aborts an in-progress impact after confirmationWindow expires', () async {
    await step(0, accelMagMax: 28.0); // impact
    // 9 seconds of motionless silence (>8s confirmationWindow).
    await step(9, accelMagMax: 5.0); // quiet window arrives after expiry

    expect(events.where((e) => e.type == FallEventType.confirmed), isEmpty);
    expect(detector.debugStateName, 'idle');
  });

  test('cooldown suppresses a second confirmed event', () async {
    // First fall
    await step(0, accelMagMax: 28.0);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    expect(events.where((e) => e.type == FallEventType.confirmed), hasLength(1));

    // 31 seconds later -- past the 30s cooldown -- fire another fall.
    await step(31, accelMagMax: 30.0);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);

    expect(events.where((e) => e.type == FallEventType.confirmed), hasLength(2));
  });

  test('cooldown BLOCKS a second fall inside the 30s window', () async {
    await step(0, accelMagMax: 28.0);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    expect(events.where((e) => e.type == FallEventType.confirmed), hasLength(1));

    // 10 seconds later -- still inside cooldown.
    await step(10, accelMagMax: 30.0);

    // No second impact event because the detector is in cooldown.
    expect(events.where((e) => e.type == FallEventType.impact), hasLength(1));
  });

  test('quiet windows without prior impact are ignored', () async {
    await step(0, accelMagMax: 5.0);
    await step(1, accelMagMax: 5.0);
    expect(events, isEmpty);
    expect(detector.debugStateName, 'idle');
  });

  test('stillness window requires BOTH energy AND stddev to be low', () async {
    await step(0, accelMagMax: 28.0);
    // High energy but low stddev -- must NOT count as still.
    await step(1, accelEnergy: 100.0, accelMagStd: 0.3);
    expect(detector.debugStillnessCount, 0);
  });

  test('stddev above cap blocks stillness', () async {
    await step(0, accelMagMax: 28.0);
    // Low energy but high stddev -- must NOT count as still.
    await step(1, accelEnergy: 1.0, accelMagStd: 5.0);
    expect(detector.debugStillnessCount, 0);
  });

  test('stillness count progresses 1, 2, 3 across three still windows', () async {
    await step(0, accelMagMax: 28.0);
    expect(detector.debugStillnessCount, 0);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    expect(detector.debugStillnessCount, 1);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    expect(detector.debugStillnessCount, 2);
    await step(1, accelEnergy: 0.5, accelMagStd: 0.3);
    // 3 == threshold; the event is emitted and state transitions
    // to cooldown, so debugStillnessCount is preserved at 3.
    expect(detector.debugStillnessCount, 3);
    expect(detector.debugStateName, 'cooldown');
  });

  group('helpers', () {
    test('accelToG converts m/s^2 to g units', () {
      expect(accelToG(9.80665), closeTo(1.0, 0.001));
      expect(accelToG(0.0), 0.0);
      expect(accelToG(29.41995), closeTo(3.0, 0.001));
    });

    test('vector3Magnitude matches math.sqrt(x^2+y^2+z^2)', () {
      expect(vector3Magnitude(3.0, 4.0, 0.0), 5.0);
      expect(vector3Magnitude(0.0, 0.0, 0.0), 0.0);
      expect(
        vector3Magnitude(1.0, 2.0, 2.0),
        closeTo(3.0, 0.001),
      );
    });
  });
}
