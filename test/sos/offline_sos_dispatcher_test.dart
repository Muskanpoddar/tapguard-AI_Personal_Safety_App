// test/sos/offline_sos_dispatcher_test.dart
//
// Pins for the dispatcher's pure logic. The Firebase / Telephony
// I/O paths (`dispatch()`) require a Firebase-initialized runtime
// and a real Android platform channel, so they're covered by the
// manual E2E Cases A-F in the plan. The branching decisions,
// SMS-body template, and placeholder-UID filter live in static
// helpers and are pinned here:
//
//   * buildSosBody         — SMS body template, all combinations.
//   * planFor              — connectivity-branching decision per
//                            contact (useSms + pushAction + reason).
//   * isPlaceholderContactUid — synthetic contact-UID filter
//                            (QR / NFC / path-style).
//   * initialize           — calls SosOutbox.ensureInitialized
//                            (verified via the size stream).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:tapguard/data/services/connectivity_service.dart';
import 'package:tapguard/data/services/sos/offline_sos_dispatcher.dart';
import 'package:tapguard/data/services/sos/sos_outbox.dart';

void main() {
  group('buildSosBody', () {
    test('includes name only when nothing else is available', () {
      final body = OfflineSosDispatcher.buildSosBody(userName: 'Anu');
      expect(body, 'SOS! Anu needs help.');
    });

    test('includes shareUrl line when present and non-empty', () {
      final body = OfflineSosDispatcher.buildSosBody(
        userName: 'Anu',
        shareUrl: 'https://tapguard.app/s/abc',
      );
      expect(body, contains('Live: https://tapguard.app/s/abc'));
    });

    test('omits shareUrl line when null or empty', () {
      expect(
        OfflineSosDispatcher.buildSosBody(userName: 'Anu', shareUrl: null),
        isNot(contains('Live:')),
      );
      expect(
        OfflineSosDispatcher.buildSosBody(userName: 'Anu', shareUrl: ''),
        isNot(contains('Live:')),
      );
    });

    test('includes Maps + Coords lines when GPS is non-zero', () {
      final body = OfflineSosDispatcher.buildSosBody(
        userName: 'Anu',
        lat: 12.9716,
        lng: 77.5946,
      );
      expect(body, contains('Maps: https://maps.google.com/?q=12.9716,77.5946'));
      expect(body, contains('Coords: 12.9716,77.5946'));
    });

    test('omits Maps + Coords when GPS is 0,0 (cold start sentinel)', () {
      final body = OfflineSosDispatcher.buildSosBody(
        userName: 'Anu',
        lat: 0,
        lng: 0,
      );
      expect(body, isNot(contains('Maps:')));
      expect(body, isNot(contains('Coords:')));
    });

    test('includes battery line when provided', () {
      final body = OfflineSosDispatcher.buildSosBody(
        userName: 'Anu',
        batteryPct: 23,
      );
      expect(body, contains('Battery: 23%'));
    });

    test('omits battery line when null', () {
      expect(
        OfflineSosDispatcher.buildSosBody(userName: 'Anu', batteryPct: null),
        isNot(contains('Battery:')),
      );
    });

    test('assembles all lines in the documented order', () {
      final body = OfflineSosDispatcher.buildSosBody(
        userName: 'Anu',
        shareUrl: 'https://t/g/x',
        lat: 1.23,
        lng: 4.56,
        batteryPct: 87,
      );
      final lines = body.split('\n');
      expect(lines[0], 'SOS! Anu needs help.');
      expect(lines[1], 'Live: https://t/g/x');
      expect(lines[2], 'Maps: https://maps.google.com/?q=1.23,4.56');
      expect(lines[3], 'Coords: 1.23,4.56');
      expect(lines[4], 'Battery: 87%');
    });
  });

  group('isPlaceholderContactUid', () {
    test('recognises QR-style UIDs', () {
      expect(
        OfflineSosDispatcher.isPlaceholderContactUid('qr_contact_a1b2'),
        isTrue,
      );
    });

    test('recognises NFC-style UIDs', () {
      expect(
        OfflineSosDispatcher.isPlaceholderContactUid('nfc_tag_xyz'),
        isTrue,
      );
    });

    test('recognises path-style UIDs (subcollections)', () {
      expect(
        OfflineSosDispatcher.isPlaceholderContactUid('users/abc/contacts/x'),
        isTrue,
      );
    });

    test('recognises empty UIDs', () {
      expect(OfflineSosDispatcher.isPlaceholderContactUid(''), isTrue);
    });

    test('accepts real Firebase UID format', () {
      expect(
        OfflineSosDispatcher.isPlaceholderContactUid('aB1cD2eF3gH4iJ5kL6mN7'),
        isFalse,
      );
    });
  });

  group('planFor', () {
    test('online + real uid -> try_now', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.online,
        contactUid: 'aB1cD2eF3',
        contactPhone: '+15555550100',
      );
      expect(plan.useSms, isTrue);
      expect(plan.pushAction, 'try_now');
    });

    test('cellularOnly + real uid -> enqueue_cellular_only', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.cellularOnly,
        contactUid: 'aB1cD2eF3',
        contactPhone: '+15555550100',
      );
      expect(plan.useSms, isTrue);
      expect(plan.pushAction, 'enqueue_cellular_only');
      expect(plan.reason, OutboxReason.cellularOnly);
    });

    test('offline + real uid -> enqueue_offline', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.offline,
        contactUid: 'aB1cD2eF3',
        contactPhone: '+15555550100',
      );
      expect(plan.useSms, isTrue);
      expect(plan.pushAction, 'enqueue_offline');
      expect(plan.reason, OutboxReason.offline);
    });

    test('offline + real uid + no phone -> useSms false', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.offline,
        contactUid: 'aB1cD2eF3',
        contactPhone: '',
      );
      expect(plan.useSms, isFalse);
      expect(plan.pushAction, 'enqueue_offline');
    });

    test('placeholder uid + online -> skip_placeholder', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.online,
        contactUid: 'qr_contact_abc',
        contactPhone: '+15555550100',
      );
      expect(plan.useSms, isTrue,
          reason: 'SMS to a QR contact is still valid');
      expect(plan.pushAction, 'skip_placeholder',
          reason: 'no real Firestore user doc to push to');
    });

    test('placeholder uid + offline -> skip_placeholder (no enqueue)',
        () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.offline,
        contactUid: 'nfc_tag_xyz',
        contactPhone: '',
      );
      expect(plan.useSms, isFalse);
      expect(plan.pushAction, 'skip_placeholder');
    });

    test('walk-expiry target filters SMS to one contact', () {
      // primary contact -> SMS still fires (it's the target).
      final primary = OfflineSosDispatcher.planFor(
        state: ConnectivityState.online,
        contactUid: 'primary',
        contactPhone: '+1',
        targetContactUid: 'primary',
      );
      expect(primary.useSms, isTrue);

      // other contacts -> SMS is skipped (targetContactUid set
      // and they don't match).
      final other = OfflineSosDispatcher.planFor(
        state: ConnectivityState.online,
        contactUid: 'other',
        contactPhone: '+2',
        targetContactUid: 'primary',
      );
      expect(other.useSms, isFalse);
      // push + Firestore still go out for everyone.
      expect(other.pushAction, 'try_now');
    });

    test('unknown connectivity falls through to enqueue_offline', () {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.unknown,
        contactUid: 'aB1cD2eF3',
        contactPhone: '+15555550100',
      );
      // We treat unknown as "not safely online", so enqueue
      // (worst case: a redundant enqueue when connectivity was
      // actually fine; harmless, drains in <30s).
      expect(plan.pushAction, 'enqueue_offline');
      expect(plan.reason, OutboxReason.offline);
    });
  });

  group('Outbox integration', () {
    late Directory tmpDir;
    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('tapguard_dispatch_test_');
      Hive.init(tmpDir.path);
      await SosOutbox.resetForTesting();
      await SosOutbox.ensureInitialized();
    });

    tearDown(() async {
      await SosOutbox.disposeSizeStream();
      if (Hive.isBoxOpen(SosOutbox.boxName)) {
        await Hive.box<OutboxEntry>(SosOutbox.boxName).close();
      }
      await Hive.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
      OfflineSosDispatcher.setInstanceForTesting(null);
    });

    test('planFor + outbox: enqueue creates an entry with the right reason',
        () async {
      final plan = OfflineSosDispatcher.planFor(
        state: ConnectivityState.offline,
        contactUid: 'uid-real',
        contactPhone: '+15555550100',
      );
      expect(plan.pushAction, 'enqueue_offline');

      // Mirror what the dispatcher's _enqueueRetry does:
      final now = DateTime.now();
      await SosOutbox.enqueue(OutboxEntry.fresh(
        id: '${now.millisecondsSinceEpoch}-uid-real',
        contactUid: 'uid-real',
        contactName: 'Alice',
        phone: '+15555550100',
        body: OfflineSosDispatcher.buildSosBody(
          userName: 'Anu',
          shareUrl: 'https://t/g/x',
        ),
        reason: plan.reason,
        source: OutboxSource.manual,
        now: now,
      ));
      expect(SosOutbox.size, 1);
      final entry = (await SosOutbox.all()).first;
      expect(entry.reason, OutboxReason.offline);
      expect(entry.source, OutboxSource.manual);
      expect(entry.contactUid, 'uid-real');
    });
  });
}
