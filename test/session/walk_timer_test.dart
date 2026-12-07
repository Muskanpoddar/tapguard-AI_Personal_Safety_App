// test/session/walk_timer_test.dart
//
// Tier 1.1 — Walk With Me safety-timer semantics (now part of the
// unified "Safety Timer" feature, which adds a second sub-mode —
// Scheduled Check-in — covered separately in
// test/safety_timer/session_model_safety_timer_test.dart).
//
// The Walk With Me timer logic lives on `SessionModel`:
//   * `isWalkSession` — true when `kind == 'walk'`.
//   * `walkRemaining(now)` — Duration until `walkExpiresAt`,
//     clamped at zero once past expiry.
//   * `walkShouldDispatchSos(now)` — true when the walk timer hit
//     zero without `walkConfirmedSafe`.
//   * `walkGraceRemaining(now)` — Duration within the post-expiry
//     grace window before the Safety Timer active screen fires SOS.
//
// These tests pin all four so the count-down UI can't drift back
// to "fire SOS even when the user confirmed safe" or "never fire
// SOS even after the timer runs out".

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/models/session_model.dart';

SessionModel _walkSession({
  required DateTime now,
  required Duration remaining,
  bool confirmedSafe = false,
  String? walkMode = 'timer',
  int? graceSeconds,
}) {
  return SessionModel(
    sessionId: 'walk-test',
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
    walkExpiresAt: now.add(remaining),
    walkConfirmedSafe: confirmedSafe,
    walkMode: walkMode,
    walkGraceSeconds: graceSeconds,
  );
}

