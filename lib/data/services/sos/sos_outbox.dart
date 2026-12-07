// lib/data/services/sos/sos_outbox.dart
//
// Persistent queue of SOS dispatch attempts that couldn't reach the
// network on the first try. When the SOS dispatcher fires and the
// push + Firestore notification channels fail (or are skipped
// because the device is cellular-only / offline), the contact
// notification is appended here with a backoff schedule so a
// later drain pass can retry.
//
// Why a Hive box and not sqflite or a JSON file?
//
//   * The two existing local stores (user baseline + risk training
//     examples) already use Hive with the same pattern at
//     [HiveBaselineStore] / [TrainingDataStore]. Reusing that
//     idiom keeps the dependency footprint flat and the
//     init/shutdown story symmetric.
//   * Outbox entries are small structured records -- no joins, no
//     migrations yet -- which is Hive's sweet spot.
//
// Lifecycle:
//
//   * `main.dart` calls `SosOutbox.ensureInitialized()` after
//     [HiveBaselineStore.ensureInitialized] so the box is open
//     before any SOS path can enqueue.
//   * `SosOutboxRetryWorker.drainOnce()` pulls ready entries
//     (nextRetryAt <= now) and calls `markAttempt(id, success)`
//     per entry; success deletes the entry, failure advances the
//     backoff schedule or removes the entry after 5 attempts.
//
// Backoff schedule (seconds):
//
//   attempt 1 ->  15s
//   attempt 2 ->  60s
//   attempt 3 -> 300s
//   attempt 4 -> 900s
//   attempt 5 -> 3600s  (and the entry is removed -- we've tried
//                          hard enough; surface as permanently failed
//                          via the dispatch stream / log)

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

/// Pending channel flags. Stored as a `List<String>` in Hive to
/// keep the adapter simple.
class PendingChannel {
  static const String push = 'push';
  static const String session = 'session';
  static const String sms = 'sms';
}

/// Why the entry was enqueued. Useful for analytics + the UI
/// ("because push failed" vs "because we were offline").
class OutboxReason {
  static const String cellularOnly = 'cellular_only';
  static const String offline = 'offline';
  static const String pushFailed = 'push_failed';
  static const String firestoreFailed = 'firestore_failed';
}

/// Where the SOS was fired from. Traceability only -- does not
/// affect retry logic.
class OutboxSource {
  static const String manual = 'manual';
  static const String shake = 'shake';
  static const String voice = 'voice';
  static const String riskThreshold = 'risk_threshold';
  static const String volumeCombo = 'volume_combo';
  static const String walkExpiry = 'walk_expiry';
  static const String fallExpiry = 'fall_expiry';
}

class OutboxEntry {
  final String id;
  final String contactUid;
  final String contactName;
  final String phone;
  final String body;
  final DateTime createdAt;
  final int attempts;
  final DateTime? lastAttemptAt;
  final DateTime nextRetryAt;
  final List<String> pendingChannels;
  final String reason;
  final String source;

  const OutboxEntry({
    required this.id,
    required this.contactUid,
    required this.contactName,
    required this.phone,
    required this.body,
    required this.createdAt,
    required this.attempts,
    required this.lastAttemptAt,
    required this.nextRetryAt,
    required this.pendingChannels,
    required this.reason,
    required this.source,
  });

  /// Convenience constructor for first-time enqueue. Uses the
  /// supplied [now] so tests can pin the createdAt / nextRetryAt
  /// without monkey-patching `DateTime.now`.
  factory OutboxEntry.fresh({
    required String id,
    required String contactUid,
    required String contactName,
    required String phone,
    required String body,
    required String reason,
    required String source,
    required DateTime now,
    Duration initialDelay = const Duration(seconds: 15),
  }) {
    return OutboxEntry(
      id: id,
      contactUid: contactUid,
      contactName: contactName,
      phone: phone,
      body: body,
      createdAt: now,
      attempts: 0,
      lastAttemptAt: null,
      nextRetryAt: now.add(initialDelay),
      pendingChannels: const [PendingChannel.push, PendingChannel.session],
      reason: reason,
      source: source,
    );
  }

  OutboxEntry copyWith({
    int? attempts,
    DateTime? lastAttemptAt,
    DateTime? nextRetryAt,
    List<String>? pendingChannels,
  }) {
    return OutboxEntry(
      id: id,
      contactUid: contactUid,
      contactName: contactName,
      phone: phone,
      body: body,
      createdAt: createdAt,
      attempts: attempts ?? this.attempts,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      nextRetryAt: nextRetryAt ?? this.nextRetryAt,
      pendingChannels: pendingChannels ?? this.pendingChannels,
      reason: reason,
      source: source,
    );
  }
}

