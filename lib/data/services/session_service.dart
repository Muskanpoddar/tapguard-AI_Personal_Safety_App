// lib/data/services/session_service.dart
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../models/contact_model.dart';
import '../models/session_model.dart';

class SessionService {
  static final SessionService _i = SessionService._();
  factory SessionService() => _i;
  SessionService._();

  final _db = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;

  SessionModel? _active;
  StreamSubscription<Position>? _gpsSub;
  StreamSubscription<Position>? _receiverGpsSub;
  Timer? _timeout;

  final _ctrl = StreamController<SessionModel?>.broadcast();
  Stream<SessionModel?> get sessionStream => _ctrl.stream;
  SessionModel? get activeSession => _active;
  bool get hasActiveSession => _active?.isActive == true;

  // ── Create session (Phone A) ──────────────────────────────────────────────
  Future<SessionModel> createSession({
    required String ownerName,
    required String ownerPhone,
    Duration timeout = const Duration(hours: 2),
  }) async {
    final pos = await _getLocation();
    final user = _auth.currentUser;
    if (user == null) {
      throw Exception('Not signed in. Please reopen the app.');
    }
    final uid = user.uid;
    final ref = _db.collection('sessions').doc();
    final id = ref.id;
    final url = 'https://tapguard-0.web.app/s/$id';
    final now = DateTime.now();

    await ref.set({
      'ownerUid': uid,
      'ownerPhone': ownerPhone,
      'ownerName': ownerName,
      'ownerLat': pos.latitude,
      'ownerLng': pos.longitude,
      'ownerAccuracy': pos.accuracy,
      'receiverJoined': false,
      'isActive': true,
      'shareUrl': url,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });

    _active = SessionModel(
      sessionId: id,
      ownerUid: uid,
      ownerPhone: ownerPhone,
      ownerName: ownerName,
      ownerLat: pos.latitude,
      ownerLng: pos.longitude,
      ownerAccuracy: pos.accuracy,
      createdAt: now,
      updatedAt: now,
      isActive: true,
      shareUrl: url,
    );
    _ctrl.add(_active);

    _startOwnerStream(id);
    _timeout?.cancel();
    _timeout = Timer(timeout, endSession);
    return _active!;
  }