void main() {
  group('Walk With Me timer semantics', () {
    final now = DateTime(2026, 1, 1, 10, 0, 0);

    test('isWalkSession is true only when kind == walk', () {
      final walk = _walkSession(now: now, remaining: const Duration(minutes: 5));
      expect(walk.isWalkSession, true);

      final legacy = SessionModel(
        sessionId: 'live-test',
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
        state: 'pending',
      );
      expect(legacy.isWalkSession, false);

      // Backward-compat: a missing `kind` (legacy doc) must default
      // to NOT walk, so the live-session screen renders.
      // The factory fromMap doesn't have a null kind path, but the
      // direct constructor does.
      final noneKind = SessionModel(
        sessionId: 'no-kind',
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
        kind: null,
      );
      expect(noneKind.isWalkSession, false);
    });

    test('walkRemaining returns full duration before expiry', () {
      final walk = _walkSession(
        now: now,
        remaining: const Duration(minutes: 12, seconds: 30),
      );
      expect(walk.walkRemaining(now), const Duration(minutes: 12, seconds: 30));
    });

    test('walkRemaining clamps at zero past expiry', () {
      final walk = _walkSession(
        now: now,
        remaining: const Duration(minutes: -3),
      );
      expect(walk.walkRemaining(now), Duration.zero);
    });

    test('walkRemaining is zero when walkExpiresAt is null', () {
      final walk = SessionModel(
        sessionId: 'no-walk-expires',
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
        walkExpiresAt: null,
      );
      expect(walk.walkRemaining(now), Duration.zero);
    });

    test('walkShouldDispatchSos is false when walk is confirmed safe', () {
      final walk = _walkSession(
        now: now,
        remaining: const Duration(minutes: -1),
        confirmedSafe: true,
      );
      expect(walk.walkShouldDispatchSos(now), false,
          reason: 'User confirmed safe — auto-SOS must NOT fire');
    });

    test('walkShouldDispatchSos is false before expiry', () {
      final walk = _walkSession(
        now: now,
        remaining: const Duration(minutes: 4),
      );
      expect(walk.walkShouldDispatchSos(now), false,
          reason: 'Timer still running — auto-SOS must NOT fire yet');
    });

    test('walkShouldDispatchSos is true past expiry without confirm', () {
      final walk = _walkSession(
        now: now,
        remaining: const Duration(seconds: -5),
      );
      expect(walk.walkShouldDispatchSos(now), true,
          reason: 'Timer zero + no confirm → auto-SOS fires');
    });

    test('walkShouldDispatchSos is false on non-walk sessions', () {
      final legacy = SessionModel(
        sessionId: 'live-test',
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
      );
      expect(legacy.walkShouldDispatchSos(now), false,
          reason: 'Live sessions never trigger walk-expiry SOS');
    });

    test('walkGraceRemaining counts down inside the grace window', () {
      // 5 s past expiry, grace = 30 s → 25 s left.
      final walk = _walkSession(
        now: now,
        remaining: const Duration(seconds: -5),
        graceSeconds: 30,
      );
      expect(walk.walkGraceRemaining(now), const Duration(seconds: 25));
    });

    test('walkGraceRemaining returns zero past the grace window', () {
      // 60 s past expiry, grace = 30 s → 0 s (clamped).
      final walk = _walkSession(
        now: now,
        remaining: const Duration(seconds: -60),
        graceSeconds: 30,
      );
      expect(walk.walkGraceRemaining(now), Duration.zero);
    });

    test('walkGraceRemaining defaults to 30 s when unset', () {
      // 10 s past expiry → 20 s left (30 s default grace).
      final walk = SessionModel(
        sessionId: 'default-grace',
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
        walkExpiresAt: now.subtract(const Duration(seconds: 10)),
        walkConfirmedSafe: false,
        // walkGraceSeconds intentionally null — the model should
        // fall back to a 30 s default so the prompt countdown
        // never goes to zero on a brand-new session.
      );
      expect(walk.walkGraceRemaining(now), const Duration(seconds: 20));
    });

    test('walkGraceRemaining is zero on non-walk sessions', () {
      final legacy = SessionModel(
        sessionId: 'live-grace',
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
      );
      expect(legacy.walkGraceRemaining(now), Duration.zero);
    });

    test('fromMap preserves walk fields', () {
      // fromMap calls `.toDate()` on createdAt/updatedAt/walkExpiresAt;
      // Firestore returns Timestamp objects for these, so the test
      // uses Timestamp.fromDate to match real write payloads.
      final createdAt = Timestamp.fromDate(now);
      final walkExpires = Timestamp.fromDate(
        now.add(const Duration(minutes: 10)),
      );
      final m = SessionModel.fromMap({
        'ownerUid': 'me',
        'ownerPhone': '+1',
        'ownerName': 'Me',
        'ownerLat': 0.0,
        'ownerLng': 0.0,
        'ownerAccuracy': 0.0,
        'state': 'active',
        'kind': 'walk',
        'walkExpiresAt': walkExpires,
        'walkConfirmedSafe': false,
        'walkNote': 'walking from library',
        'isActive': true,
        'shareUrl': 'https://tapguard.web.app/s/x',
        'createdAt': createdAt,
        'updatedAt': createdAt,
      }, 'walk-id');

      expect(m.isWalkSession, true);
      expect(m.walkNote, 'walking from library');
      expect(m.walkConfirmedSafe, false);
      // Walk expires ~10 minutes after `now` — within a 1-second
      // tolerance for the round-trip.
      expect(
        m.walkExpiresAt!.difference(now).inSeconds,
        closeTo(600, 1),
        reason: 'walkExpiresAt should round-trip with sub-second fidelity',
      );
    });

    test('fromMap tolerates missing walk fields (legacy docs)', () {
      final createdAt = Timestamp.fromDate(DateTime(2025, 1, 1));
      final m = SessionModel.fromMap({
        'ownerUid': 'me',
        'ownerPhone': '+1',
        'ownerName': 'Me',
        'ownerLat': 0.0,
        'ownerLng': 0.0,
        'ownerAccuracy': 0.0,
        'state': 'active',
        'isActive': true,
        'shareUrl': '',
        'createdAt': createdAt,
        'updatedAt': createdAt,
      }, 'legacy-id');

      expect(m.isWalkSession, false);
      expect(m.walkExpiresAt, isNull);
      expect(m.walkConfirmedSafe, false);
      expect(m.walkNote, isNull);
    });
  });
}
