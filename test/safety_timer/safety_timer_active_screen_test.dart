// test/safety_timer/safety_timer_active_screen_test.dart
//
// Pins the contracts the Safety Timer active screen relies on:
//
//   * DispatchSource has the two new source constants
//     (walkTimerExpiry / scheduledCheckInExpiry) introduced for
//     the Live Timer + Scheduled Check-in redesign. The active
//     screen routes its dispatch call through these so analytics
//     + outbox entries can tell timer-expiry vs scheduled-expiry
//     apart. If either constant is renamed/removed the safety
//     timer breaks silently because the dispatcher would fall
//     back to its `manual` branch.
//
//   * The legacy `walkExpiry` constant is preserved so old outbox
//     entries (and any in-flight Walk With Me sessions) still
//     resolve to a known source string.
//
// We don't render the active screen end-to-end here — that
// requires standing up activeSessionProvider + sessionActionsProvider
// + NotificationService + ScheduledNotificationsService +
// OfflineSosDispatcher (all Firebase / platform-channel
// dependencies). The full flow is exercised manually per Cases
// B/C/D/F in docs/plans/clever-singing-turtle.md.

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/sos/offline_sos_dispatcher.dart';

void main() {
  group('DispatchSource — Safety Timer sources', () {
    test('walkTimerExpiry source constant is set', () {
      expect(DispatchSource.walkTimerExpiry, 'walk_timer_expiry');
    });

    test('scheduledCheckInExpiry source constant is set', () {
      expect(
        DispatchSource.scheduledCheckInExpiry,
        'scheduled_checkin_expiry',
      );
    });

    test('walkTimerExpiry and scheduledCheckInExpiry are distinct', () {
      // Analytics splits the two — if they collide the outbox
      // table can't tell them apart.
      expect(
        DispatchSource.walkTimerExpiry,
        isNot(equals(DispatchSource.scheduledCheckInExpiry)),
      );
    });

    test('legacy walkExpiry source constant is preserved', () {
      // Walk With Me sessions started before the Safety Timer
      // rewrite may still be in flight when an upgrade lands;
      // the constant must keep its identity so outbox reads
      // resolve.
      expect(DispatchSource.walkExpiry, 'walk_expiry');
    });
  });
}
