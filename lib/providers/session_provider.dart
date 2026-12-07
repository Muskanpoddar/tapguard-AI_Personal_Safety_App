// lib/providers/session_provider.dart
//
// Riverpod wrapper around SessionService. Exposes the live
// `SessionModel?` stream and provides imperative actions
// (create / end) that any widget can trigger.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tapguard/data/models/contact_model.dart';
import 'package:tapguard/data/models/session_model.dart';
import 'package:tapguard/data/services/session_service.dart';

/// The currently-active session (null when no session is active).
final activeSessionProvider = StreamProvider<SessionModel?>((ref) {
  final service = SessionService();
  return service.sessionStream;
});

/// Synchronous read of the active session.
final currentSessionProvider = Provider<SessionModel?>((ref) {
  final async = ref.watch(activeSessionProvider);
  return async.maybeWhen(data: (s) => s, orElse: () => null);
});

/// True when a session is currently active on this device.
final hasActiveSessionProvider = Provider<bool>((ref) {
  return ref.watch(currentSessionProvider)?.isActive == true;
});

/// Action provider — wraps SessionService so widgets can call these
/// without depending on the service directly.
final sessionActionsProvider = Provider<SessionActions>((ref) {
  return SessionActions(SessionService());
});

class SessionActions {
  SessionActions(this._service);
  final SessionService _service;

  /// Create a new session (Phone A / "owner").
  Future<SessionModel> create({
    required String ownerName,
    required String ownerPhone,
    Duration timeout = const Duration(hours: 2),
  }) {
    return _service.createSession(
      ownerName: ownerName,
      ownerPhone: ownerPhone,
      timeout: timeout,
    );
  }

  /// Open a fresh session with an already-paired [contact] — no
  /// QR/NFC re-pair required. Pre-fills the session with the
  /// contact's UID/name/phone and pushes them an invite.
  Future<SessionModel> startForContact(
    ContactModel contact, {
    Duration timeout = const Duration(hours: 2),
  }) {
    return _service.createSessionForContact(
      contact: contact,
      timeout: timeout,
    );
  }

  // ── Walk With Me / Safety Timer ────────────────────────────────────────────
  /// Start a Live Timer (Safety Timer) for the chosen [contact].
  ///
  /// `kind: 'walk', walkMode: 'timer'` is passed straight to
  /// [SessionService.createSessionForContact], which writes the
  /// `walkExpiresAt` timestamp into the session doc and fires
  /// `walk_started` notifications to that contact.
  ///
  /// [duration] is the user's chosen countdown (1 minute – 8 hours;
  /// the picker in `safety_timer_setup_screen.dart` clamps). The
  /// default grace window is 30 seconds — the user can override
  /// for Scheduled Check-in but Live Timer keeps it fixed so the
  /// "Are you OK?" prompt is consistent.
  Future<SessionModel> startSafetyTimer({
    required ContactModel contact,
    required Duration duration,
    String? note,
  }) {
    // Always grant the walk at least 4 h of session timeout, more
    // for longer walks. Safety-Timer active screen ends the session
    // itself when the user confirms safe or it expires.
    final sessionTimeout = duration + const Duration(hours: 4);
    return _service.createSessionForContact(
      contact: contact,
      timeout: sessionTimeout,
      kind: 'walk',
      walkMode: 'timer',
      walkExpiresAt: DateTime.now().add(duration),
      walkGraceSeconds: 30,
      walkNote: note,
    );
  }

