// test/safety_timer/session_model_safety_timer_test.dart
//
// Safety Timer (Tier 1) — verifies the three new SessionModel
// fields added for the Live Timer + Scheduled Check-in redesign:
//
//   * `walkMode` ('timer' | 'scheduled')
//   * `walkScheduledFor` (only meaningful when walkMode == 'scheduled')
//   * `walkGraceSeconds` (defaults to 30)
//
// Plus the derived sub-mode getters and the fromMap / toMap round
// trip. The walk-expired dispatcher semantics (`walkShouldDispatchSos`,
// `walkGraceRemaining`) are tested separately in
// test/session/walk_timer_test.dart — those pins predate this PR.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/models/session_model.dart';

SessionModel _walkSubMode({
  required DateTime now,
  required String mode,
  DateTime? scheduledFor,
  int? graceSeconds,
}) {
  return SessionModel(
    sessionId: 'safety-test',
    ownerUid: 'me',
    ownerPhone: '+1',
    ownerName: 'Me',
    ownerLat: 0,
    ownerLng: 0,
    ownerAccuracy: 0,
    createdAt: now,
    updatedAt: now,
    isActive: true,
    shareUrl: '',
    state: 'active',
    kind: 'walk',
    walkExpiresAt: scheduledFor ?? now.add(const Duration(minutes: 30)),
    walkMode: mode,
    walkScheduledFor: scheduledFor,
    walkGraceSeconds: graceSeconds,
  );
}

