// lib/data/services/notification_service.dart
//
// Uses OneSignal for push notifications (completely free, no billing needed)
// OneSignal App ID: f6df91d0-1058-4e27-9884-31cc4a53e480
//
// FLOW:
//  1. On login → save OneSignal player ID to Firestore
//  2. Timer ends on Phone A → get contact's player ID from Firestore
//  3. Call OneSignal REST API → Phone B gets push notification + vibration
//
// SECURITY NOTE: the REST API key below ships inside the APK. Anyone
// who unpacks the APK can use it to send push notifications to your
// users (impersonating your app). They cannot read user data. The
// only fully secure alternative is a server-side proxy, which would
// require Firebase billing (Blaze plan) — not viable for this free
// app. Keep this in mind if user base grows.

import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:onesignal_flutter/onesignal_flutter.dart';
import 'package:vibration/vibration.dart';

import '../../core/routes/app_routes.dart';
import '../../main.dart' show rootNavigatorKey;

class NotificationService {
  static final NotificationService _i = NotificationService._();
  factory NotificationService() => _i;
  NotificationService._();

  // ─── OneSignal keys loaded from .env at runtime ───────────────────────────
  // Throws clearly if missing instead of silently using a stale value.
  static String get _appId =>
      dotenv.maybeGet('ONESIGNAL_APP_ID') ?? _missing('ONESIGNAL_APP_ID');

  // SECURITY NOTE: the REST API key still ships inside the APK.
  // Anyone who unpacks the APK can use it to send push notifications
  // to your users (impersonating your app). They cannot read user
  // data. The only fully secure alternative is a server-side proxy,
  // which would require Firebase billing (Blaze plan) — not viable
  // for this free app. Keep this in mind if user base grows.
  static String get _restApiKey =>
      dotenv.maybeGet('ONESIGNAL_REST_API_KEY') ??
      _missing('ONESIGNAL_REST_API_KEY');

  static String _missing(String key) {
    throw StateError(
      'NotificationService: missing "$key" in .env — see docs/SECURITY.md',
    );
  }

  // Set to `true` the first time a OneSignal REST call returns 401.
  // All subsequent `sendNotificationToUser` calls short-circuit and
  // return `false` immediately, so the contact doesn't get a 401 in
  // their logcat for every Save/Start/Walk action. Reset this flag
  // after rotating `ONESIGNAL_REST_API_KEY` in `.env`.
  static bool _restAuthBroken = false;

  // Cached diagnostic — printed once when the first 401 fires so the
  // developer doesn't have to dig through docs to find out which
  // dashboard value OneSignal needs.
  static String? _restAuthDiagnostic;

  /// Exposed for unit tests + the Profile screen (which shows a
  /// "Push notifications unavailable — see console" banner once
  /// this is true).
  static bool get isRestAuthBroken => _restAuthBroken;
  static String? get restAuthDiagnostic => _restAuthDiagnostic;

  /// Hot-reload + dev helper: clear the broken flag after rotating
  /// `ONESIGNAL_REST_API_KEY` so the next push attempt actually fires.
  @visibleForTesting
  static void resetRestAuthForTesting() {
    _restAuthBroken = false;
    _restAuthDiagnostic = null;
  }

  // Lazy: avoids triggering `FirebaseFirestore.instance` /
  // `FirebaseAuth.instance` at construction time. Useful for
  // unit tests that exercise services which depend on this
  // singleton before `Firebase.initializeApp()` has run -- the
  // constructor no longer throws, so dependency injection in
  // tests doesn't have to dodge a "no Firebase App" exception
  // just to instantiate.
  FirebaseFirestore get _db => FirebaseFirestore.instance;
  FirebaseAuth get _auth => FirebaseAuth.instance;

