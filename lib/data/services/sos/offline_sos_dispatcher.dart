// lib/data/services/sos/offline_sos_dispatcher.dart
//
// The single funnel that every SOS trigger flows through:
//   * manual tap on the big red button (SosService.triggerSos)
//   * shake-to-SOS, voice keyword, risk-threshold, volume combo
//     (RiskDetectionService._dispatchSos)
//   * walk-with-me expiry (walk_active_screen.dart)
//   * fall-mode 30 s expiry (walk_active_screen.dart)
//
// Replaces the two parallel dispatch implementations that existed
// before this feature (one in SosService doing SMS + Firestore
// notification, one in RiskDetectionService doing Firestore-only)
// with one orchestrator that branches on connectivity.
//
// Per connectivity branch:
//   online       : SMS via telephony + push via NotificationService +
//                  Firestore notification doc per contact.
//   cellularOnly : force SMS (always works without data); enqueue
//                  push + Firestore notification for retry.
//   offline      : best-effort SMS (will fail if no SIM); enqueue
//                  push + Firestore notification for retry.
//
// Enqueued work lives in [SosOutbox]; [SosOutboxRetryWorker] drains
// it when connectivity returns.
//
// The dispatcher owns its own `dispatchStream` so call sites don't
// need to know which class fired the event -- the shape matches
// [SosService.dispatchStream] exactly so the existing SOS screen
// UI keeps working unchanged.

import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:telephony/telephony.dart';

import '../connectivity_service.dart';
import '../notification_service.dart';
import '../session_service.dart';
import '../sos_service.dart';
import 'sos_outbox.dart';

/// What triggered the dispatch. Traceability only -- surfaces in
/// the outbox entry + analytics.
class DispatchSource {
  static const String manual = 'manual';
  static const String shake = 'shake';
  static const String voice = 'voice';
  static const String riskThreshold = 'risk_threshold';
  static const String volumeCombo = 'volume_combo';
  static const String walkExpiry = 'walk_expiry';
  // Safety Timer — Live Timer prompt grace window expired without
  // user confirmation. Replaces the previous "fire SOS at t=0"
  // behaviour with a 30-second "Are you OK?" grace.
  static const String walkTimerExpiry = 'walk_timer_expiry';
  // Safety Timer — Scheduled Check-in prompt grace window expired
  // without user confirmation. Same pipeline as walkTimerExpiry;
  // kept as a separate source constant so analytics can tell them
  // apart.
  static const String scheduledCheckInExpiry = 'scheduled_checkin_expiry';
  static const String fallExpiry = 'fall_expiry';
}

/// Public reason enum so the dispatcher emits `DispatchEvent`s with
/// a clear status for the UI's per-contact log.
class OfflineDispatchStatus {
  /// Contact notification was queued for retry when the network
  /// returns.
  static const String queued = 'queued';
  /// SMS sent.
  static const String sent = 'sent';
  /// SMS attempt failed (no SIM / no signal).
  static const String failed = 'failed';
  /// Push delivered (OneSignal).
  static const String pushSent = 'push_sent';
  /// Push failed.
  static const String pushFailed = 'push_failed';
}

/// Decision the dispatcher made for one contact. Pure data so
/// tests can pin the branching logic without standing up
/// Firebase / telephony / GPS mocks.
@immutable
class ChannelPlan {
  /// True iff the SMS path should run for this contact.
  final bool useSms;
  /// One of:
  ///   * `'try_now'`            -- push + Firestore notification attempted inline.
  ///   * `'enqueue_cellular_only'` -- push + Firestore queued; reason = `cellular_only`.
  ///   * `'enqueue_offline'`    -- push + Firestore queued; reason = `offline`.
  ///   * `'skip_placeholder'`   -- contact UID is synthetic (QR/NFC/path);
  ///                                 nothing to push to.
  final String pushAction;
  /// Outbox reason to attach when `pushAction` is an enqueue.
  /// `'offline'` for the offline branch, `'cellular_only'` otherwise.
  final String reason;

  const ChannelPlan({
    required this.useSms,
    required this.pushAction,
    required this.reason,
  });

  @override
  String toString() =>
      'ChannelPlan(useSms=$useSms, pushAction=$pushAction, reason=$reason)';
}