void main() {
  group('SessionModel — Safety Timer sub-modes', () {
    final now = DateTime(2026, 9, 15, 10, 0, 0);

    test('isLiveTimerSession is true only for walkMode == timer', () {
      final live = _walkSubMode(now: now, mode: 'timer');
      expect(live.isWalkSession, true);
      expect(live.isLiveTimerSession, true);
      expect(live.isScheduledCheckInSession, false);
    });

    test('isScheduledCheckInSession is true only for walkMode == scheduled', () {
      final scheduled = _walkSubMode(
        now: now,
        mode: 'scheduled',
        scheduledFor: now.add(const Duration(hours: 1)),
      );
      expect(scheduled.isWalkSession, true);
      expect(scheduled.isScheduledCheckInSession, true);
      expect(scheduled.isLiveTimerSession, false);
    });

    test('walkMode null leaves both sub-mode getters false', () {
      // Legacy Walk With Me session (field pre-dates the redesign).
      final legacy = SessionModel(
        sessionId: 'legacy-walk',
        ownerUid: 'me',
        ownerPhone: '+1',
        ownerName: 'Me',
        ownerLat: 0,
        ownerLng: 0,
        ownerAccuracy: 0,
        createdAt: now,
        updatedAt: now,
        isActive: true,
        shareUrl: '',
        state: 'active',
        kind: 'walk',
        walkExpiresAt: now.add(const Duration(minutes: 30)),
      );
      expect(legacy.isWalkSession, true);
      expect(legacy.isLiveTimerSession, false);
      expect(legacy.isScheduledCheckInSession, false);
    });

    test('walkGraceRemaining counts down inside the grace window', () {
      // 10 s past expiry, grace = 30 s → 20 s left.
      final s = _walkSubMode(
        now: now,
        mode: 'timer',
        graceSeconds: 30,
      ).copyWith(walkExpiresAt: now.subtract(const Duration(seconds: 10)));
      expect(s.walkGraceRemaining(now), const Duration(seconds: 20));
    });

    test('walkGraceRemaining returns zero past the grace window', () {
      final s = _walkSubMode(
        now: now,
        mode: 'scheduled',
        graceSeconds: 15,
      ).copyWith(walkExpiresAt: now.subtract(const Duration(seconds: 60)));
      expect(s.walkGraceRemaining(now), Duration.zero);
    });

    test('walkGraceRemaining returns the full grace before expiry', () {
      // 5 min before expiry, grace = 30 s → 30 s + 5 min until
      // the grace window ends. The helper measures from
      // walkExpiresAt+grace, so the value is `5min + 30s`.
      final s = _walkSubMode(
        now: now,
        mode: 'timer',
        graceSeconds: 30,
      ).copyWith(walkExpiresAt: now.add(const Duration(minutes: 5)));
      expect(
        s.walkGraceRemaining(now),
        const Duration(minutes: 5, seconds: 30),
      );
    });
  });

  group('SessionModel — Safety Timer round trip', () {
    final now = DateTime(2026, 9, 15, 10, 0, 0);
    final scheduled = now.add(const Duration(hours: 2));

    test('toMap writes Safety Timer fields only when set', () {
      final m = _walkSubMode(
        now: now,
        mode: 'scheduled',
        scheduledFor: scheduled,
        graceSeconds: 60,
      );
      final map = m.toMap();
      expect(map['walkMode'], 'scheduled');
      expect(map['walkGraceSeconds'], 60);
      // walkScheduledFor is written as a DateTime — Firestore
      // serialises it to a Timestamp server-side; the round-trip
      // test below confirms the read path accepts both shapes.
      expect(map['walkScheduledFor'], isA<DateTime>());
    });

    test('toMap omits Safety Timer fields when null', () {
      final m = SessionModel(
        sessionId: 'no-safety',
        ownerUid: 'me',
        ownerPhone: '+1',
        ownerName: 'Me',
        ownerLat: 0,
        ownerLng: 0,
        ownerAccuracy: 0,
        createdAt: now,
        updatedAt: now,
        isActive: true,
        shareUrl: '',
        state: 'active',
        kind: 'walk',
        walkExpiresAt: now.add(const Duration(minutes: 30)),
      );
      final map = m.toMap();
      expect(map.containsKey('walkMode'), false);
      expect(map.containsKey('walkScheduledFor'), false);
      expect(map.containsKey('walkGraceSeconds'), false);
    });

    test('fromMap parses all three Safety Timer fields', () {
      final createdAt = Timestamp.fromDate(now);
      final walkExpires = Timestamp.fromDate(now.add(const Duration(minutes: 5)));
      final scheduledTs = Timestamp.fromDate(scheduled);

      final m = SessionModel.fromMap({
        'ownerUid': 'me',
        'ownerPhone': '+1',
        'ownerName': 'Me',
        'ownerLat': 0.0,
        'ownerLng': 0.0,
        'ownerAccuracy': 0.0,
        'state': 'active',
        'kind': 'walk',
        'walkMode': 'scheduled',
        'walkExpiresAt': walkExpires,
        'walkScheduledFor': scheduledTs,
        'walkGraceSeconds': 60,
        'isActive': true,
        'shareUrl': '',
        'createdAt': createdAt,
        'updatedAt': createdAt,
      }, 'sched-id');

      expect(m.walkMode, 'scheduled');
      expect(m.walkGraceSeconds, 60);
      expect(m.walkScheduledFor, isNotNull);
      expect(
        m.walkScheduledFor!.difference(scheduled).inSeconds.abs(),
        lessThanOrEqualTo(1),
      );
      expect(m.isScheduledCheckInSession, true);
      expect(m.isLiveTimerSession, false);
    });

    test('fromMap tolerates missing Safety Timer fields (legacy docs)', () {
      final createdAt = Timestamp.fromDate(now);
      final m = SessionModel.fromMap({
        'ownerUid': 'me',
        'ownerPhone': '+1',
        'ownerName': 'Me',
        'ownerLat': 0.0,
        'ownerLng': 0.0,
        'ownerAccuracy': 0.0,
        'state': 'active',
        'kind': 'walk',
        'walkExpiresAt': Timestamp.fromDate(
          now.add(const Duration(minutes: 10)),
        ),
        'isActive': true,
        'shareUrl': '',
        'createdAt': createdAt,
        'updatedAt': createdAt,
      }, 'legacy-id');

      expect(m.walkMode, isNull);
      expect(m.walkScheduledFor, isNull);
      expect(m.walkGraceSeconds, isNull);
      // Legacy walk docs are still treated as walk sessions; the
      // sub-mode getters both return false so the active screen
      // falls back to the legacy rendering path.
      expect(m.isWalkSession, true);
      expect(m.isLiveTimerSession, false);
      expect(m.isScheduledCheckInSession, false);
    });

    test('copyWith preserves existing Safety Timer fields when omitted', () {
      final s = _walkSubMode(
        now: now,
        mode: 'scheduled',
        scheduledFor: scheduled,
        graceSeconds: 45,
      );
      final copied = s.copyWith(walkNote: 'note');
      expect(copied.walkMode, 'scheduled');
      expect(copied.walkGraceSeconds, 45);
      expect(copied.walkScheduledFor, scheduled);
      expect(copied.walkNote, 'note');
    });
  });
}