/// TypeAdapter for Hive persistence. typeId 20 (avoids collision
/// with the existing ids 1-3 used by [HiveBaselineStore] and id 10
/// used by [TrainingDataStore]).
class OutboxEntryAdapter extends TypeAdapter<OutboxEntry> {
  @override
  final int typeId = 20;

  @override
  OutboxEntry read(BinaryReader reader) {
    final id = reader.readString();
    final contactUid = reader.readString();
    final contactName = reader.readString();
    final phone = reader.readString();
    final body = reader.readString();
    final createdAtMs = reader.readInt();
    final attempts = reader.readInt();
    final lastAttemptAtMs = reader.readInt();
    final nextRetryAtMs = reader.readInt();
    final pendingChannelsRaw = reader.readString();
    final reason = reader.readString();
    final source = reader.readString();
    return OutboxEntry(
      id: id,
      contactUid: contactUid,
      contactName: contactName,
      phone: phone,
      body: body,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      attempts: attempts,
      lastAttemptAt: lastAttemptAtMs == 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastAttemptAtMs),
      nextRetryAt: DateTime.fromMillisecondsSinceEpoch(nextRetryAtMs),
      pendingChannels: pendingChannelsRaw
          .split('|')
          .where((s) => s.isNotEmpty)
          .toList(),
      reason: reason,
      source: source,
    );
  }

  @override
  void write(BinaryWriter writer, OutboxEntry obj) {
    writer
      ..writeString(obj.id)
      ..writeString(obj.contactUid)
      ..writeString(obj.contactName)
      ..writeString(obj.phone)
      ..writeString(obj.body)
      ..writeInt(obj.createdAt.millisecondsSinceEpoch)
      ..writeInt(obj.attempts)
      ..writeInt(obj.lastAttemptAt?.millisecondsSinceEpoch ?? 0)
      ..writeInt(obj.nextRetryAt.millisecondsSinceEpoch)
      ..writeString(obj.pendingChannels.join('|'))
      ..writeString(obj.reason)
      ..writeString(obj.source);
  }
}

/// Static facade over the `sos_outbox_v1` Hive box. Mirrors the
/// pattern at [HiveBaselineStore] (static helpers + `ensureInitialized`
/// + direct Hive.box access).
class SosOutbox {
  SosOutbox._();

  static const String boxName = 'sos_outbox_v1';
  static const int _adapterId = 20;

  /// Maximum retry attempts before the entry is removed and
  /// surfaced as permanently failed.
  static const int _maxAttempts = 5;

  /// Backoff schedule in seconds. Indexed by `attempts` (the
  /// number of attempts already made). Length must equal
  /// [_maxAttempts].
  static const List<int> _backoffSeconds = [15, 60, 300, 900, 3600];

  static bool _initialized = false;

  /// Broadcast stream of size changes. UI badges subscribe here
  /// so the "X dispatches queued" pill updates without polling.
  /// Lazy + re-creatable: a closed controller (after tearDown)
  /// gets a fresh one on next access. Tests rely on this to
  /// avoid "Cannot add new events after calling close" errors
  /// when setUp runs after tearDown.
  static StreamController<int>? _sizeCtrl;
  static StreamController<int> get _sizeCtrlGetter {
    final c = _sizeCtrl;
    if (c == null || c.isClosed) {
      _sizeCtrl = StreamController<int>.broadcast();
    }
    return _sizeCtrl!;
  }

  static Stream<int> get sizeStream => _sizeCtrlGetter.stream;

  /// Reactive accessor for the current size. Returns the live box
  /// length (cheap).
  static int get size {
    if (!_initialized) return 0;
    return _box.length;
  }

  static Box<OutboxEntry> get _box => Hive.box<OutboxEntry>(boxName);

  /// Idempotent. Registers the [OutboxEntryAdapter] (typeId 20)
  /// and opens the box. Safe to call from `main.dart` and from
  /// tests; the second call short-circuits as long as the box is
  /// still open. The `isBoxOpen` re-check defends against the case
  /// where the box was closed out from under us (test teardown
  /// deletes the storage dir; a later `ensureInitialized` from a
  /// different tmpDir must reopen rather than short-circuit).
  static Future<void> ensureInitialized() async {
    if (_initialized && Hive.isBoxOpen(boxName)) return;
    _initialized = true;
    if (!Hive.isAdapterRegistered(_adapterId)) {
      Hive.registerAdapter(OutboxEntryAdapter());
    }
    await Hive.openBox<OutboxEntry>(boxName);
    _sizeCtrlGetter.add(_box.length);
  }