  // ── Initialize — call once in main.dart ──────────────────────────────────
  // Sets up every trigger that should re-save the OneSignal player
  // ID for the current user:
  //   • on app start (cold boot)
  //   • on Firebase Auth state change (login / link / refresh)
  //   • on OneSignal subscription state change (initial / refresh)
  //   • on OneSignal permission change (user grants later)
  //   • on app foreground (subscription may have rotated)
  // Together these guarantee the Firestore `oneSignalPlayerId` field
  // is never stale for an authenticated user.
  Future<void> initialize() async {
    // 1. Initialize OneSignal
    OneSignal.initialize(_appId);

    // 2. Request notification permission
    await OneSignal.Notifications.requestPermission(true);

    // 3. Save player ID whenever the OneSignal subscription changes
    OneSignal.User.pushSubscription.addObserver((state) {
      final playerId = state.current.id;
      if (playerId != null) {
        _savePlayerId(playerId);
      }
    });

    // 3b. Save when the user grants permission later (OneSignal
    //     creates the subscription async in that case).
    OneSignal.Notifications.addPermissionObserver((state) {
      debugPrint('[Notif] OneSignal permission changed → $state');
      unawaited(retrySavePlayerId());
    });

    // 4. Handle foreground notifications
    OneSignal.Notifications.addForegroundWillDisplayListener((event) {
      event.notification.display();

      final type = event.notification.additionalData?['type'] ?? '';
      _vibrateForType(type);
    });

    // 5. Handle notification taps — route the user to the right screen
    //    based on the notification `type`.
    //    Supported types (set by the sender in the push payload's
    //    `data` field):
    //      • session_invite → opens LiveSessionScreen so the receiver
    //                         can Accept/Decline the live-location share
    //      • timer_ended    → opens LiveMapScreen so the contact can
    //                         see the owner's last-known location
    //      • user_safe      → opens HomeScreen
    //      • session_ended  → opens HomeScreen
    OneSignal.Notifications.addClickListener((event) {
      final data = event.notification.additionalData ?? <String, dynamic>{};
      final type = data['type'] as String? ?? '';
      final sessionId = data['sessionId'] as String?;

      debugPrint(
        'Notification tapped: type=$type sessionId=$sessionId',
      );

      // Wait until auth + the navigator are ready before pushing.
      // The OneSignal click listener can fire before Flutter's first
      // frame is built (cold start via notification tap), so guard
      // against an unready navigator.
      unawaited(_navigateForNotification(type, sessionId));
    });

    // 6. Re-save on every Firebase Auth state change. Covers:
    //    • anonymous sign-in (main.dart)
    //    • email-link upgrade (OTP screen)
    //    • returning user with cached credentials
    //    • account switch (future)
    FirebaseAuth.instance.authStateChanges().listen((user) {
      if (user == null) return;
      debugPrint('[Notif] auth changed (${user.uid}) — saving player ID');
      unawaited(retrySavePlayerId());
    });

    // 7. Re-save whenever the app comes to the foreground. The
    //    OneSignal SDK can rotate the player ID, and a fresh login
    //    on a different network may not have triggered the
    //    subscription observer yet.
    WidgetsBinding.instance.addObserver(_AppLifecycleObserver(this));

    // 8. Try to save player ID immediately (no-op if not ready)
    await _saveCurrentPlayerId();
  }

