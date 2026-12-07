// test/risk/yamnet_worker_test.dart
//
// Sanity-check the worker isolate wrapper. We can't run TFLite
// inside `flutter test` (the Windows test runner can't load
// libtensorflowlite_c-win.dll), so this test only exercises the
// paths that don't need the model — `isLoaded`, `classify()`
// returning neutral when not loaded, and idempotent `close()`.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/risk/yamnet_worker.dart';

void main() {
  group('YamnetWorker (isolate wrapper)', () {
    test('starts in not-loaded state', () {
      final w = YamnetWorker();
      expect(w.isLoaded, false);
    });

    test('classify() returns neutral when worker not loaded', () async {
      final w = YamnetWorker();
      // classify() must not throw even when the worker isn't
      // loaded — callers (AudioCollector._flush) don't gate on
      // isLoaded themselves; they rely on the neutral fallback.
      final score = await w.classify(Float32List(15600));
      expect(score.topClassScore, 0.0);
      expect(score.topClassName, '');
      expect(score.verbalAggression, 0.0);
    });

    test('close() is idempotent', () async {
      final w = YamnetWorker();
      // Closing without ever loading must not throw.
      await w.close();
      await w.close();
      expect(w.isLoaded, false);
    });
  });
}