  /// Append an entry. Size stream fires.
  static Future<void> enqueue(OutboxEntry entry) async {
    await _ensureOpen();
    await _box.put(entry.id, entry);
    _sizeCtrlGetter.add(_box.length);
  }

  /// Return entries whose `nextRetryAt <= now`, capped at [limit].
  /// Returns the oldest first (createdAt ascending) so a long
  /// backlog drains in FIFO order.
  static Future<List<OutboxEntry>> pendingReady({
    int limit = 50,
    DateTime? now,
  }) async {
    await _ensureOpen();
    final cutoff = now ?? DateTime.now();
    final all = _box.values.toList();
    all.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final ready = all
        .where((e) => !e.nextRetryAt.isAfter(cutoff))
        .take(limit)
        .toList();
    return ready;
  }

  /// All entries, regardless of readiness. For the UI modal.
  static Future<List<OutboxEntry>> all() async {
    await _ensureOpen();
    final list = _box.values.toList();
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  /// Record an attempt. On success the entry is deleted; on
  /// failure the attempt counter + nextRetryAt are advanced, and
  /// after [_maxAttempts] total attempts the entry is removed and
  /// the function returns `false` to signal "permanently failed".
  static Future<bool> markAttempt(
    String id,
    bool success, {
    DateTime? now,
  }) async {
    await _ensureOpen();
    final entry = _box.get(id);
    if (entry == null) return true; // already gone; treat as success
    if (success) {
      await _box.delete(id);
      _sizeCtrlGetter.add(_box.length);
      return true;
    }
    final attempts = entry.attempts + 1;
    if (attempts >= _maxAttempts) {
      // Out of retries; drop the entry. Permanent failure is
      // surfaced by the dispatcher via the existing
      // [DispatchStatus.failed] event so the UI's contact log
      // reflects the outcome.
      await _box.delete(id);
      _sizeCtrlGetter.add(_box.length);
      return false;
    }
    final updated = entry.copyWith(
      attempts: attempts,
      lastAttemptAt: now ?? DateTime.now(),
      nextRetryAt: (now ?? DateTime.now()).add(_backoffFor(attempts)),
    );
    await _box.put(id, updated);
    return true;
  }

  /// Remove an entry outright (e.g. user tapped "Discard" on the
  /// queued pill in the SOS screen).
  static Future<void> remove(String id) async {
    await _ensureOpen();
    await _box.delete(id);
    _sizeCtrlGetter.add(_box.length);
  }

  /// Wipe the entire outbox. Used by "Discard all" UI button +
  /// tests' `tearDown`.
  static Future<void> clear() async {
    await _ensureOpen();
    await _box.clear();
    _sizeCtrlGetter.add(_box.length);
  }

  /// Backoff schedule accessor so tests can pin expected delays
  /// without re-encoding the constant.
  static Duration _backoffFor(int attempts) {
    if (attempts < 1) {
      return Duration(seconds: _backoffSeconds[0]);
    }
    final idx = (attempts - 1).clamp(0, _backoffSeconds.length - 1);
    return Duration(seconds: _backoffSeconds[idx]);
  }

  /// Public accessor for the backoff schedule. Used by tests
  /// (`expect(nextRetryAt - now, Duration(seconds: 60))`).
  @visibleForTesting
  static Duration backoffFor(int attempts) => _backoffFor(attempts);

  static Future<void> _ensureOpen() async {
    if (_initialized) return;
    await ensureInitialized();
  }

  /// Close the size-stream controller. Used in `tearDown` of the
  /// app-wide shutdown path. Tests generally don't need this.
  static Future<void> disposeSizeStream() async {
    final c = _sizeCtrl;
    if (c != null && !c.isClosed) await c.close();
    _sizeCtrl = null;
  }

  /// Reset the static init gate. Tests use this in `setUp` so the
  /// next `ensureInitialized` opens a fresh box against the
  /// per-test temp directory rather than short-circuiting on a
  /// stale "already initialized" flag from a previous test.
  @visibleForTesting
  static Future<void> resetForTesting() async {
    _initialized = false;
    if (Hive.isBoxOpen(boxName)) {
      await Hive.box<OutboxEntry>(boxName).close();
    }
  }
}
