// lib/data/services/sos_service.dart
//
// Thin façade over [OfflineSosDispatcher] for backward compatibility.
//
// All call sites that existed before the offline-SOS feature
// (the big red button on the SOS screen, walk-with-me expiry,
// fall-mode expiry, the historical live-session screen) still
// call `SosService().triggerSos()` and listen on
// `SosService.dispatchStream`. This file preserves that surface
// and delegates the actual work to the dispatcher so the offline
// fallback (queue + retry on reconnect) applies uniformly.
//
// What stayed here:
//   * `DispatchStatus` enum + `DispatchEvent` class -- imported by
//     the SOS screen's live log widget, can't move without a
//     import refactor across `presentation/`.
//   * `requestSmsPermission()` -- still uses the telephony plugin
//     directly (the dispatcher doesn't gate on permission).
//   * `cancelSos()` -- toggles the user-doc flag + ends the
//     SessionService session (best-effort; idempotent).
//
// What moved to OfflineSosDispatcher:
//   * `_dispatchToContacts`, `_sendSms`, `_writeNotification`,
//     `_isPlaceholderUid`, the inline GPS / battery reads, and
//     the SMS body builder. The dispatcher has the same shape
//     plus the offline branching + outbox enqueue.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:telephony/telephony.dart';

import 'session_service.dart';
import 'sos/offline_sos_dispatcher.dart';

export 'sos/offline_sos_dispatcher.dart' show DispatchSource;

/// Status of a single contact's SOS dispatch, emitted on the broadcast
/// stream as each contact is processed.
enum DispatchStatus { sending, sent, failed, skipped }

/// One event per contact per attempt. Emitted in real time from
/// [SosService.dispatchStream] so the UI can render a live log.
class DispatchEvent {
  const DispatchEvent({
    required this.contactUid,
    required this.contactName,
    required this.phone,
    required this.status,
    this.error,
  });

  final String contactUid;
  final String contactName;
  final String phone;
  final DispatchStatus status;
  final String? error;

  @override
  String toString() =>
      'DispatchEvent($contactName, $phone, $status${error != null ? ', err=$error' : ''})';
}

class SosService {
  SosService({
    FirebaseFirestore? db,
    FirebaseAuth? auth,
    Telephony? telephony,
    SessionService? sessions,
  })  : _db = db ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance,
        _telephony = telephony ?? Telephony.instance,
        _sessions = sessions ?? SessionService();

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  final Telephony _telephony;
  final SessionService _sessions;

  /// Broadcast stream of per-contact dispatch events. Proxies the
  /// dispatcher's stream so the existing SOS screen listener at
  /// `sos_screen.dart:183` keeps working without an import swap.
  Stream<DispatchEvent> get dispatchStream =>
      OfflineSosDispatcher.instance.dispatchStream;

  /// Permission gate. The dispatcher itself doesn't gate on this --
  /// if SMS permission was denied, the dispatcher's telephony call
  /// throws and the contact surfaces as `DispatchStatus.failed`.
  /// This method exists so the SOS screen's "tap → ask → send"
  /// flow still has a place to request before the first dispatch.
  Future<bool> requestSmsPermission() async {
    try {
      final granted = await _telephony.requestSmsPermissions ?? false;
      debugPrint('[SosService] SMS permission granted=$granted');
      return granted;
    } catch (e) {
      debugPrint('[SosService] requestSmsPermission error: $e');
      return false;
    }
  }

  /// Fire SOS. Delegates to [OfflineSosDispatcher] which branches on
  /// connectivity: online → SMS + push + Firestore notification,
  /// cellularOnly / offline → force SMS + enqueue push + session
  /// for retry. Returns the number of contacts we attempted to reach;
  /// per-contact terminal status (sent / failed / queued) lands
  /// asynchronously on `dispatchStream`.
  Future<int> triggerSos({bool fromRisk = false}) {
    return OfflineSosDispatcher.instance.dispatch(
      source: DispatchSource.manual,
      fromRisk: fromRisk,
    );
  }

  /// Cancel SOS. Flips the user-doc flag off and ends whatever
  /// live session the dispatcher created for the SOS broadcast
  /// (best-effort -- if no session was active, `endSession()` is a
  /// no-op on the SessionService side).
  Future<void> cancelSos() async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;
    try {
      await _db.collection('users').doc(uid).set({
        'sosActive': false,
        'sosTriggeredAt': null,
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[SosService] Failed to clear SOS flag: $e');
    }
    try {
      await _sessions.endSession();
    } catch (e) {
      debugPrint('[SosService] Failed to end SOS session: $e');
    }
  }

  /// No-op retained for callers that previously called `dispose()`
  /// to close the local dispatch controller. The dispatch
  /// controller now lives on the dispatcher singleton, which
  /// lives for the process lifetime.
  void dispose() {}
}
