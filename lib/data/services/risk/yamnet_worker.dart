// lib/data/services/risk/yamnet_worker.dart
//
// Long-lived background isolate wrapper around YAMNet (a 3.8 MB
// MobileNet-based audio event classifier). Replaces the previous
// `YamnetBridge` which ran the model synchronously on the UI
// isolate — every 1 s tick cost ~80-200 ms of UI-thread time on
// mid-range Android, which is what caused the user-reported app
// hang when voice detection was enabled.
//
// Public API is intentionally identical to `YamnetBridge` so the
// existing callers in `audio_collector.dart` and
// `risk_detection_service.dart` don't need to change:
//
//   - `bool get isLoaded`
//   - `Future<bool> load({String assetPath = ...})`
//   - `Future<AudioEventScore> classify(Float32List samples)`
//   - `Future<void> close()`
//
// Architecture:
//   [UI isolate]                          [Worker isolate]
//     AudioCollector                        yamnetWorkerEntry
//          │                                       │
//          ├─ rootBundle.load(assetPath)           │
//          │  (UI-only)                            │
//          ├─ Isolate.spawn(entry, ...)  ────────►│  Interpreter.fromBuffer(bytes)
//          │                                       │
//          ├─ classify(pcm) ─────────────────────► │  run inference
//          │                                       │  build score map
//          │  ◄────── AudioEventScore map ───────── │  post result
//          ├─ _audioScoreCtrl.add(score)           │
//          │                                       │
//          ├─ close() ────────────────────────────►│  Isolate.exit()
//
// `rootBundle` is NOT available in spawned isolates, so the model
// bytes are loaded on the UI isolate and shipped to the worker.
// `Interpreter.fromBuffer(bytes)` is isolate-safe and is what the
// worker uses to create its TFLite interpreter.

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:tflite_flutter/tflite_flutter.dart';

import 'yamnet_bridge.dart' show AudioEventScore;

// ── Worker entry point ───────────────────────────────────────────────────
//
// Top-level function (Dart requires this for Isolate.spawn). Runs
// on the worker isolate forever (until 'close' arrives). Holds the
// TFLite interpreter as a local variable.

@pragma('vm:entry-point')
void yamnetWorkerEntry(SendPort mainSendPort) async {
  final receivePort = ReceivePort();
  mainSendPort.send(receivePort.sendPort);

  Interpreter? interpreter;
  // YAMNet output rank can be 1D (`[521]`, MediaPipe build) or
  // 2D (`[1, 521]`, TF-Hub build). Probed once after load.
  int outputSize = 0;
  int outputRank = 1;
  int inputSize = 0;

  void reply(SendPort replyTo, Object message) {
    try {
      replyTo.send(message);
    } catch (e) {
      debugPrint('[YamnetWorker] reply failed: $e');
    }
  }

  receivePort.listen((message) async {
    if (message is! Map) return;
    final replyTo = message['replyTo'];
    if (replyTo is! SendPort) return;
    switch (message['cmd']) {
      case 'load':
        try {
          // SendPort.send flattens Uint8List to List<int> on the
          // receiving end — cast and wrap so Interpreter.fromBuffer
          // sees the typed buffer it expects.
          final rawBytes = (message['bytes'] as List<int>);
          final bytes = Uint8List.fromList(rawBytes);
          // Interpreter.fromBuffer is SYNCHRONOUS (it just wraps
          // the bytes you hand it). Only fromAsset is async because
          // it has to read rootBundle.
          interpreter = Interpreter.fromBuffer(
            bytes,
            options: InterpreterOptions()..threads = 1,
          );
          final inShape = interpreter!.getInputTensor(0).shape;
          inputSize = inShape.reduce((a, b) => a * b);
          outputRank = interpreter!.getOutputTensor(0).shape.length;
          outputSize = interpreter!
              .getOutputTensor(0)
              .shape
              .reduce((a, b) => a * b);
          debugPrint('[YamnetWorker] loaded '
              '($inShape → rank=$outputRank, size=$outputSize)');
          reply(replyTo, {'ok': true});
        } catch (e) {
          debugPrint('[YamnetWorker] load failed: $e');
          interpreter = null;
          reply(replyTo, {'ok': false, 'error': e.toString()});
        }
        break;
      case 'classify':
        final requestId = message['requestId'];
        if (interpreter == null) {
          reply(replyTo, {
            'ok': true,
            'requestId': requestId,
            'score': neutralScoreMap(),
          });
          return;
        }
        try {
          final samples = (message['samples'] as Float32List);
          final inputLen = samples.length.clamp(0, inputSize);
          final flatInput = Float32List(inputSize);
          for (int i = 0; i < inputLen; i++) {
            flatInput[i] = samples[i];
          }
          final input = outputRank == 1
              ? flatInput
              : flatInput.reshape(interpreter!.getInputTensor(0).shape);
          final outputs = <int, Object>{};
          final outputCount = interpreter!.getOutputTensors().length;
          final out0Shape = interpreter!.getOutputTensor(0).shape;
          final scores = Float32List(outputSize).reshape(out0Shape);
          outputs[0] = scores;
          if (outputCount > 1) {
            // TF-Hub YAMNet has a second output (embeddings).
            // MediaPipe build has one. Probe and only allocate if
            // present.
            final out1Shape = interpreter!.getOutputTensor(1).shape;
            final out1Size = out1Shape.reduce((a, b) => a * b);
            outputs[1] = Float32List(out1Size).reshape(out1Shape);
          }
          interpreter!.runForMultipleInputs([input], outputs);
          final flatScores = flattenScores(scores);
          reply(replyTo, {
            'ok': true,
            'requestId': requestId,
            'score': aggregateToMap(flatScores),
          });
        } catch (e) {
          debugPrint('[YamnetWorker] classify failed: $e');
          reply(replyTo, {
            'ok': true,
            'requestId': requestId,
            'score': neutralScoreMap(),
            'error': e.toString(),
          });
        }
        break;
      case 'close':
        try {
          interpreter?.close();
        } catch (_) {}
        receivePort.close();
        // Isolate.exit() does not return — it terminates the
        // isolate. So no `break` here.
        Isolate.exit();
      default:
        reply(replyTo, {'ok': false, 'error': 'unknown_cmd'});
    }
  });
}

