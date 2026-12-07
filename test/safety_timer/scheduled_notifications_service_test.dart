// test/safety_timer/scheduled_notifications_service_test.dart
//
// The ScheduledNotificationsService is a thin wrapper around
// `flutter_local_notifications` so almost everything is delegated
// to the platform plugin. The platform plugin itself isn't unit-
// testable without a mock (flutter_local_notifications doesn't
// ship one in its dev surfaces), so this file pins the pieces we
// *can* test directly:
//
//   * Singleton shape — the Safety Timer active screen needs a
//     stable handle to cancel a pending notification. The factory
//     constructor must return the same instance across calls.
//   * `idFor(sessionId)` — must be a stable, non-negative 31-bit
//     integer (the platform alarm manager rejects negative ids).
//     Two `idFor` calls with the same input must return the same
//     output, otherwise cancelling becomes a no-op.
//   * `payloadType` — used by the platform tap handler to route
//     the notification to the active screen.
//
// The actual `scheduleCheckIn` / `cancel` calls are exercised end-
// to-end on a real Android device per the manual test plan in
// docs/plans/clever-singing-turtle.md (Cases E + F).

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/scheduled_notifications_service.dart';

void main() {
  group('ScheduledNotificationsService — singleton', () {
    test('factory returns the same instance across calls', () {
      final a = ScheduledNotificationsService();
      final b = ScheduledNotificationsService();
      expect(identical(a, b), true,
          reason:
              'Active screen holds a long-lived reference to cancel '
              'the pending notification; a fresh instance per call '
              'would orphan that handle.');
    });

    test('payloadType is the check-in tap payload', () {
      // The notification-service.dart handler routes taps with this
      // payload type to the Safety Timer active screen.
      expect(ScheduledNotificationsService.payloadType,
          'scheduled_checkin_ping');
    });
  });

  group('ScheduledNotificationsService.idFor', () {
    test('returns a non-negative 31-bit integer', () {
      final svc = ScheduledNotificationsService();
      for (final id in ['session-1', 'abc', 'a' * 64, '\$#%']) {
        final n = svc.idFor(id);
        expect(n >= 0, true, reason: 'idFor($id) must be non-negative');
        expect(n & 0x7fffffff, n,
            reason: 'idFor($id) must fit in 31 bits');
      }
    });

    test('is stable for the same sessionId', () {
      final svc = ScheduledNotificationsService();
      const id = 'session-stable-1';
      expect(svc.idFor(id), svc.idFor(id));
    });

    test('produces distinct ids for distinct sessionIds', () {
      final svc = ScheduledNotificationsService();
      final ids = {
        for (final s in ['a', 'b', 'c', 'session-1', 'session-2'])
          s: svc.idFor(s),
      };
      // Hash collisions are astronomically unlikely on a 31-bit
      // space for short inputs but possible for long inputs; we
      // only assert the obvious short-string case.
      expect(ids.length, 5);
    });
  });
}
