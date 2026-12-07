// test/fake_call/fake_call_service_test.dart
//
// Tier 1.3 — Fake Call service tests.
//
// We pin:
//   * schedule() flips isScheduled → true and arms a Timer.
//   * schedule() replaces any previously-pending timer (one pending
//     call at a time).
//   * cancel() clears state and disposes the Timer.
//   * remaining() counts down to zero (negative durations clamp).
//   * debugFire() bypasses the timer, clears service state, and
//     pushes the fake-call route via the global navigator key.
//   * empty / whitespace caller names default to "Mom" — same
//     fallback as the service uses for production.
//
// We intentionally avoid asserting on `find.byType(FakeCallScreen)`
// because the screen's initState calls SystemChrome.setEnabledSystemUIMode,
// which goes through a platform channel that isn't meaningful in
// the test binding. The behavioural contract — "service state is
// cleared after fire, regardless of whether the push landed" —
// is what we actually need to pin.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapguard/core/routes/app_routes.dart';
import 'package:tapguard/data/services/fake_call_service.dart';
import 'package:tapguard/main.dart' show rootNavigatorKey;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FakeCallService().cancel();
  });

  group('FakeCallService — scheduling', () {
    test('schedule() flips isScheduled and arms a Timer', () {
      final svc = FakeCallService();
      expect(svc.isScheduled, false);

      svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');

      expect(svc.isScheduled, true);
      expect(svc.debugTimer, isNotNull,
          reason: 'schedule must create exactly one Timer');
      expect(svc.currentConfig?.callerName, 'Boss');

      svc.cancel();
    });

    test('cancel() resets isScheduled and disposes the Timer', () {
      final svc = FakeCallService();
      svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');
      expect(svc.isScheduled, true);

      svc.cancel();
      expect(svc.isScheduled, false);
      expect(svc.currentConfig, isNull);
      expect(svc.scheduledFor, isNull);
      expect(svc.debugTimer, isNull,
          reason: 'cancel must dispose the timer, not leave it dangling');
    });

    test('schedule() replaces a previously-scheduled call', () {
      final svc = FakeCallService();
      svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');
      final firstTimer = svc.debugTimer;

      // Re-schedule with a different delay + caller. The first
      // timer must be cancelled so we don't have two concurrent
      // schedules (only the most recent should fire).
      svc.schedule(delay: const Duration(seconds: 5), callerName: 'Mom');

      expect(svc.currentConfig?.callerName, 'Mom');
      expect(identical(svc.debugTimer, firstTimer), false,
          reason: 'rescheduling must create a fresh Timer');

      svc.cancel();
    });

    test('remaining counts down and clamps at zero', () {
      final svc = FakeCallService();
      svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');

      final r = svc.remaining;
      expect(r.inSeconds, lessThanOrEqualTo(30));
      expect(r.inSeconds, greaterThan(28),
          reason: 'remaining should be close to the scheduled delay');

      svc.cancel();
      // After cancel, remaining returns zero (nothing pending).
      expect(svc.remaining, Duration.zero);
    });

    test('empty caller name falls back to "Mom"', () {
      final svc = FakeCallService();
      svc.schedule(delay: const Duration(seconds: 30), callerName: '   ');
      expect(svc.currentConfig?.callerName, 'Mom',
          reason: 'sanitization: blank name must use the default');

      svc.cancel();

      svc.schedule(delay: const Duration(seconds: 30), callerName: '');
      expect(svc.currentConfig?.callerName, 'Mom');

      svc.cancel();
    });
  });

  group('FakeCallService — fire path', () {
    testWidgets(
      'debugFire() clears service state',
      (tester) async {
        // Use a phone-sized view so the FakeCallScreen layout
        // doesn't overflow the test binding's default 800×600
        // box and trip the layout assertion (which Flutter test
        // treats as a hard failure).
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // Mount a minimal MaterialApp on the global navigator key
        // so a pushNamed call from debugFire() lands somewhere.
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: rootNavigatorKey,
            onGenerateRoute: AppRoutes.onGenerateRoute,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        );

        final svc = FakeCallService();
        svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');

        // Sanity: pending, with a real timer.
        expect(svc.isScheduled, true);

        svc.debugFire();
        // Pump a few frames so any navigation / animation kicks
        // off — we don't care if the page transition actually
        // completes, only that the service state is cleared
        // synchronously inside _fire().
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Service-side state is cleared after firing — a second
        // schedule can fire cleanly without seeing the previous
        // caller's name.
        expect(svc.isScheduled, false);
        expect(svc.currentConfig, isNull);
        expect(svc.scheduledFor, isNull);
        expect(svc.debugTimer, isNull);
      },
    );

    testWidgets(
      'debugFire() does not throw when navigator is detached',
      (tester) async {
        // Mount an app on a *different* navigator key so the
        // global rootNavigatorKey.currentState is null. This
        // exercises the "navigator not ready" cold-start guard.
        final isolatedKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: isolatedKey,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        );

        final svc = FakeCallService();
        svc.schedule(delay: const Duration(seconds: 30), callerName: 'Boss');

        // Should silently no-op rather than throw.
        expect(() => svc.debugFire(), returnsNormally);

        // State is still cleared (the fire path always cancels
        // the timer, even when the navigation push was a no-op).
        expect(svc.isScheduled, false);
        expect(svc.currentConfig, isNull);
        expect(svc.debugTimer, isNull,
            reason: '_fire() must cancel the timer, not just null the '
                'reference, so the test framework sees zero pending '
                'timers when the widget tree tears down');
      },
    );
  });
}