// ── Worker helpers (top-level, isolated) ─────────────────────────────────

const List<int> _verbalAggressionIdx = [
  2, 3, 6, 7, 8, 9, 10, 11, 12, 13, 17, 19, 405,
];
const List<int> _glassBreakingIdx = [414, 415, 416];
const List<int> _vehicleImpactIdx = [284, 285, 290, 291];
const List<int> _explosionIdx = [387, 388, 389, 390, 391, 392];
const List<int> _alarmIdx = [
  388, 391, 396, 397, 398, 399, 400, 401, 402,
];

List<double> flattenScores(dynamic scores) {
  if (scores is List<List<double>>) {
    return scores.isEmpty ? <double>[] : scores[0];
  }
  if (scores is List<double>) {
    return scores;
  }
  return <double>[];
}

Map<String, dynamic> neutralScoreMap() => {
      'verbalAggression': 0.0,
      'glassBreaking': 0.0,
      'vehicleImpact': 0.0,
      'explosion': 0.0,
      'alarm': 0.0,
      'topClassScore': 0.0,
      'topClassName': '',
    };

Map<String, dynamic> aggregateToMap(List<double> scores) {
  if (scores.isEmpty) return neutralScoreMap();
  double maxIn(List<int> indices) {
    var m = 0.0;
    for (final i in indices) {
      if (i < scores.length && scores[i] > m) m = scores[i];
    }
    return m;
  }
  int topIdx = 0;
  for (int i = 1; i < scores.length; i++) {
    if (scores[i] > scores[topIdx]) topIdx = i;
  }
  return {
    'verbalAggression': maxIn(_verbalAggressionIdx),
    'glassBreaking': maxIn(_glassBreakingIdx),
    'vehicleImpact': maxIn(_vehicleImpactIdx),
    'explosion': maxIn(_explosionIdx),
    'alarm': maxIn(_alarmIdx),
    'topClassScore': scores[topIdx],
    'topClassName': 'class_$topIdx',
  };
}

// ── UI-isolate side: YamnetWorker ────────────────────────────────────────

class YamnetWorker {
  YamnetWorker();

  Isolate? isolate;
  SendPort? workerSendPort;
  ReceivePort? receivePort;
  bool loaded = false;
  int nextRequestId = 1;
  final Map<int, Completer<AudioEventScore>> pending = {};
  Completer<SendPort>? _handshakeCompleter;

  bool get isLoaded => loaded;