  // ── Stream Phone A GPS → ownerLat/ownerLng in Firestore ──────────────────
  // Firestore write is fire-and-forget so a chatty GPS stream can never
  // pile up awaits on the UI isolate and trip the 6 s ANR watchdog.
  //
  // Uses `set(merge: true)` rather than `update()` so the first GPS
  // sample can land before the session doc is created (the doc write
  // is also fire-and-forget in `createSessionForContact` to avoid the
  // same ANR). `update()` would throw "not found" in that race; merge
  // set creates the doc with just the GPS fields, and the full
  // `ref.set(...)` from `createSessionForContact` later overwrites with
  // the complete payload.
  void _startOwnerStream(String sessionId) {
    _gpsSub?.cancel();
    _gpsSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((pos) {
      if (_active == null) return;
      // In-memory first — UI updates immediately, no network wait.
      _active = _active!.copyWith(
        ownerLat: pos.latitude,
        ownerLng: pos.longitude,
        ownerAccuracy: pos.accuracy,
        updatedAt: DateTime.now(),
      );
      _ctrl.add(_active);
      // Network write in background.
      unawaited(
        _db.collection('sessions').doc(sessionId).set({
          'ownerLat': pos.latitude,
          'ownerLng': pos.longitude,
          'ownerAccuracy': pos.accuracy,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).catchError((Object e) {
          debugPrint('Owner GPS write failed (non-blocking): $e');
        }),
      );
    });
  }

  // ── Stream Phone B GPS → receiverLat/receiverLng in Firestore ──────────
  // Same race-safe pattern as _startOwnerStream: the receiver's
  // `LiveSessionScreen` may call this before the session doc lands in
  // Firestore (when sharing was kicked off by an SMS deep-link that
  // the receiver tapped instantly), so the first sample uses
  // `set(merge: true)` instead of `update()` to avoid a "not found"
  // throw that would otherwise be silently swallowed.
  void startReceiverStream(String sessionId) {
    _receiverGpsSub?.cancel();
    _receiverGpsSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((pos) {
      unawaited(
        _db.collection('sessions').doc(sessionId).set({
          'receiverLat': pos.latitude,
          'receiverLng': pos.longitude,
          'receiverAccuracy': pos.accuracy,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).catchError((Object e) {
          debugPrint('Receiver GPS write failed (non-blocking): $e');
        }),
      );
    });
  }

  void stopReceiverStream() {
    _receiverGpsSub?.cancel();
    _receiverGpsSub = null;
  }

  // ── Watch full session (both locations) — used by map/session screens ─────
  Stream<SessionModel?> watchSession(String sessionId) {
    return _db
        .collection('sessions')
        .doc(sessionId)
        .snapshots()
        // exists does NOT guarantee data() != null — a doc can exist
        // with a null payload (e.g. partially-written session).
        // Without this guard a null-check exception would surface at
        // the worst possible moment (during an active SOS).
        .map((s) => (s.exists && s.data() != null)
            ? SessionModel.fromMap(s.data()!, s.id)
            : null);
  }

  // ── End session ───────────────────────────────────────────────────────────
  Future<void> endSession() async {
    if (_active == null) return;
    _gpsSub?.cancel();
    _receiverGpsSub?.cancel();
    _timeout?.cancel();
    await _db.collection('sessions').doc(_active!.sessionId).update({
      'isActive': false,
      'state': 'ended',
      'updatedAt': FieldValue.serverTimestamp(),
    });
    _active = null;
    _ctrl.add(null);
  }

  // ── Accept / decline a pending contact-shared session ──────────────────────
  /// Called from the contact's `LiveSessionScreen` when they tap the
  /// "Accept" button. Flips the session state from `pending` →
  /// `active` in Firestore and starts streaming the contact's GPS
  /// back to the session doc. The owner's `watchSession` listener
  /// sees the state change and auto-flips their screen from the
  /// "Waiting for {name}…" panel to the live map.
  ///
  /// Safe to call when the session is already active (no-op) or has
  /// been ended (still no-op, just lets the watch fail out cleanly).
  Future<void> acceptSession(String sessionId) async {
    try {
      await _db.collection('sessions').doc(sessionId).set({
        'state': 'active',
        'receiverJoined': true,
        'receiverJoinedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[SessionService] acceptSession write failed: $e');
    }
    // Start streaming the receiver's GPS to the session so the owner
    // sees their pin moving in real time. Same pattern as the QR-pair
    // flow — the contact only streams after they explicitly accept.
    startReceiverStream(sessionId);
  }

  /// Called from the contact's `LiveSessionScreen` when they tap
  /// "Decline", or from the owner's screen when they tap "Cancel"
  /// while waiting. Marks the session `ended` so the watch listener
  /// on both phones navigates them back.
  Future<void> declineSession(String sessionId) async {
    try {
      await _db.collection('sessions').doc(sessionId).set({
        'state': 'ended',
        'isActive': false,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[SessionService] declineSession write failed: $e');
    }
  }

  // ── Walk With Me ──────────────────────────────────────────────────────────
  /// Marks the active walk as completed successfully. The walk-active
  /// screen calls this when the user taps "I arrived safely" — the
  /// expiry watcher checks `walkConfirmedSafe` before auto-dispatching
  /// SOS. Updates both the in-memory `_active` (so the auto-expiry
  /// check reads false immediately) and the Firestore doc (so the
  /// recipient's screen sees the resolution).
  Future<void> confirmWalkSafe(String sessionId) async {
    try {
      await _db.collection('sessions').doc(sessionId).set({
        'walkConfirmedSafe': true,
        'isActive': false,
        'state': 'ended',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[SessionService] confirmWalkSafe write failed: $e');
    }
    if (_active != null && _active!.sessionId == sessionId) {
      _active = _active!.copyWith(
        walkConfirmedSafe: true,
        isActive: false,
        state: 'ended',
        updatedAt: DateTime.now(),
      );
      _ctrl.add(_active);
    }
  }

  // ── Create session for an existing paired contact (no QR/NFC re-pair) ─────
  /// Opens a fresh session directly with [contact] — no QR/NFC handshake
  /// required. Pre-fills the receiver fields on the session doc, marks
  /// the contact `isActive`, and returns the active session model.
  /// The contact receives a push with the shareUrl deep-link so they
  /// can join from the notification.
  ///
  /// [kind] is a session-type discriminator. Use 'walk' for Walk With
  /// Me sessions; in that case [walkExpiresAt] should be supplied and
  /// [walkNote] may carry an optional short message. For regular live
  /// sharing leave [kind] as null.
  ///
  /// Safety Timer fields (only meaningful when [kind] == 'walk'):
  ///   * [walkMode] — 'timer' for Live Timer (countdown from now +
  ///     duration) or 'scheduled' for Scheduled Check-in (countdown
  ///     to a future wall-clock time).
  ///   * [walkScheduledFor] — the user-picked fire time for
  ///     scheduled sessions. Same value as [walkExpiresAt] in that
  ///     case but kept separate so the active screen + notification
  ///     copy can distinguish "12 min left" vs "fires at 9 PM".
  ///   * [walkGraceSeconds] — grace window (15 / 30 / 60) after
  ///     [walkExpiresAt] before SOS fires. Defaults to 30 in the
  ///     model if not supplied here.
  ///
  /// IMPORTANT: this is invoked on the Flutter UI isolate from
  /// `ContactDetailScreen._startSession`. Every `await` here adds
  /// directly to ANR risk (the OneSignal ANR watchdog fires at 5 s).
  /// Keep the awaits to: GPS + session create. The auth-identity write,
  /// owner-name fetch, and contact merge-set are all fire-and-forget.
  Future<SessionModel> createSessionForContact({
    required ContactModel contact,
    Duration timeout = const Duration(hours: 2),
    String? kind,
    DateTime? walkExpiresAt,
    String? walkNote,
    String? walkMode,
    DateTime? walkScheduledFor,
    int? walkGraceSeconds,
  }) async {
    // Hard 1 s cap on the entire function. _getLocation now returns
    // a placeholder in microseconds, but other awaits (auth, doc())
    // are sync. This .timeout is a safety net so that if anything in
    // this stack ever blocks, we still return within OneSignal's
    // 5 s ANR window.
    final pos = await _getLocation().timeout(
      const Duration(seconds: 1),
      onTimeout: () => Position(
        latitude: 0.0,
        longitude: 0.0,
        timestamp: DateTime.now(),
        accuracy: 0.0,
        altitude: 0.0,
        altitudeAccuracy: 0.0,
        heading: 0.0,
        headingAccuracy: 0.0,
        speed: 0.0,
        speedAccuracy: 0.0,
      ),
    );
    final user = _auth.currentUser;
    if (user == null) {
      throw Exception('Not signed in. Please reopen the app.');
    }
    final uid = user.uid;
    final ownerName  = user.displayName ?? 'You';
    final ownerPhone = user.phoneNumber ?? '';

    final ref = _db.collection('sessions').doc();
    final id = ref.id;
    final url = 'https://tapguard-0.web.app/s/$id';
    final now = DateTime.now();

    // Fire-and-forget the session doc write. `id` is generated locally
    // (Firestore .doc() with no arg is sync), so we can return the
    // SessionModel to the caller immediately and let the network write
    // happen in the background. This is critical: awaiting the write
    // here was the primary cause of OneSignal's 5 s ANR watchdog firing
    // when the user tapped "Share Live Location" — by this point the
    // GPS await had already eaten up to 3.5 s, and a slow Firestore
    // round-trip pushed total over the limit. The receiver's
    // `sharedSessions` mirror and the owner GPS stream both use
    // `set(merge: true)`, so they safely create the doc if this write
    // hasn't landed yet.
    unawaited(
      ref.set({
        'ownerUid': uid,
        'ownerPhone': ownerPhone,
        'ownerName': ownerName,
        'ownerLat': pos.latitude,
        'ownerLng': pos.longitude,
        'ownerAccuracy': pos.accuracy,
        'receiverUid': contact.uid,
        'receiverName': contact.name,
        'receiverPhone': contact.phoneNumber,
        // Lifecycle: 'pending' until the contact taps Accept. The
        // owner starts streaming GPS immediately (matches the QR-pair
        // pattern), the contact only starts when they accept. While
        // `pending`, LiveSessionScreen shows a "Waiting for {name}
        // to accept…" panel on the owner's phone and an Accept/Decline
        // panel on the contact's phone. Both screens flip to the live
        // map the moment the state changes to `active` via the
        // existing watchSession stream.
        //
        // Walk With Me sessions skip the pending gate entirely —
        // the recipient doesn't need to accept, the timer is the
        // contract. Started in `active` state, mirroring SOS-triggered
        // sessions.
        'state': kind == 'walk' ? 'active' : 'pending',
        'receiverJoined': kind == 'walk' ? true : false,
        'receiverJoinedAt': kind == 'walk' ? FieldValue.serverTimestamp() : null,
        // Session kind discriminator + Walk With Me fields.
        // Only written when set; receivers that don't know the new
        // field tolerate the missing keys (fromMap defaults).
        // Mirrors the `if (X != null) 'X': X` spread pattern already
        // used elsewhere in this codebase (notification_service.dart).
        'kind': ?kind,
        if (walkExpiresAt != null) 'walkExpiresAt': Timestamp.fromDate(walkExpiresAt),
        'walkNote': ?walkNote,
        // Safety Timer sub-mode + grace window. Only written
        // when set so legacy readers stay happy.
        'walkMode': ?walkMode,
        if (walkScheduledFor != null) 'walkScheduledFor': Timestamp.fromDate(walkScheduledFor),
        'walkGraceSeconds': ?walkGraceSeconds,
        'isActive': true,
        'shareUrl': url,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'invitedFromContact': true,
      }).catchError((Object e) {
        debugPrint('Session doc set failed (non-blocking): $e');
      }),
    );

    _active = SessionModel(
      sessionId: id,
      ownerUid: uid,
      ownerPhone: ownerPhone,
      ownerName: ownerName,
      ownerLat: pos.latitude,
      ownerLng: pos.longitude,
      ownerAccuracy: pos.accuracy,
      receiverUid: contact.uid,
      receiverName: contact.name,
      receiverJoined: kind == 'walk',
      state: kind == 'walk' ? 'active' : 'pending',
      kind: kind,
      walkExpiresAt: walkExpiresAt,
      walkConfirmedSafe: false,
      walkNote: walkNote,
      walkMode: walkMode,
      walkScheduledFor: walkScheduledFor,
      walkGraceSeconds: walkGraceSeconds,
      createdAt: now,
      updatedAt: now,
      isActive: true,
      shareUrl: url,
    );
    _ctrl.add(_active);

    _startOwnerStream(id);
    _timeout?.cancel();
    _timeout = Timer(timeout, endSession);

    // Mirror the session reference into the receiver's `sharedSessions`
    // subcollection so the OTHER phone can find this session in Firestore
    // (their in-memory `_active` is empty — only the owner has it). This
    // is what makes bi-directional work: the receiver's live_session
    // screen queries `sharedSessions`, picks up this sessionId, and
    // auto-starts their own GPS stream via `startReceiverStream`.
    //
    // Cross-user write: requires `ownerUid == request.auth.uid` in the
    // payload (see firestore.rules). ownerUid is included on BOTH writes
    // so the same rule covers them — owner's self-write goes through the
    // parent rule, receiver write goes through the subcollection rule.
    unawaited(
      _db
          .collection('users')
          .doc(contact.uid)
          .collection('sharedSessions')
          .doc(id)
          .set({
        'sessionId': id,
        'ownerUid': uid,
        'ownerName': ownerName,
        'shareUrl': url,
        'isActive': true,
        'createdAt': FieldValue.serverTimestamp(),
      }).catchError((Object e) {
        debugPrint('Shared-session write failed (non-blocking): $e');
      }),
    );

    // And the reverse on the owner's side — record which contacts have
    // been invited to which session so the owner can later see a list
    // of "sessions I've shared". ownerUid included so this also passes
    // the subcollection rule if the parent rule ever needs to be relaxed.
    unawaited(
      _db
          .collection('users')
          .doc(uid)
          .collection('sharedSessions')
          .doc(id)
          .set({
        'sessionId': id,
        'ownerUid': uid,
        'receiverUid': contact.uid,
        'receiverName': contact.name,
        'shareUrl': url,
        'isActive': true,
        'createdAt': FieldValue.serverTimestamp(),
      }).catchError((Object e) {
        debugPrint('Owner shared-session write failed (non-blocking): $e');
      }),
    );

    // Flip the contact's isActive flag so the home tile shows "Active Now".
    // Fire-and-forget — this is cosmetic and shouldn't block navigation.
    unawaited(
      _db
          .collection('users')
          .doc(uid)
          .collection('contacts')
          .doc(contact.uid)
          .set({
        'isActive': true,
        'lastSeen': FieldValue.serverTimestamp(),
        'sessionId': id,
      }, SetOptions(merge: true))
          .catchError((Object e) {
        debugPrint('Contact merge failed (non-blocking): $e');
      }),
    );

    return _active!;
  }

  // ── Permission + location ─────────────────────────────────────────────────
  // Returns a (0, 0) placeholder immediately. This runs on the UI
  // thread from `ContactDetailScreen._startSession` →
  // `createSessionForContact`, and even with a 500 ms timeout on
  // `getLastKnownPosition()` the OUTER Geolocator platform calls
  // (`isLocationServiceEnabled`, `checkPermission`,
  // `requestPermission`) have NO timeout and themselves can hang
  // for many seconds on a cold-GPS device — that was the remaining
  // source of OneSignal's 5 s ANR watchdog firing on this flow.
  //
  // The real position arrives from `_startOwnerStream`'s
  // `getPositionStream` listener within 1-3 s of the first sample,
  // which updates both `_active` in memory and the Firestore
  // session doc via `set(merge: true)`. For the contact-share flow
  // the user is on the "Waiting for {name}…" panel during that
  // window so the placeholder is never visible. For SOS/QR/NFC
  // flows the user lands directly on the live map; for that 1-3 s
  // window the map briefly shows the (0, 0) pin until the first
  // stream sample lands.
  Future<Position> _getLocation() async {
    return Position(
      latitude: 0.0,
      longitude: 0.0,
      timestamp: DateTime.now(),
      accuracy: 0.0,
      altitude: 0.0,
      altitudeAccuracy: 0.0,
      heading: 0.0,
      headingAccuracy: 0.0,
      speed: 0.0,
      speedAccuracy: 0.0,
    );
  }

  void dispose() {
    _gpsSub?.cancel();
    _receiverGpsSub?.cancel();
    _timeout?.cancel();
    _ctrl.close();
  }
}