  // ── Navigation helper for notification taps ───────────────────────────────
  // Routes a tapped notification to the appropriate screen. If the
  // user isn't authenticated yet, wait for auth to settle (up to 5 s)
  // and bail out cleanly otherwise — the notification still showed,
  // they just won't be auto-routed to a session they can't view.
  Future<void> _navigateForNotification(
    String type,
    String? sessionId,
  ) async {
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      // Navigator not mounted yet — try again on next frame. Capped
      // retries so a stuck cold-start never spins forever.
      _navRetryDepth++;
      if (_navRetryDepth > 20) {
        debugPrint('[Notif] click: navigator never ready — dropping');
        _navRetryDepth = 0;
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return _navigateForNotification(type, sessionId);
    }
    _navRetryDepth = 0;

    // Wait briefly for auth to settle on cold-start (max 5 s).
    for (var i = 0; i < 20; i++) {
      if (_auth.currentUser != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (_auth.currentUser == null) {
      debugPrint('[Notif] click: no auth user — letting user land on splash');
      return;
    }

    switch (type) {
      case 'session_invite':
        // Bind directly to the session id from the notification —
        // LiveSessionScreen now reads it from route arguments, which
        // is the only reliable way for the receiver phone to land
        // on the right session (auto-discovery from sharedSessions
        // can pick a stale active doc from a previous share).
        navigator.pushNamed(
          AppRoutes.liveSession,
          arguments: {'sessionId': ?sessionId},
        );
        break;
      case 'timer_ended':
        // Same pattern — bind to the specific session whose timer
        // ended, not whatever active session this device happens
        // to know about.
        navigator.pushNamed(
          AppRoutes.liveMap,
          arguments: {'sessionId': ?sessionId},
        );
        break;
      case 'user_safe':
      case 'session_ended':
        navigator.pushNamedAndRemoveUntil(
          AppRoutes.home,
          (route) => route.isFirst,
        );
        break;
      case 'walk_started':
        // Walk With Me invite — opens the live map so the recipient
        // can follow the owner's walk and see the ETA timer.
        navigator.pushNamed(
          AppRoutes.liveMap,
          arguments: {'sessionId': ?sessionId},
        );
        break;
      case 'walk_safe':
        // Walk completed without incident — sends recipient to home.
        navigator.pushNamedAndRemoveUntil(
          AppRoutes.home,
          (route) => route.isFirst,
        );
        break;
      case 'walk_expired':
        // Walk timer expired without confirmation — the walk has
        // already auto-dispatched SOS, so the recipient lands on the
        // map showing the owner's last-known location.
        navigator.pushNamed(
          AppRoutes.liveMap,
          arguments: {'sessionId': ?sessionId},
        );
        break;
      case 'scheduled_checkin_ping':
        // Local notification fired by the user's own Safety Timer
        // at the user-picked future time. Tap opens the active
        // screen in prompt mode so the user can confirm safe or
        // let the grace window fire SOS.
        navigator.pushNamed(
          AppRoutes.safetyTimerActive,
          arguments: {'sessionId': ?sessionId},
        );
        break;
      default:
        debugPrint('[Notif] click: unknown type "$type" — no-op');
    }
  }

  // Bounded retry counter so a stuck cold-start doesn't infinite-loop
  // in `_navigateForNotification`. Reset on success.
  int _navRetryDepth = 0;

  // ── Save player ID to Firestore ───────────────────────────────────────────
  Future<void> _saveCurrentPlayerId() async {
    try {
      final playerId = OneSignal.User.pushSubscription.id;
      if (playerId != null && playerId.isNotEmpty) {
        await _savePlayerId(playerId);
      }
    } catch (e) {
      debugPrint('Error getting player ID: $e');
    }
  }

  // ── Public retry — call after login ───────────────────────────────────────
  // OneSignal may not have a player ID immediately after launch
  // (push subscription is created async after permission grant).
  // This polls up to ~30 s and writes to Firestore as soon as the
  // ID becomes available. Safe to call from any post-auth point.
  Future<String?> retrySavePlayerId({
    Duration maxWait = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(maxWait);
    final backoffs = <Duration>[
      const Duration(seconds: 1),
      const Duration(seconds: 2),
      const Duration(seconds: 3),
      const Duration(seconds: 5),
      const Duration(seconds: 8),
      const Duration(seconds: 11),
    ];

    for (final wait in backoffs) {
      try {
        final id = OneSignal.User.pushSubscription.id;
        if (id != null && id.isNotEmpty) {
          await _savePlayerId(id);
          return id;
        }
      } catch (e) {
        debugPrint('retrySavePlayerId poll error: $e');
      }
      if (DateTime.now().add(wait).isAfter(deadline)) break;
      await Future.delayed(wait);
    }

    // One last shot with whatever's there now
    try {
      final id = OneSignal.User.pushSubscription.id;
      if (id != null && id.isNotEmpty) {
        await _savePlayerId(id);
        return id;
      }
    } catch (_) {}
    debugPrint('retrySavePlayerId: no player ID after ${maxWait.inSeconds}s');
    return null;
  }

  // Memo of the most-recent successfully-saved player ID + uid pair.
  // OneSignal's pushSubscription observer fires on every subscription
  // *state* change, not just on actual ID rotation — the SDK churns
  // state on app foreground, permission flips, and lifecycle events.
  // Without this guard we'd write the same `set(merge: true)` to
  // Firestore 4-8× per minute, which on the previous device was
  // visible as a stream of warning logs and correlated with the
  // 6 s OneSignal-ANR crashes (concurrent set() calls contending on
  // the same document path and holding the platform main thread).
  String? _lastSavedPlayerId;
  String? _lastSavedPlayerIdForUid;

  /// In-flight save Future — used to coalesce parallel calls. If
  /// `addObserver` fires three times in 50 ms, only one Firestore
  /// write is dispatched; the rest await the same Future.
  Future<void>? _saveInFlight;

  Future<void> _savePlayerId(String playerId) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      debugPrint('[Notif] _savePlayerId: no auth user yet — skipping');
      return;
    }

    // Idempotency: bail out before even touching Firestore if the
    // exact same ID was already saved for this uid. Cheap O(1) check,
    // eliminates >90 % of redundant writes during the app's first
    // few minutes where OneSignal fires observers liberally.
    if (_lastSavedPlayerId == playerId &&
        _lastSavedPlayerIdForUid == uid) {
      return;
    }

    // Coalesce concurrent invocations: if a save is already running,
    // wait for it instead of issuing a duplicate write.
    final existing = _saveInFlight;
    if (existing != null) {
      return existing;
    }
    final completer = Future<void>(() async {
      // Retry once after a short delay if Firestore is unreachable
      // (DNS glitch, cold start, etc.). Most calls succeed on the
      // first try; the retry handles the flaky-network case.
      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          await _db.collection('users').doc(uid).set({
            'oneSignalPlayerId': playerId,
            // Alias so any caller looking for `fcmToken` finds the
            // push target too. Same string in both fields.
            'fcmToken': playerId,
            'playerIdUpdatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
          debugPrint('OneSignal player ID saved: $playerId (uid=$uid)');
          _lastSavedPlayerId = playerId;
          _lastSavedPlayerIdForUid = uid;
          return;
        } catch (e) {
          debugPrint('[Notif] save attempt $attempt failed: $e');
          if (attempt == 2) rethrow;
          await Future.delayed(const Duration(seconds: 2));
        }
      }
    });
    _saveInFlight = completer;
    try {
      await completer;
    } finally {
      _saveInFlight = null;
    }
  }

  // ── Send notification to a specific user ─────────────────────────────────
  // Direct OneSignal REST API call. Server-side proxy would need
  // Firebase billing, which is not viable for this free app.
  Future<bool> sendNotificationToUser({
    required String targetUid,
    required String title,
    required String body,
    required String type,
    Map<String, String>? extraData,
  }) async {
    // Placeholder UIDs (e.g. 'qr_contact_1783105180829', 'nfc_*') come
    // from pairings where the remote party was never authenticated, so
    // there is no real /users/{uid} doc and the Firestore rule denies
    // cross-user reads anyway. Skip the push instead of waiting for
    // PERMISSION_DENIED.
    if (targetUid.startsWith('qr_contact_') ||
        targetUid.startsWith('nfc_') ||
        targetUid.contains('/') ||
        targetUid.isEmpty) {
      debugPrint('Skipping push for non-account contact uid: $targetUid');
      return false;
    }

    try {
      // 0. Short-circuit if a previous call already established the
      //    REST API key is invalid. Stops the 401 from spamming the
      //    log every time the user taps Share/Start Session/Walk.
      if (_restAuthBroken) {
        return false;
      }

      // 1. Get target user's OneSignal player ID from Firestore
      final userDoc = await _db.collection('users').doc(targetUid).get();
      if (!userDoc.exists) return false;

      final playerId = userDoc.data()?['oneSignalPlayerId'] as String?;
      if (playerId == null || playerId.isEmpty) {
        debugPrint('No player ID for user $targetUid');
        return false;
      }

      // 2. Send via OneSignal REST API
      final data = {'type': type, ...?extraData};

      // Use the `Key` auth scheme with the REST API Key — works on
      // every OneSignal plan (free / Pro / Enterprise), no User
      // Auth Key needed. `Basic` is the alternative header scheme
      // for the newer User Auth Key (long base64); we keep the
      // variable name `ONESIGNAL_REST_API_KEY` for .env parity.
      final response = await http.post(
        Uri.parse('https://onesignal.com/api/v1/notifications'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Key $_restApiKey',
        },
        body: jsonEncode({
          'app_id': _appId,
          'include_player_ids': [playerId],
          'headings': {'en': title},
          'contents': {'en': body},
          'data': data,
          'android_channel_id': 'tapguard_alerts',
          'priority': type == 'timer_ended' ? 10 : 5,
          'android_accent_color': type == 'timer_ended'
              ? 'FFFF3B30'
              : 'FF7C4DFF',
          'small_icon': 'ic_stat_onesignal_default',
        }),
      );

      if (response.statusCode == 200) {
        debugPrint('Notification sent to $targetUid ✅');
        return true;
      }

      // Branch on the status code. 401/403 are auth failures that
      // won't be fixed by retrying — flip the global short-circuit
      // flag and emit one consolidated diagnostic. Other failures
      // (4xx/5xx, timeouts) still get logged normally so we can
      // diagnose them later.
      if (response.statusCode == 401 || response.statusCode == 403) {
        _restAuthBroken = true;
        _restAuthDiagnostic =
            'ONESIGNAL REST API KEY REJECTED ($_appId)\n\n'
            'The value in .env (ONESIGNAL_REST_API_KEY) is being\n'
            'rejected by OneSignal via "Authorization: Key ..."\n'
            'auth. Most likely cause: the key was rotated on the\n'
            'OneSignal dashboard, or a different app\'s key was\n'
            'copied by mistake.\n\n'
            'Fix: open https://dashboard.onesignal.com → select\n'
            'the TapGuard app (App ID $_appId) → Settings →\n'
            'Keys & IDs → copy the REST API Key (the UUID below\n'
            'App ID) and paste it into ONESIGNAL_REST_API_KEY\n'
            'in .env.\n\n'
            'Until then all push alerts are disabled — SMS is used\n'
            'as the fallback delivery channel.';
        debugPrint('[Notif] ⚠ $_restAuthDiagnostic');
        return false;
      }

      debugPrint('Failed: ${response.statusCode} — ${response.body}');
      return false;
    } catch (e) {
      debugPrint('Error sending notification: $e');
      return false;
    }
  }

  // ── Send timer ended alert to ALL active contacts ─────────────────────────
  // Client-side fan-out. The `onTimerEnded` Firestore trigger in
  // functions/index.js also fires on the same session-doc update
  // (it tries to use FCM with these player IDs, which silently fails
  // because OneSignal IDs ≠ FCM tokens). This loop is what actually
  // delivers the alert today.
  Future<void> alertContactsTimerEnded({
    required String ownerUid,
    required String ownerName,
    required String sessionId,
  }) async {
    try {
      final contactsSnap = await _db
          .collection('users')
          .doc(ownerUid)
          .collection('contacts')
          .where('isActive', isEqualTo: true)
          .get();

      if (contactsSnap.docs.isEmpty) {
        debugPrint('No active contacts to alert');
        return;
      }

      for (final doc in contactsSnap.docs) {
        await sendNotificationToUser(
          targetUid: doc.id,
          title: '⚠️ Check on $ownerName',
          body:
              '$ownerName\'s safety timer has ended. Please check if they are safe!',
          type: 'timer_ended',
          extraData: {
            'sessionId': sessionId,
            'ownerUid': ownerUid,
            'ownerName': ownerName,
          },
        );
      }
    } catch (e) {
      debugPrint('Error alerting contacts: $e');
    }
  }

  // ── Send "I am Safe" notification ─────────────────────────────────────────
  Future<void> notifyContactsUserSafe({
    required String ownerUid,
    required String ownerName,
  }) async {
    try {
      final contactsSnap = await _db
          .collection('users')
          .doc(ownerUid)
          .collection('contacts')
          .where('isActive', isEqualTo: true)
          .get();

      for (final doc in contactsSnap.docs) {
        await sendNotificationToUser(
          targetUid: doc.id,
          title: '✅ $ownerName is Safe',
          body: '$ownerName has confirmed they are safe.',
          type: 'user_safe',
          extraData: {'ownerName': ownerName},
        );
      }
    } catch (e) {
      debugPrint('Error sending safe notification: $e');
    }
  }

  // ── Send session ended notification ───────────────────────────────────────
  Future<void> notifySessionEnded({
    required String ownerUid,
    required String ownerName,
  }) async {
    try {
      final contactsSnap = await _db
          .collection('users')
          .doc(ownerUid)
          .collection('contacts')
          .where('isPaired', isEqualTo: true)
          .get();

      for (final doc in contactsSnap.docs) {
        await sendNotificationToUser(
          targetUid: doc.id,
          title: '🔒 Session Ended',
          body: '$ownerName has ended their safety session.',
          type: 'session_ended',
          extraData: {'ownerName': ownerName},
        );
      }
    } catch (e) {
      debugPrint('Error sending session ended notification: $e');
    }
  }

  // ── Walk With Me notifications ────────────────────────────────────────────
  /// Sent to a single contact (the chosen recipient) when a walk
  /// starts. The contact receives the live-tracking push and the
  /// optional short note ("walking from library, ETA 5 min").
  Future<bool> notifyWalkStarted({
    required String targetUid,
    required String ownerName,
    required String sessionId,
    String? note,
  }) async {
    final body = note != null && note.isNotEmpty
        ? '$ownerName is walking. $note'
        : '$ownerName is on a Walk With Me — see their live location.';
    return sendNotificationToUser(
      targetUid: targetUid,
      title: '🚶 $ownerName started a walk',
      body: body,
      type: 'walk_started',
      extraData: {
        'sessionId': sessionId,
        'ownerUid': _auth.currentUser?.uid ?? '',
        'ownerName': ownerName,
        'walkNote': ?note,
      },
    );
  }

  /// Sent when the user confirms they arrived safely before the
  /// timer expired.
  Future<bool> notifyWalkSafe({
    required String targetUid,
    required String ownerName,
    required String sessionId,
  }) {
    return sendNotificationToUser(
      targetUid: targetUid,
      title: '✅ $ownerName arrived safely',
      body: '$ownerName confirmed they are safe. Walk complete.',
      type: 'walk_safe',
      extraData: {
        'sessionId': sessionId,
        'ownerName': ownerName,
      },
    );
  }

  /// Sent when the walk timer expired without "I arrived safely"
  /// confirmation. SOS has already been auto-dispatched; this push
  /// is so the recipient's screen lights up with the live map.
  Future<bool> notifyWalkExpired({
    required String targetUid,
    required String ownerName,
    required String sessionId,
  }) {
    return sendNotificationToUser(
      targetUid: targetUid,
      title: '⚠️ $ownerName missed their check-in',
      body:
          '$ownerName\'s walk timer expired. SOS is being dispatched — tap to view their live location.',
      type: 'walk_expired',
      extraData: {
        'sessionId': sessionId,
        'ownerUid': _auth.currentUser?.uid ?? '',
        'ownerName': ownerName,
      },
    );
  }

  // ── Vibration patterns ────────────────────────────────────────────────────
  Future<void> _vibrateForType(String type) async {
    if (!await Vibration.hasVibrator()) return;
    switch (type) {
      case 'timer_ended':
      case 'walk_expired':
        // Walk-expiry is "the timer went off" — same SOS-grade
        // triple-burst as timer_ended.
        Vibration.vibrate(
          pattern: [0, 800, 200, 800, 200, 800],
          intensities: [0, 255, 0, 255, 0, 255],
        );
        break;
      case 'user_safe':
      case 'walk_safe':
        Vibration.vibrate(duration: 300);
        break;
      case 'session_ended':
        Vibration.vibrate(pattern: [0, 300, 150, 300]);
        break;
      case 'walk_started':
        // Gentle confirm double-buzz when a new walk starts.
        Vibration.vibrate(pattern: [0, 200, 100, 200]);
        break;
      default:
        Vibration.vibrate(duration: 200);
    }
  }

  // ── Vibrate locally when timer ends ──────────────────────────────────────
  Future<void> vibrateTimerEnd() async {
    if (!await Vibration.hasVibrator()) return;
    Vibration.vibrate(
      pattern: [0, 1000, 300, 1000, 300, 1000],
      intensities: [0, 255, 0, 255, 0, 255],
    );
  }

  Future<void> stopVibration() async {
    if (await Vibration.hasVibrator()) Vibration.cancel();
  }
}

// ── App lifecycle observer ─────────────────────────────────────────────────
// Re-saves the OneSignal player ID whenever the app comes back to
// the foreground. OneSignal can rotate its player ID, and on a
// returning user we may not have caught the rotation while
// backgrounded.
class _AppLifecycleObserver with WidgetsBindingObserver {
  final NotificationService _svc;
  _AppLifecycleObserver(this._svc);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('[Notif] app resumed — saving player ID');
      unawaited(_svc.retrySavePlayerId());
    }
  }
}
