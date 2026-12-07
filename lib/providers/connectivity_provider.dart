// lib/providers/connectivity_provider.dart
//
// Riverpod exposure for [ConnectivityService]. Three providers:
//
//   • [connectivityServiceProvider] -- the singleton-ish service
//     instance. Riverpod owns its lifecycle (dispose on container
//     teardown).
//
//   • [connectivityStateProvider] -- a `StreamProvider` so any UI
//     widget can `ref.watch` the latest connectivity state and
//     rebuild on transitions.
//
//   • [connectivityCurrentProvider] -- a sync `Provider` that
//     returns the cached `current` value. Use this for one-shot
//     reads in dispatch / send paths where you don't want to
//     `await` a stream.
//
// `main.dart` also calls `ConnectivityService.ensureInitialized()`
// (or just constructs an instance and awaits `initialize`) before
// `runApp` so the first frame sees a real state, not `unknown`.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/services/connectivity_service.dart';
import '../data/services/sos/sos_outbox.dart';

final connectivityServiceProvider = Provider<ConnectivityService>((ref) {
  final svc = ConnectivityService();
  // Fire-and-forget: the broadcast stream will emit the initial
  // state once `initialize` resolves, and `connectivityStateProvider`
  // is wired to that stream so consumers see the value when it
  // arrives. `main.dart` also calls `initialize` so production
  // never relies on the Provider lazy path.
  // ignore: discarded_futures
  svc.initialize();
  ref.onDispose(svc.dispose);
  return svc;
});

final connectivityStateProvider = StreamProvider<ConnectivityState>((ref) {
  final svc = ref.watch(connectivityServiceProvider);
  return svc.state;
});

final connectivityCurrentProvider = Provider<ConnectivityState>((ref) {
  final svc = ref.watch(connectivityServiceProvider);
  return svc.current;
});

/// Reactive accessor for the SOS outbox size. UI badges (the
/// "X dispatches queued" pill on the SOS screen) watch this so
/// they update without polling. The first value is the current
/// size at subscription time so the pill renders correctly even
/// before the first stream emission.
final sosOutboxSizeProvider = StreamProvider<int>((ref) async* {
  yield SosOutbox.size;
  yield* SosOutbox.sizeStream;
});