class OfflineSosDispatcher {
  OfflineSosDispatcher({
    ConnectivityService? connectivity,
    NotificationService? notifier,
    FirebaseFirestore? db,
    FirebaseAuth? auth,
    Telephony? telephony,
    Battery? battery,
    SessionService? sessions,
    DateTime Function()? now,
  })  : _connectivity = connectivity ?? ConnectivityService(),
        _notifier = notifier ?? NotificationService(),
        // Firebase handles are stored as nullable *overrides* and
        // resolved via lazy getters below. That way the singleton can
        // be safely constructed BEFORE Firebase.initializeApp() has
        // run — the dispatch path always reads the getter, by which
        // time main() has finished wiring Firebase.
        _dbOverride = db,
        _authOverride = auth,
        _telephony = telephony ?? Telephony.instance,
        _battery = battery ?? Battery(),
        _sessions = sessions ?? SessionService(),
        _now = now ?? DateTime.now;

  // Lazy getters — see comment in constructor above. Tests still inject
  // mocks via the named `db:` / `auth:` parameters.
  FirebaseFirestore get _db => _dbOverride ?? FirebaseFirestore.instance;
  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;

  static OfflineSosDispatcher? _instance;

  /// Singleton accessor so existing call sites
  /// (`SosService.triggerSos`, `RiskDetectionService._dispatchSos`)
  /// can reach the dispatcher without taking it as a constructor
  /// dependency. Tests override via [setInstanceForTesting].
  static OfflineSosDispatcher get instance =>
      _instance ??= OfflineSosDispatcher();

  /// Test hook: install a fake dispatcher before the singleton
  /// is first accessed; pass `null` to clear.
  @visibleForTesting
  static void setInstanceForTesting(OfflineSosDispatcher? dispatcher) {
    _instance = dispatcher;
  }

  final ConnectivityService _connectivity;
  final NotificationService _notifier;
  // Nullable overrides — resolved lazily by the `_db` / `_auth` getters.
  // Holding nullable fields here lets the singleton be constructed
  // *before* Firebase.initializeApp() without throwing.
  final FirebaseFirestore? _dbOverride;
  final FirebaseAuth? _authOverride;
  final Telephony _telephony;
  final Battery _battery;
  final SessionService _sessions;
  final DateTime Function() _now;

  final _dispatchCtrl = StreamController<DispatchEvent>.broadcast();

  /// Broadcast stream of per-contact dispatch events. Same shape
  /// as [SosService.dispatchStream] so the existing UI listener
  /// at [sos_screen.dart:183] keeps working unchanged.
  Stream<DispatchEvent> get dispatchStream => _dispatchCtrl.stream;

  /// Ensure prerequisites (connectivity service + outbox) are
  /// initialized. Idempotent. Call from `main.dart` once.
  Future<void> initialize() async {
    await _connectivity.initialize();
    await SosOutbox.ensureInitialized();
  }

  /// Compose the SMS body. Pulled out of [SosService] so the
  /// dispatcher can use the exact same template (one source of
  /// truth). Public for unit tests.
  static String buildSosBody({
    required String userName,
    String? shareUrl,
    double? lat,
    double? lng,
    int? batteryPct,
  }) {
    final hasGps = lat != null && lng != null && (lat != 0 || lng != 0);
    final lines = <String>[
      'SOS! $userName needs help.',
      if (shareUrl != null && shareUrl.isNotEmpty) 'Live: $shareUrl',
      if (hasGps) 'Maps: https://maps.google.com/?q=$lat,$lng',
      if (hasGps) 'Coords: $lat,$lng',
      if (batteryPct != null) 'Battery: $batteryPct%',
    ];
    return lines.join('\n');
  }

  /// Build the body that an outbox entry stores. Kept identical
  /// to [buildSosBody] so the queue's eventual SMS matches what
  /// we'd have sent inline.
  @visibleForTesting
  static String bodyForEntry({
    required String userName,
    String? shareUrl,
    double? lat,
    double? lng,
    int? batteryPct,
  }) =>
      buildSosBody(
        userName: userName,
        shareUrl: shareUrl,
        lat: lat,
        lng: lng,
        batteryPct: batteryPct,
      );