  /// Start a Scheduled Check-in (Safety Timer) for the chosen [contact].
  ///
  /// `kind: 'walk', walkMode: 'scheduled'` is passed straight to
  /// [SessionService.createSessionForContact]. [scheduledFor] is the
  /// wall-clock time the user wants to be checked-in at (5 minutes
  /// to 7 days in the future; the picker clamps).
  ///
  /// The caller is responsible for scheduling the local notification
  /// via [ScheduledNotificationsService.scheduleCheckIn] — this
  /// action only persists the session. Returning the model lets the
  /// screen build the notification id from `session.sessionId`
  /// without a separate read.
  Future<SessionModel> startScheduledCheckIn({
    required ContactModel contact,
    required DateTime scheduledFor,
    int graceSeconds = 30,
    String? note,
  }) {
    // Generous session timeout (7 days + 4 h) so the Firestore
    // session doesn't auto-end before the notification fires even
    // for the longest allowed schedule.
    final sessionTimeout = const Duration(days: 7, hours: 4);
    return _service.createSessionForContact(
      contact: contact,
      timeout: sessionTimeout,
      kind: 'walk',
      walkMode: 'scheduled',
      walkExpiresAt: scheduledFor,
      walkScheduledFor: scheduledFor,
      walkGraceSeconds: graceSeconds,
      walkNote: note,
    );
  }

  /// @deprecated Kept for one release as an alias of
  /// [startSafetyTimer] so external callers don't break during the
  /// Walk-With-Me → Safety-Timer rename.
  Future<SessionModel> startWalkWithContact({
    required ContactModel contact,
    required Duration eta,
    String? note,
  }) {
    return startSafetyTimer(
      contact: contact,
      duration: eta,
      note: note,
    );
  }

  /// User tapped "I arrived safely" before the timer fired.
  /// Flips the session to ended (no SOS dispatched) and updates
  /// both the Firestore doc and the in-memory `_active` so the
  /// auto-expiry watcher skips the SOS path.
  Future<void> confirmWalkSafe(String sessionId) {
    return _service.confirmWalkSafe(sessionId);
  }

  /// Watch an existing session by id (Phone B / "receiver" use case).
  Stream<SessionModel?> watch(String sessionId) {
    return _service.watchSession(sessionId);
  }

  /// Start streaming the receiver's GPS to an existing session.
  void startReceiverStream(String sessionId) {
    _service.startReceiverStream(sessionId);
  }

  /// Stop the receiver GPS stream.
  void stopReceiverStream() {
    _service.stopReceiverStream();
  }

  /// Accept a pending contact-shared session. Flips the Firestore
  /// doc to `state: 'active'` and starts streaming the contact's
  /// GPS back to the session.
  Future<void> accept(String sessionId) {
    return _service.acceptSession(sessionId);
  }

  /// Decline (or cancel as the owner) a pending contact-shared
  /// session. Marks the doc `state: 'ended'`.
  Future<void> decline(String sessionId) {
    return _service.declineSession(sessionId);
  }

  /// End the current session.
  Future<void> end() => _service.endSession();
}

/// Sessions that have been shared with the current user (as receiver).
/// Source: `users/{myUid}/sharedSessions` (written by the owner phone
/// when they tap "Share Live Location"). Used by the home screen to
/// surface a banner so the receiver knows there's a session waiting.
class SharedSession {
  const SharedSession({
    required this.sessionId,
    required this.ownerUid,
    required this.ownerName,
    required this.shareUrl,
    required this.isActive,
    required this.state,
  });

  final String sessionId;
  final String ownerUid;
  final String ownerName;
  final String shareUrl;
  final bool isActive;
  final String state;

  bool get isPending => state == 'pending';
}

final sharedSessionsProvider = StreamProvider<List<SharedSession>>((ref) {
  final auth = FirebaseAuth.instance;
  return auth.authStateChanges().asyncExpand((user) {
    if (user == null) return Stream.value(<SharedSession>[]);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('sharedSessions')
        .where('isActive', isEqualTo: true)
        .snapshots()
        .map((snap) => snap.docs
            .map((d) => SharedSession(
                  sessionId: d.id,
                  ownerUid: d.data()['ownerUid'] as String? ?? '',
                  ownerName: d.data()['ownerName'] as String? ?? 'Contact',
                  shareUrl: d.data()['shareUrl'] as String? ?? '',
                  isActive: d.data()['isActive'] as bool? ?? false,
                  // Default to 'active' for sessions written before the
                  // pending/active lifecycle was introduced, so legacy
                  // docs still render with the existing banner copy.
                  state: d.data()['state'] as String? ?? 'active',
                ))
            .toList());
  });
});
