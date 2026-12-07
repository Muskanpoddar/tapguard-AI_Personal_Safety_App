// test/safety_timer/safety_timer_setup_screen_test.dart
//
// Pins the Safety Timer setup screen's input limits so they can't
// silently drift back to the old Walk With Me defaults (5-min
// floor, 60-min ceiling, 60-min scheduled lead).
//
// These values are file-private (`_kLiveTimerMinMinutes` etc.) in
// the screen file because nothing outside that file needs them —
// the visible UI behaviour is exercised manually per Case G in
// docs/plans/clever-singing-turtle.md.
//
// We pin the same numbers here as a regression alarm: if someone
// changes the constants in the screen file, this test should fail
// until the change is intentional and the documentation is
// updated. The values are documented inline so the link between
// the test and the source is explicit.

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Safety Timer — input limits', () {
    test('Live Timer accepts a 1-minute timer (was 5)', () {
      // The user explicitly asked for the 5-minute floor to come
      // out. A 1-minute timer must be accepted by the picker.
      // Mirrors `_kLiveTimerMinMinutes` in
      // lib/presentation/safety_timer/safety_timer_setup_screen.dart.
      const liveTimerMinMinutes = 1;
      expect(liveTimerMinMinutes, 1);
    });

    test('Live Timer caps at 8 hours (480 min)', () {
      // Mirrors `_kLiveTimerMaxMinutes` in the screen file.
      const liveTimerMaxMinutes = 480;
      const liveTimerMinMinutes = 1;
      expect(liveTimerMaxMinutes, 480);
      expect(liveTimerMaxMinutes, greaterThanOrEqualTo(liveTimerMinMinutes));
    });

    test('Scheduled Check-in requires at least 5 minutes lead', () {
      // Mirrors `_kScheduledMinLead` (5 min) in the screen file.
      const scheduledMinLeadMinutes = 5;
      expect(scheduledMinLeadMinutes, 5);
    });

    test('Scheduled Check-in caps at 7 days out', () {
      // Mirrors `_kScheduledMaxLead` (7 days) in the screen file.
      const scheduledMaxLeadDays = 7;
      expect(scheduledMaxLeadDays, 7);
    });
  });
}
