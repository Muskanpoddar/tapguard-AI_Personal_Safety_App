// test/sos/sos_outbox_test.dart
//
// Pins for the SOS outbox:
//   - enqueue persists + fires size stream.
//   - pendingReady returns only entries past nextRetryAt, in FIFO order.
//   - markAttempt with success deletes the entry.
//   - markAttempt with failure advances the backoff schedule and
//     removes the entry after 5 attempts.
//   - remove + clear work.
//   - backoff schedule accessor matches the documented table.
//
// All tests use a temp directory for Hive (path_provider isn't
// available in unit tests, so we initialize Hive manually via
// `Hive.init`). The box name matches the production constant so
// the adapter registration path is exercised.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:tapguard/data/services/sos/sos_outbox.dart';

void main() {
  late Directory tmpDir;
  late List<int> sizeObserved;

  setUp(() async {
    tmpDir = await Directory.systemTemp.createTemp('tapguard_outbox_test_');
    Hive.init(tmpDir.path);
    // Reset the outbox's internal init gate so `ensureInitialized`
    // reopens a fresh box against this test's tmpDir. Without
    // this, test #2 onwards short-circuits on the stale flag and
    // reads from a box that's no longer on disk.
    await SosOutbox.resetForTesting();
    await SosOutbox.ensureInitialized();
    sizeObserved = [];
    SosOutbox.sizeStream.listen(sizeObserved.add);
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
  });

  OutboxEntry entry({
    String id = 'e1',
    String? nextDelaySeconds,
    int attempts = 0,
    DateTime? createdAt,
  }) {
    final now = DateTime(2026, 9, 15, 12, 0, 0);
    return OutboxEntry.fresh(
      id: id,
      contactUid: 'uid-1',
      contactName: 'Alice',
      phone: '+15555550100',
      body: 'SOS! Alice needs help.',
      reason: OutboxReason.cellularOnly,
      source: OutboxSource.manual,
      now: createdAt ?? now,
      initialDelay: nextDelaySeconds == null
          ? const Duration(seconds: 15)
          : Duration(seconds: int.parse(nextDelaySeconds)),
    ).copyWith(attempts: attempts);
  }

  test('enqueue persists entry and fires size stream', () async {
    await SosOutbox.enqueue(entry());
    expect(SosOutbox.size, 1);
    // Broadcast-stream delivery is timer-based; let the queued
    // size event settle before checking the listener.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sizeObserved, contains(1));
    expect(sizeObserved.last, 1);
  });

  test('pendingReady returns only entries past nextRetryAt, in FIFO order',
      () async {
    final base = DateTime(2026, 9, 15, 12, 0, 0);
    // Entry 1 -- ready (nextRetryAt = now)
    await SosOutbox.enqueue(entry(id: 'e1', createdAt: base));
    // Entry 2 -- future (nextRetryAt = now + 60s)
    await SosOutbox.enqueue(OutboxEntry.fresh(
      id: 'e2',
      contactUid: 'uid-2',
      contactName: 'Bob',
      phone: '+15555550101',
      body: 'SOS! Bob needs help.',
      reason: OutboxReason.cellularOnly,
      source: OutboxSource.manual,
      now: base,
      initialDelay: const Duration(seconds: 60),
    ));
    // Entry 3 -- also ready but created later
    await SosOutbox.enqueue(entry(id: 'e3', createdAt: base.add(const Duration(seconds: 1))));

    // Query at `base + 30s`: only e1 and e3 are ready; returned
    // in createdAt-ascending order so e1 precedes e3.
    final ready = await SosOutbox.pendingReady(now: base.add(const Duration(seconds: 30)));
    expect(ready.map((e) => e.id).toList(), ['e1', 'e3']);
  });

  test('markAttempt with success deletes entry', () async {
    await SosOutbox.enqueue(entry());
    expect(SosOutbox.size, 1);
    final ok = await SosOutbox.markAttempt('e1', true);
    expect(ok, isTrue);
    expect(SosOutbox.size, 0);
  });

  test('markAttempt with failure advances the backoff schedule', () async {
    final base = DateTime(2026, 9, 15, 12, 0, 0);
    await SosOutbox.enqueue(entry(createdAt: base));

    // First failure -> attempt 1, nextRetryAt = now + 15s.
    final ok1 = await SosOutbox.markAttempt('e1', false, now: base);
    expect(ok1, isTrue);
    var first = (await SosOutbox.all()).first;
    expect(first.attempts, 1);
    expect(first.nextRetryAt, base.add(const Duration(seconds: 15)));

    // Second failure -> attempt 2, +60s.
    final now2 = base.add(const Duration(seconds: 30));
    final ok2 = await SosOutbox.markAttempt('e1', false, now: now2);
    expect(ok2, isTrue);
    first = (await SosOutbox.all()).first;
    expect(first.attempts, 2);
    expect(first.nextRetryAt, now2.add(const Duration(seconds: 60)));

    // Third failure -> +300s.
    final now3 = now2.add(const Duration(seconds: 70));
    await SosOutbox.markAttempt('e1', false, now: now3);
    first = (await SosOutbox.all()).first;
    expect(first.attempts, 3);
    expect(first.nextRetryAt, now3.add(const Duration(seconds: 300)));

    // Fourth failure -> +900s.
    final now4 = now3.add(const Duration(minutes: 6));
    await SosOutbox.markAttempt('e1', false, now: now4);
    first = (await SosOutbox.all()).first;
    expect(first.attempts, 4);
    expect(first.nextRetryAt, now4.add(const Duration(seconds: 900)));

    // Fifth failure -> +3600s but also REMOVES the entry.
    final now5 = now4.add(const Duration(minutes: 20));
    final ok5 = await SosOutbox.markAttempt('e1', false, now: now5);
    expect(ok5, isFalse, reason: 'max attempts reached -> permanent failure');
    expect(SosOutbox.size, 0);
  });

  test('remove deletes a single entry', () async {
    await SosOutbox.enqueue(entry(id: 'e1'));
    await SosOutbox.enqueue(entry(id: 'e2'));
    expect(SosOutbox.size, 2);
    await SosOutbox.remove('e1');
    expect(SosOutbox.size, 1);
    final remaining = (await SosOutbox.all()).map((e) => e.id).toList();
    expect(remaining, ['e2']);
  });

  test('clear wipes the entire outbox', () async {
    await SosOutbox.enqueue(entry(id: 'e1'));
    await SosOutbox.enqueue(entry(id: 'e2'));
    await SosOutbox.enqueue(entry(id: 'e3'));
    expect(SosOutbox.size, 3);
    await SosOutbox.clear();
    expect(SosOutbox.size, 0);
  });

  test('backoffFor schedule matches the documented table', () {
    expect(SosOutbox.backoffFor(1), const Duration(seconds: 15));
    expect(SosOutbox.backoffFor(2), const Duration(seconds: 60));
    expect(SosOutbox.backoffFor(3), const Duration(seconds: 300));
    expect(SosOutbox.backoffFor(4), const Duration(seconds: 900));
    expect(SosOutbox.backoffFor(5), const Duration(seconds: 3600));
  });

  test('markAttempt on a missing id is a no-op success', () async {
    // No enqueue.
    final ok = await SosOutbox.markAttempt('does-not-exist', true);
    expect(ok, isTrue);
    expect(SosOutbox.size, 0);
  });

  test('sizeStream fires on enqueue + remove + clear', () async {
    await SosOutbox.enqueue(entry(id: 'e1'));
    await SosOutbox.enqueue(entry(id: 'e2'));
    await SosOutbox.remove('e1');
    await SosOutbox.clear();
    // Broadcast-stream delivery is timer-based; let queued events settle.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    // Expect at least: 1, 2, 1, 0 in that order (allow intermediate events).
    expect(sizeObserved, contains(0));
    expect(sizeObserved.last, 0);
    expect(sizeObserved.where((n) => n == 2), hasLength(1));
  });

  test('ensureInitialized is idempotent', () async {
    await SosOutbox.ensureInitialized();
    await SosOutbox.ensureInitialized();
    // Should still be usable.
    await SosOutbox.enqueue(entry());
    expect(SosOutbox.size, 1);
  });
}
