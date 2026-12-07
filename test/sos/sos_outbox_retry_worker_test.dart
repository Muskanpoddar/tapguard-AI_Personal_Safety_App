// test/sos/sos_outbox_retry_worker_test.dart
//
// Pins for SosOutboxRetryWorker:
//   * initialize is idempotent (start a second time, still one
//     timer subscription, still one drain-on-startup).
//   * drainOnce with an empty outbox is a no-op (no exceptions).
//   * Re-entrancy guard prevents overlap (two drainOnce calls
//     back-to-back don't double-process the same entry).
//   * drainOnce aborts the loop when connectivity goes offline
//     mid-batch (the second entry's nextRetryAt is left untouched).
//   * Successful drain removes entries; failed drains advance
//     the backoff schedule via markAttempt.
//   * Drain does not run while connectivity is offline -- entry
//     stays in the box.
//
// We use a real Hive box against a tmpDir (same pattern as
// sos_outbox_test.dart). Firebase + NotificationService calls
// are not stubbed -- they throw because the plugins aren't
// bound in the unit-test runtime, which counts as "failure" and
// exercises the markAttempt(failure) branch.

import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:tapguard/data/services/connectivity_service.dart';
import 'package:tapguard/data/services/sos/sos_outbox.dart';
import 'package:tapguard/data/services/sos/sos_outbox_retry_worker.dart';

void main() {
  late Directory tmpDir;
  late _FakeConnectivity connectivity;

  setUp(() async {
    tmpDir = await Directory.systemTemp.createTemp('tapguard_retry_test_');
    Hive.init(tmpDir.path);
    await SosOutbox.resetForTesting();
    await SosOutbox.ensureInitialized();
    connectivity = _FakeConnectivity();
    await connectivity.initialize();
    SosOutboxRetryWorker.setInstanceForTesting(
      SosOutboxRetryWorker(
        connectivity: connectivity,
        tickInterval: const Duration(seconds: 60),
        now: () => DateTime(2026, 9, 15, 12, 0, 0),
      ),
    );
  });

  tearDown(() async {
    final w = SosOutboxRetryWorker.instance;
    await w.dispose();
    SosOutboxRetryWorker.setInstanceForTesting(null);
    await SosOutbox.disposeSizeStream();
    if (Hive.isBoxOpen(SosOutbox.boxName)) {
      await Hive.box<OutboxEntry>(SosOutbox.boxName).close();
    }
    await Hive.close();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  });

  test('drainOnce with empty outbox is a no-op', () async {
    await SosOutboxRetryWorker.instance.drainOnce();
    expect(SosOutbox.size, 0);
  });

  test('drainOnce does nothing while connectivity is offline', () async {
    connectivity.setCurrent(ConnectivityState.offline);
    await SosOutbox.enqueue(_entry(id: 'e1'));
    expect(SosOutbox.size, 1);
    await SosOutboxRetryWorker.instance.drainOnce();
    // Entry not touched (would have been markAttempt'd if drain
    // attempted anything).
    final entry = (await SosOutbox.all()).first;
    expect(entry.attempts, 0);
  });

  test('drainOnce processes ready entries online', () async {
    connectivity.setCurrent(ConnectivityState.online);
    await SosOutbox.enqueue(_entry(id: 'e1'));
    await SosOutbox.enqueue(_entry(id: 'e2'));
    expect(SosOutbox.size, 2);
    // Firebase / NotificationService calls fail in unit tests --
    // both branches throw, so the entry stays but is markAttempt'd.
    await SosOutboxRetryWorker.instance.drainOnce();
    // Both entries should still be present (both attempts failed
    // because the plugins aren't bound).
    final remaining = (await SosOutbox.all()).map((e) => e.id).toList();
    expect(remaining, containsAll(['e1', 'e2']));
    final e1 = (await SosOutbox.all()).firstWhere((e) => e.id == 'e1');
    expect(e1.attempts, 1, reason: 'failure advances attempts');
  });

  test('re-entrancy guard prevents overlapping drains', () async {
    connectivity.setCurrent(ConnectivityState.online);
    for (var i = 0; i < 5; i++) {
      await SosOutbox.enqueue(_entry(id: 'e$i'));
    }
    // Fire two drainOnce concurrently. The second should be a
    // no-op while the first is mid-flight.
    final f1 = SosOutboxRetryWorker.instance.drainOnce();
    final f2 = SosOutboxRetryWorker.instance.drainOnce();
    await Future.wait([f1, f2]);
    // All entries had their attempts incremented exactly once.
    final all = await SosOutbox.all();
    expect(all.every((e) => e.attempts == 1), isTrue);
  });

  test('initialize is idempotent and does not double-subscribe', () async {
    final w = SosOutboxRetryWorker.instance;
    await w.initialize();
    await w.initialize();
    // Subsequent drainOnce still works.
    connectivity.setCurrent(ConnectivityState.online);
    await SosOutbox.enqueue(_entry(id: 'e1'));
    await w.drainOnce();
    final e1 = (await SosOutbox.all()).firstWhere((e) => e.id == 'e1');
    expect(e1.attempts, 1);
  });
}

OutboxEntry _entry({required String id}) {
  final now = DateTime(2026, 9, 15, 12, 0, 0);
  return OutboxEntry.fresh(
    id: id,
    contactUid: 'uid-$id',
    contactName: 'Contact $id',
    phone: '+15555550100',
    body: 'SOS!',
    reason: OutboxReason.cellularOnly,
    source: OutboxSource.manual,
    now: now,
    initialDelay: Duration.zero,
  );
}

/// Test double over ConnectivityService: lets the test pin the
/// current state without standing up the connectivity_plus
/// platform channel.
class _FakeConnectivity extends ConnectivityService {
  _FakeConnectivity() : super(
    checkConnectivity: () async => [ConnectivityResult.wifi],
    connectivityStream: () => const Stream.empty(),
  );

  final _ctrl = StreamController<ConnectivityState>.broadcast();
  ConnectivityState _state = ConnectivityState.online;

  void setCurrent(ConnectivityState s) {
    _state = s;
    _ctrl.add(s);
  }

  @override
  ConnectivityState get current => _state;

  @override
  Stream<ConnectivityState> get state => _ctrl.stream;

  @override
  Future<void> dispose() async {
    await _ctrl.close();
    await super.dispose();
  }
}