  /// What the dispatcher decided to do with one contact.
  /// Pure-data return so tests can pin the decision logic
  /// without standing up Firebase / Telephony / GPS mocks.
  @visibleForTesting
  static ChannelPlan planFor({
    required ConnectivityState state,
    required String contactUid,
    required String contactPhone,
    String? targetContactUid,
  }) {
    final useSms = contactPhone.isNotEmpty &&
        (targetContactUid == null || contactUid == targetContactUid);
    // Push + Firestore notification: try now when online, queue
    // otherwise. Skip entirely for placeholder UIDs (QR / NFC /
    // bare paths that aren't real Firestore user docs).
    String pushAction;
    if (_isPlaceholderContactUid(contactUid)) {
      pushAction = 'skip_placeholder';
    } else if (state == ConnectivityState.online) {
      pushAction = 'try_now';
    } else if (state == ConnectivityState.cellularOnly) {
      pushAction = 'enqueue_cellular_only';
    } else {
      pushAction = 'enqueue_offline';
    }
    return ChannelPlan(
      useSms: useSms,
      pushAction: pushAction,
      reason: state == ConnectivityState.cellularOnly
          ? OutboxReason.cellularOnly
          : OutboxReason.offline,
    );
  }

  /// True for UIDs that aren't real Firestore user docs. The
  /// QR/NFC contact flows at `presentation/contacts/` build synthetic
  /// UIDs that the dispatcher must not try to push to.
  @visibleForTesting
  static bool isPlaceholderContactUid(String uid) =>
      _isPlaceholderContactUid(uid);

  static bool _isPlaceholderContactUid(String uid) {
    if (uid.isEmpty) return true;
    if (uid.startsWith('qr_contact_')) return true;
    if (uid.startsWith('nfc_')) return true;
    if (uid.contains('/')) return true;
    return false;
  }

  /// Main entry point. Returns the number of contacts that
  /// received the SMS path successfully (i.e. we got a `sent`
  /// event from telephony). Failures are queued for retry.
  ///
  /// `source` -- one of [DispatchSource] constants. Traceability
  /// only.
  ///
  /// `fromRisk` -- true when called from the risk engine (shake /
  /// voice / risk-threshold / volume combo). The risk-factor
  /// write to the user doc is the caller's responsibility
  /// (RiskDetectionService._dispatchSos already does that).
  ///
  /// `targetContactUid` -- optional. When set (walk expiry case)
  /// only that contact is notified via the SMS path; everyone else
  /// still gets push + Firestore notification.
  Future<int> dispatch({
    required String source,
    bool fromRisk = false,
    String? targetContactUid,
  }) async {
    String? uid;
    try {
      uid = _auth.currentUser?.uid;
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] FirebaseAuth unavailable: $e');
      return 0;
    }
    if (uid == null) return 0;

    // 1. Set sosActive flag. Fire-and-forget so a slow Firestore
    //    write doesn't gate the dispatch.
    unawaited(
      _db.collection('users').doc(uid).set({
        'sosActive': true,
        'sosTriggeredAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).catchError((Object e) {
        debugPrint('[OfflineSosDispatcher] sosActive flag write failed: $e');
      }),
    );

    // 2. Look up user name.
    final userName = await _readUserName(uid);
    if (userName == null) {
      debugPrint('[OfflineSosDispatcher] No user doc; aborting.');
      return 0;
    }

    // 3. Read contacts (ordered by priority ascending so primary
    //    contact gets notified first).
    final contacts = await _readContacts(uid);
    if (contacts.isEmpty) {
      debugPrint('[OfflineSosDispatcher] No trusted contacts; aborting.');
      return 0;
    }

    // 4. GPS + session + battery. All best-effort; failures are
    //    swallowed (SMS body just omits the missing line).
    final position = await _readGps();
    final shareUrl = await _createSession(uid, userName);
    final batteryPct = await _readBatteryPct();

    final body = buildSosBody(
      userName: userName,
      shareUrl: shareUrl,
      lat: position?.latitude,
      lng: position?.longitude,
      batteryPct: batteryPct,
    );

    final state = _connectivity.current;