  /// Load the YAMNet model into a freshly-spawned worker isolate.
  ///
  /// Reads the model bytes via `rootBundle.load` on the UI isolate
  /// (the asset bundle isn't available in spawned isolates) and
  /// ships them to the worker, which builds the TFLite interpreter
  /// via `Interpreter.fromBuffer`. Idempotent: if already loaded,
  /// returns `true` without re-spawning.
  Future<bool> load({
    String assetPath = 'assets/models/yamnet.tflite',
  }) async {
    if (loaded) return true;
    try {
      // 1. Load model bytes on the UI isolate.
      final byteData = await rootBundle.load(assetPath);
      final bytes = byteData.buffer.asUint8List();

      // 2. Spawn the worker isolate. Handshake: the worker sends
      // its SendPort as the first message; we listen once and
      // route responses through the same port thereafter.
      receivePort = ReceivePort();
      _handshakeCompleter = Completer<SendPort>();
      receivePort!.listen(_onWorkerMessage);
      isolate = await Isolate.spawn(
        yamnetWorkerEntry,
        receivePort!.sendPort,
        debugName: 'yamnet-worker',
      );
      final port = await _handshakeCompleter!.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TimeoutException(
          'yamnet worker did not post its SendPort within 5 s',
        ),
      );
      workerSendPort = port;

      // 3. Send the load command with model bytes.
      final replyPort = ReceivePort();
      final ok = await _roundtrip(replyPort, {
        'cmd': 'load',
        'bytes': bytes,
        'replyTo': replyPort.sendPort,
      });
      replyPort.close();
      if (!ok) {
        await teardown();
        return false;
      }
      loaded = true;
      debugPrint('[YamnetWorker] ready');
      return true;
    } catch (e) {
      debugPrint('[YamnetWorker] load failed: $e');
      await teardown();
      return false;
    }
  }

  /// Classify a 1-second window of 16 kHz mono PCM. Returns a
  /// neutral `AudioEventScore` if the worker isn't loaded yet
  /// (mirrors the previous bridge's behaviour so callers don't
  /// need to gate on `isLoaded`).
  Future<AudioEventScore> classify(Float32List samples) async {
    if (!loaded || workerSendPort == null) {
      return AudioEventScore.neutral;
    }
    final requestId = nextRequestId++;
    final completer = Completer<AudioEventScore>();
    pending[requestId] = completer;
    try {
      workerSendPort!.send({
        'cmd': 'classify',
        'requestId': requestId,
        'samples': samples,
      });
    } catch (e) {
      pending.remove(requestId);
      return AudioEventScore.neutral;
    }
    // Don't block forever — a stuck worker shouldn't hang the UI.
    return completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        pending.remove(requestId);
        debugPrint('[YamnetWorker] classify timeout for request '
            '$requestId — returning neutral');
        return AudioEventScore.neutral;
      },
    );
  }

  Future<void> close() async {
    if (workerSendPort != null) {
      try {
        final replyPort = ReceivePort();
        await _roundtrip(replyPort, {
          'cmd': 'close',
          'replyTo': replyPort.sendPort,
        }).timeout(const Duration(seconds: 1), onTimeout: () => false);
        replyPort.close();
      } catch (_) {/* best-effort */}
    }
    await teardown();
  }

  // ── Internal ──────────────────────────────────────────────────────────

  void _onWorkerMessage(Object? message) {
    if (message is SendPort) {
      // Handshake message — worker posts its own SendPort as the
      // first event so we know where to send subsequent commands.
      _handshakeCompleter?.complete(message);
      return;
    }
    if (message is! Map) return;
    final requestId = message['requestId'];
    if (requestId is! int) return;
    final completer = pending.remove(requestId);
    if (completer == null || completer.isCompleted) return;
    final scoreMap = message['score'];
    if (scoreMap is Map) {
      completer.complete(scoreFromMap(scoreMap));
    } else {
      completer.complete(AudioEventScore.neutral);
    }
  }

  AudioEventScore scoreFromMap(Map map) => AudioEventScore(
        verbalAggression:
            (map['verbalAggression'] as num?)?.toDouble() ?? 0.0,
        glassBreaking: (map['glassBreaking'] as num?)?.toDouble() ?? 0.0,
        vehicleImpact: (map['vehicleImpact'] as num?)?.toDouble() ?? 0.0,
        explosion: (map['explosion'] as num?)?.toDouble() ?? 0.0,
        alarm: (map['alarm'] as num?)?.toDouble() ?? 0.0,
        topClassScore: (map['topClassScore'] as num?)?.toDouble() ?? 0.0,
        topClassName: (map['topClassName'] as String?) ?? '',
      );

  Future<bool> _roundtrip(
    ReceivePort replyPort,
    Map<String, Object?> message,
  ) async {
    final result = Completer<bool>();
    replyPort.listen((m) {
      if (m is Map && !result.isCompleted) {
        result.complete(m['ok'] == true);
      }
    });
    workerSendPort!.send(message);
    return result.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        debugPrint('[YamnetWorker] roundtrip timeout');
        return false;
      },
    );
  }

  Future<void> teardown() async {
    loaded = false;
    workerSendPort = null;
    try {
      isolate?.kill(priority: Isolate.beforeNextEvent);
    } catch (_) {}
    isolate = null;
    receivePort?.close();
    receivePort = null;
    _handshakeCompleter = null;
    // Cancel any in-flight requests so awaiting callers don't hang.
    for (final c in pending.values) {
      if (!c.isCompleted) c.complete(AudioEventScore.neutral);
    }
    pending.clear();
  }
}
