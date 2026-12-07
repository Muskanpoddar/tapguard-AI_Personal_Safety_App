// lib/data/services/sos/sos_outbox_retry_worker.dart
//
// Drains [SosOutbox] when connectivity is online.
//
// Two trigger sources feed into `drainOnce`:
//
//   1. A 30-second in-process periodic Timer — covers the
//      "app is open, app fired SOS while offline, OS is slow
//      to deliver the connectivity-change event" case.
//   2. A subscription on [ConnectivityService.state] that fires
//      the moment the state transitions to `online` — covers the
//      "app is open, user just toggled airplane mode off" case
//      without a 30 s wait.
//
// On Android, the [ConnectivityChangeReceiver] broadcasts
// `drain_outbox` over the [MethodChannel] when the OS reports a
// connectivity change while our app is in the background. That
// wakes Flutter and the worker drains inline.
//
// Re-entrancy: a `_draining` boolean short-circuits overlapping
// calls so a connectivity transition that lands mid-drain (or
// a flood of back-to-back transitions) can't stack two drains
// on top of each other. Mirrors `_evaluating` at
// [RiskDetectionService].

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../connectivity_service.dart';
import '../notification_service.dart';
import 'sos_outbox.dart';

class SosOutboxRetryWorker {
  SosOutboxRetryWorker({
    ConnectivityService? connectivity,
    NotificationService? notifier,
    FirebaseFirestore? db,
    Duration tickInterval = const Duration(seconds: 30),
    DateTime Function()? now,
  })  : _connectivity = connectivity ?? ConnectivityService(),
        _notifier = notifier ?? NotificationService(),
        _dbOverride = db,
        _tickInterval = tickInterval,
        _now = now ?? DateTime.now;

  static SosOutboxRetryWorker? _instance;
  static SosOutboxRetryWorker get instance =>
      _instance ??= SosOutboxRetryWorker();

  @visibleForTesting
  static void setInstanceForTesting(SosOutboxRetryWorker? worker) {
    _instance = worker;
  }

  final ConnectivityService _connectivity;
  final NotificationService _notifier;
  final FirebaseFirestore? _dbOverride;

  /// Lazy Firebase accessor: avoids forcing `FirebaseFirestore.instance`
  /// in unit tests where `Firebase.initializeApp` hasn't been called.
  /// In production `_dbOverride` is null, so this resolves to the
  /// real instance on first use inside `_processEntry`.
  FirebaseFirestore get _db => _dbOverride ?? FirebaseFirestore.instance;

  final Duration _tickInterval;
  final DateTime Function() _now;

  Timer? _tick;
  StreamSubscription<ConnectivityState>? _sub;
  bool _started = false;
  bool _draining = false;

  /// Start the periodic timer + connectivity-transition
  /// subscription. Idempotent.
  Future<void> initialize() async {
    if (_started) return;
    _started = true;
    await SosOutbox.ensureInitialized();
    await _connectivity.initialize();

    _tick = Timer.periodic(_tickInterval, (_) {
      unawaited(drainOnce());
    });
    _sub = _connectivity.state.listen((s) {
      if (s == ConnectivityState.online) {
        unawaited(drainOnce());
      }
    });
    // Drain once on startup too — covers process-death recovery
    // (the OS killed our app, the user relaunched, the outbox
    // has a backlog).
    unawaited(drainOnce());
  }

  /// Drain every ready entry. Re-entrancy guarded — overlapping
  /// calls (e.g. timer fires while a connectivity-transition
  /// drain is mid-flight) are no-ops.
  Future<void> drainOnce() async {
    if (_draining) return;
    _draining = true;
    try {
      // Pull a snapshot of ready entries. pendingReady() returns
      // a copy of the underlying list, so it's safe to mutate
      // the box (markAttempt / remove) while we iterate.
      final ready = await SosOutbox.pendingReady(limit: 50, now: _now());
      if (ready.isEmpty) return;

      for (final entry in ready) {
        // Re-check connectivity inside the drain so a transition
        // to offline mid-batch aborts the rest. (Doesn't undo
        // already-attempted entries — markAttempt's success/fail
        // bookkeeping covers that.)
        if (_connectivity.current != ConnectivityState.online) break;
        await _processEntry(entry);
      }
    } catch (e) {
      debugPrint('[SosOutboxRetryWorker] drainOnce failed: $e');
    } finally {
      _draining = false;
    }
  }

  /// Attempt Firestore notification + push for one entry. On
  /// success the entry is removed from the outbox; on failure
  /// the attempt counter + nextRetryAt are advanced (or the
  /// entry is dropped after 5 attempts).
  ///
  /// The outbox entry's `contactUid` is the recipient (the
  /// trusted contact). The session/owner metadata we need for
  /// the push message isn't stored in the entry today — we
  /// pass through the cached body. If the body is missing or
  /// stale the recipient will still get a "SOS" alert with the
  /// contact name, which is the minimum useful payload.
  Future<void> _processEntry(OutboxEntry entry) async {
    var pushOk = false;
    var firestoreOk = false;

    try {
      await _db
          .collection('users')
          .doc(entry.contactUid)
          .collection('notifications')
          .add({
            'type': 'sos_alert',
            'message': 'SOS ALERT! Trusted contact needs help.',
            'body': entry.body,
            'queuedReason': entry.reason,
            'queuedAt': entry.createdAt,
            'retriedAt': FieldValue.serverTimestamp(),
            'read': false,
          });
      firestoreOk = true;
    } catch (e) {
      debugPrint(
        '[SosOutboxRetryWorker] firestore notification to '
        '${entry.contactUid} failed: $e',
      );
    }

    try {
      await _notifier.sendNotificationToUser(
        targetUid: entry.contactUid,
        title: 'SOS ALERT',
        body: '${entry.contactName} needs help.',
        type: 'sos_alert',
      );
      pushOk = true;
    } catch (e) {
      debugPrint(
        '[SosOutboxRetryWorker] push to ${entry.contactUid} failed: $e',
      );
    }

    final success = firestoreOk && pushOk;
    final keepGoing = await SosOutbox.markAttempt(entry.id, success);
    if (!keepGoing) {
      debugPrint(
        '[SosOutboxRetryWorker] entry ${entry.id} exhausted retries '
        'for ${entry.contactName}',
      );
    }
  }

  Future<void> dispose() async {
    _tick?.cancel();
    _tick = null;
    await _sub?.cancel();
    _sub = null;
    _started = false;
    _draining = false;
  }
}