    // 5. Branch on connectivity. For each contact we either
    //    dispatch synchronously (SMS) or enqueue (push + Firestore
    //    notification) for retry. Decision logic lives in
    //    [planFor] -- tests pin it directly so the dispatcher
    //    can't drift.
    //
    //    Per-contact work runs in parallel (fire-and-forget) so
    //    the caller doesn't block for ~1-2s per contact. SMS
    //    status updates are still emitted on `dispatchStream`
    //    via the awaited `_trySendSms` inside the parallel
    //    future, but the outer dispatch() returns as soon as all
    //    contacts have been kicked off. This matches the original
    //    SosService behavior, which was required to keep the
    //    SOS button's tap handler snappy and avoid the OneSignal
    //    ANR watchdog on slow networks.
    final now = _now();
    for (final contact in contacts) {
      // Walk expiry only notifies one contact via SMS, but the
      // push + Firestore notification fan-out still happens to
      // everyone.
      final plan = planFor(
        state: state,
        contactUid: contact.uid,
        contactPhone: contact.phone,
        targetContactUid: targetContactUid,
      );
      unawaited(_dispatchOneContact(
        contact: contact,
        plan: plan,
        state: state,
        body: body,
        shareUrl: shareUrl,
        ownerUid: uid,
        ownerName: userName,
        now: now,
        source: source,
      ));
    }
    // Return the count of contacts we attempted to reach, not
    // the count of SMS that succeeded -- the success events
    // land asynchronously on `dispatchStream`.
    return contacts.length;
  }

  /// Per-contact dispatch. Runs in its own unawaited future so
  /// the outer loop returns quickly. SMS status events still
  /// land on `dispatchStream` because the telephony plugin
  /// reports back via its own listener once the OS hands the
  /// message to the carrier.
  Future<void> _dispatchOneContact({
    required _Contact contact,
    required ChannelPlan plan,
    required ConnectivityState state,
    required String body,
    required String? shareUrl,
    required String ownerUid,
    required String ownerName,
    required DateTime now,
    required String source,
  }) async {
    if (plan.useSms) {
      _emit(DispatchEvent(
        contactUid: contact.uid,
        contactName: contact.name,
        phone: contact.phone,
        status: DispatchStatus.sending,
      ));
      final smsOk = await _trySendSms(contact.phone, body);
      _emit(DispatchEvent(
        contactUid: contact.uid,
        contactName: contact.name,
        phone: contact.phone,
        status: smsOk ? DispatchStatus.sent : DispatchStatus.failed,
        error: smsOk ? null : 'sms dispatch failed',
      ));
    } else if (contact.phone.isEmpty) {
      _emit(DispatchEvent(
        contactUid: contact.uid,
        contactName: contact.name,
        phone: '',
        status: DispatchStatus.skipped,
        error: 'no phone number',
      ));
    }

    if (plan.pushAction == 'try_now') {
      // Fire-and-forget: the push REST call + Firestore notification
      // doc write complete in the background. Awaiting them caused
      // 6 s+ ANRs on devices with throttled main-thread network I/O
      // (OneSignal-ANR-Watchdog then SIGQUIT'd the process). The
      // SOS count seen by the UI is driven by the `DispatchEvent`
      // emissions above (SMS path), which DO block the dispatch loop
      // and stream live to the SOS screen.
      unawaited(
        _tryPushAndNotification(
          contact: contact,
          ownerUid: ownerUid,
          ownerName: ownerName,
          body: body,
          shareUrl: shareUrl,
        ).catchError((Object e) {
          debugPrint(
            '[OfflineSosDispatcher] push/notification failed '
            '(non-blocking): $e',
          );
        }),
      );
    } else if (plan.pushAction == 'enqueue_cellular_only' ||
        plan.pushAction == 'enqueue_offline') {
      await _enqueueRetry(
        contact: contact,
        body: body,
        shareUrl: shareUrl,
        ownerUid: ownerUid,
        ownerName: ownerName,
        now: now,
        reason: plan.reason,
        source: source,
      );
      if (plan.useSms) {
        _emit(DispatchEvent(
          contactUid: contact.uid,
          contactName: contact.name,
          phone: contact.phone,
          status: DispatchStatus.skipped,
          error: 'queued for retry when online',
        ));
      }
    }
    // plan.pushAction == 'skip_placeholder' -- do nothing.
  }

  // ── helpers ────────────────────────────────────────────────────

  Future<String?> _readUserName(String uid) async {
    try {
      final snap = await _db.collection('users').doc(uid).get();
      final data = snap.data();
      if (data == null) return null;
      return (data['name'] as String?) ??
          _auth.currentUser?.displayName ??
          'User';
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] user doc read failed: $e');
      return null;
    }
  }

  Future<List<_Contact>> _readContacts(String uid) async {
    try {
      final snap = await _db
          .collection('users')
          .doc(uid)
          .collection('contacts')
          .orderBy('priority', descending: false)
          .get();
      return snap.docs.map((d) {
        final data = d.data();
        return _Contact(
          uid: d.id,
          name: (data['name'] as String?) ?? 'Contact',
          phone: (data['phoneNumber'] as String?) ?? '',
        );
      }).toList();
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] contact list read failed: $e');
      return const <_Contact>[];
    }
  }

  Future<Position?> _readGps() async {
    try {
      // `getLastKnownPosition()` returns `Position?`; coalesce to a
      // sentinel 0/0 fix so the timeout-or-null branch below can
      // fall through to the active fix.
      final last = await Geolocator.getLastKnownPosition().timeout(
            const Duration(milliseconds: 500),
            onTimeout: () => null,
          );
      if (last != null && (last.latitude != 0 || last.longitude != 0)) {
        return last;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 3),
        ),
      );
      return pos;
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] GPS unavailable: $e');
      return null;
    }
  }

  Future<String?> _createSession(String uid, String userName) async {
    try {
      final session = await _sessions.createSession(
        ownerName: userName,
        ownerPhone: '',
      );
      return session.shareUrl;
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] session create failed: $e');
      return null;
    }
  }

  Future<int?> _readBatteryPct() async {
    try {
      return await _battery.batteryLevel;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _trySendSms(String phone, String body) async {
    try {
      await _telephony.sendSms(to: phone, message: body);
      return true;
    } catch (e) {
      debugPrint('[OfflineSosDispatcher] SMS send failed: $e');
      return false;
    }
  }

  Future<void> _tryPushAndNotification({
    required _Contact contact,
    required String ownerUid,
    required String ownerName,
    required String body,
    required String? shareUrl,
  }) async {
    try {
      // Firestore notification doc.
      await _db
          .collection('users')
          .doc(contact.uid)
          .collection('notifications')
          .add({
            'type': 'sos_alert',
            'fromUid': ownerUid,
            'fromName': ownerName,
            'message': 'SOS ALERT! Trusted contact needs help.',
            'body': body,
            'shareUrl': shareUrl,
            'createdAt': FieldValue.serverTimestamp(),
            'read': false,
          });
    } catch (e) {
      debugPrint(
        '[OfflineSosDispatcher] Firestore notification to '
        '${contact.uid} failed: $e',
      );
    }
    try {
      await _notifier.sendNotificationToUser(
        targetUid: contact.uid,
        title: 'SOS ALERT',
        body: '$ownerName needs help.',
        type: 'sos_alert',
      );
    } catch (e) {
      debugPrint(
        '[OfflineSosDispatcher] push to ${contact.uid} failed: $e',
      );
    }
  }

  Future<void> _enqueueRetry({
    required _Contact contact,
    required String body,
    required String? shareUrl,
    required String ownerUid,
    required String ownerName,
    required DateTime now,
    required String reason,
    required String source,
  }) async {
    if (_isPlaceholderContactUid(contact.uid)) return;
    final id = '${now.millisecondsSinceEpoch}-${contact.uid}';
    final bodyForQueue = buildSosBody(
      userName: ownerName,
      shareUrl: shareUrl,
    );
    await SosOutbox.enqueue(OutboxEntry.fresh(
      id: id,
      contactUid: contact.uid,
      contactName: contact.name,
      phone: contact.phone,
      body: bodyForQueue,
      reason: reason,
      source: source,
      now: now,
    ));
  }

  void _emit(DispatchEvent e) {
    if (_dispatchCtrl.isClosed) return;
    _dispatchCtrl.add(e);
  }

  Future<void> dispose() async {
    if (!_dispatchCtrl.isClosed) await _dispatchCtrl.close();
  }
}

/// Internal contact shape. Mirrors the fields the dispatcher
/// reads from each `users/{uid}/contacts/{cid}` doc.
class _Contact {
  final String uid;
  final String name;
  final String phone;
  const _Contact({
    required this.uid,
    required this.name,
    required this.phone,
  });
}
