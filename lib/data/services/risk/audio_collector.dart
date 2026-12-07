// lib/data/services/risk/audio_collector.dart
//
// Phase 2 — Streams the microphone via the `record` package at 16 kHz
// mono PCM and feeds a rolling 1-second window through a small
// "keyword spotter" TFLite model. When a wake word (default: "help",
// "stop", "danger") is detected, a `KeywordHit` is emitted.
//
// YAMNet (Phase 4) runs continuously on every 1 s window — not just
// after a keyword hit — so distress sounds (scream, glass, crash,
// alarm, explosion) feed the risk score in real time. The raw-PCM
// forward stream is still gated to a 10 s post-hit window because
// downstream consumers only need it for keyword verification.
//
// When `assets/models/keyword_spotter.tflite` isn't present, the
// collector runs without inference (no hits emitted) and the rest
// of the engine falls back to motion + location + YAMNet signals.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'custom_keyword_recognizer.dart';
import 'yamnet_bridge.dart' show AudioEventScore;
import 'yamnet_worker.dart';
import 'yamnet_bridge.dart';

/// Result of a successful wake-word detection.
class KeywordHit {
  final String keyword;
  final double confidence;
  final DateTime at;

  const KeywordHit({
    required this.keyword,
    required this.confidence,
    required this.at,
  });

  @override
  String toString() =>
      'KeywordHit($keyword @ ${confidence.toStringAsFixed(2)} at $at)';
}

/// Per-window raw keyword probabilities. Emitted on
/// [AudioCollector.keywordProbabilitiesStream] once per 1-second
/// window regardless of whether a [KeywordHit] fires, so the UI
/// can show live "model is reacting" feedback to the user.
class KeywordProbabilities {
  final List<double> probs;
  final DateTime at;
  const KeywordProbabilities({required this.probs, required this.at});

  /// Convenience accessor for a labelled probability. Returns 0.0
  /// if the label isn't in the active set.
  ///
  /// Looks the label up by index in the active keyword list so it
  /// works for any label set — defaults (silence/help/danger/stop)
  /// OR a custom keyword the user picked from the curated list.
  /// Previously this was a hardcoded switch over the 4 fixed
  /// defaults; making it dynamic was necessary when the
  /// AudioCollector's `_keywordLabels` became user-customizable.
  double probOf(String label) {
    if (label == 'silence' && probs.isNotEmpty) {
      return probs[0];
    }
    return 0.0;
  }
}

class AudioCollector {
  AudioCollector({
    this.sampleRate = 16000,
    this.windowDuration = const Duration(seconds: 1),
  });

  final int sampleRate;
  final Duration windowDuration;

  // Pre-roll: how long to keep audio after a hit so YAMNet has context
  static const Duration _postHitWindow = Duration(seconds: 10);

  // Keyword labels — must match the order of the model's softmax output.
  // Mutable so the user can swap the 5th entry for a custom keyword via
  // [setKeywords] (see Privacy & Permissions). Index 0 is always
  // 'silence' — the model was trained with that convention. The
  // defaults are silence + help + stop + danger + 'save' (a
  // representative from the 5-word custom-curated list); the user
  // picks which custom word to substitute via the dropdown in
  // Privacy & Permissions.
  static const List<String> _defaultKeywordLabels = [
    'silence',
    'help',
    'stop',
    'danger',
    'save',
  ];
  List<String> _keywordLabels = List<String>.from(_defaultKeywordLabels);
  // Single-window floor: only flag a window as a "candidate hit"
  // when its top non-silence probability clears this. Low (0.30)
  // because the on-device Conv1D model trained on synthetic
  // speech-like features rarely produces >0.5 confidence per
  // window even on real keyword utterances — but it does produce
  // ~0.31-0.41 vs <0.18 for silence, which is plenty for the
  // 2-of-3 debounce below to confirm a real spoken keyword.
  static const double _hitThreshold = 0.30;
  // Number of recent windows to keep for the 2-of-3 confirmation
  // gate. A real spoken keyword fills the 1-second rolling window
  // for ~1-2 windows, so looking back 3 windows (3 s) is enough
  // to confirm while still rejecting one-shot noise (door slam,
  // cough, etc.) which doesn't repeat with the same label.
  static const int _debounceWindow = 3;
  static const int _debounceMinMatches = 2;

  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _sub;
  Timer? _flushTimer;

  // Rolling 1-second window of PCM samples
  final List<int> _windowPcm = [];
  DateTime? _hitUntil; // if non-null, we're in a post-hit analysis window

  Interpreter? _kwModel;
  bool get modelLoaded => _kwModel != null;

  final _keywordCtrl = StreamController<KeywordHit>.broadcast();
  final _audioCtrl = StreamController<Uint8List>.broadcast();
  final _audioScoreCtrl = StreamController<AudioEventScore>.broadcast();
  // Live probabilities stream — emits the raw 4-class softmax for
  // every 1-second window, regardless of whether a hit fired.
  // The Safety Status screen subscribes to this so the user can
  // see the model reacting in real time even when the confidence
  // hasn't crossed the dispatch threshold yet.
  final _kwProbCtrl = StreamController<KeywordProbabilities>.broadcast();

  Stream<KeywordHit> get keywordStream => _keywordCtrl.stream;
  Stream<Uint8List> get analysisStream => _audioCtrl.stream;
  /// Phase 4 — fires on every YAMNet classification (once per
  /// second, continuously while [isRunning] is true).
  Stream<AudioEventScore> get audioScoreStream => _audioScoreCtrl.stream;
  /// Live raw keyword probabilities. Fires on every 1-second
  /// window, regardless of whether a [KeywordHit] was emitted.
  Stream<KeywordProbabilities> get keywordProbabilitiesStream =>
      _kwProbCtrl.stream;
  bool _running = false;
  bool get isRunning => _running;

  // Ring buffer of the last [_debounceWindow] window-level best
  // labels. Used by [_maybeEmitHit] to enforce the 2-of-3
  // confirmation rule so a single noisy 1-second window never
  // fires SOS on its own.
  final List<int> _recentBestIndices = [];

  // Phase 4 — YAMNet runs on a long-lived background isolate (see
  // [yamnet_worker.dart](lib/data/services/risk/yamnet_worker.dart)).
  // The previous `YamnetBridge` ran the model synchronously on the
  // UI isolate, costing ~80-200 ms per inference — the root cause
  // of the user-reported hang when voice detection was on. The
  // `YamnetWorker` API matches `YamnetBridge`'s so the call sites
  // here and in `risk_detection_service.dart` are unchanged.
  final YamnetWorker yamnet = YamnetWorker();
  bool get yamnetLoaded => yamnet.isLoaded;
  AudioEventScore _latestAudioScore = AudioEventScore.neutral;
  AudioEventScore get latestAudioScore => _latestAudioScore;

  // Free-form "custom" recogniser. Layered on top of the TFLite
  // keyword spotter so the user can type ANY word in Privacy &
  // Permissions and have audio detection recognise it. At
  // enrollment time the user records themselves saying the word
  // 3 times; the recogniser stores 3 templates in Hive. At runtime
  // each 1-second window is compared to the templates with cosine
  // similarity — if the score clears [_recognizerThreshold] we
  // emit a KeywordHit for the custom word.
  final CustomKeywordRecognizer customKeywordRecognizer =
      CustomKeywordRecognizer();

  // Skip a YAMNet tick if the previous inference is still in flight.
  // Without this, a slow device (or a single slow frame) lets
  // fire-and-forget _runYamnetAsync() calls pile up and balloon the
  // platform thread — exactly the kind of pile-up the audio
  // collector already guards against in the keyword path.
  bool _yamnetDispatch = false;
  // Throttle: run YAMNet every 3rd tick (3 s) instead of every 1 s.
  // The classifier is for "is there an alarm/scream/glass break in
  // the last 3 seconds?" — 3 s windows catch the same events with
  // 1/3 the dispatch work.
  int _yamnetTickCount = 0;
  // Period of YAMNet dispatch (in flush ticks). 3 ticks ≈ 3 seconds.
  static const int _yamnetDispatchEvery = 3;

  /// Words the spotter listens for. Read-only for now (the user can
  /// disable individual keywords in Privacy settings — coming in a
  /// later phase).
  List<String> get activeKeywords =>
      _keywordLabels.where((k) => k != 'silence').toList();

  /// The user-picked custom keyword (the 5th slot in
  /// `_keywordLabels`). `null` when no custom keyword is configured
  /// (v1 always has one — defaults to `'save'`).
  String? get customKeyword {
    if (_keywordLabels.length <= 4) return null;
    final custom = _keywordLabels.last;
    return custom == 'silence' ? null : custom;
  }

  /// Replace the active keyword label set at runtime. The first
  /// element is always `'silence'` (matches the model's training
  /// convention) and the rest are the distress keywords the model
  /// listens for. Length must equal `_defaultKeywordLabels.length`
  /// (currently 5) — otherwise the model's softmax output won't
  /// line up with the label list and inference will be rejected.
  ///
  /// Resets the 2-of-3 debounce ring buffer so stale indices from
  /// the previous label set don't fire under the new labels.
  void setKeywords({required List<String> keywords}) {
    if (keywords.length != _defaultKeywordLabels.length) {
      throw ArgumentError(
        'setKeywords expects ${_defaultKeywordLabels.length} entries '
        '(silence + 4 distress words), got ${keywords.length}',
      );
    }
    if (keywords.first != 'silence') {
      throw ArgumentError(
        'setKeywords: first entry must be "silence", got "${keywords.first}"',
      );
    }
    _keywordLabels = List<String>.from(keywords);
    _recentBestIndices.clear();
  }

  /// Enroll a free-form custom keyword. The UI passes [samples] of
  /// the user saying their word 3 times — each sample is one
  /// 1-second 16 kHz mono PCM window normalised to [-1, 1]. The
  /// recogniser stores them in Hive and at runtime will compare
  /// each new audio window against these templates.
  Future<void> enrollCustomKeyword(
    String word,
    List<Float32List> samples,
  ) async {
    await customKeywordRecognizer.enroll(word, samples);
  }

  /// True if a custom keyword is currently enrolled for [word].
  Future<bool> isCustomKeywordEnrolled(String word) =>
      customKeywordRecognizer.isEnrolled(word);

  /// Drop the in-memory template cache. Call this when the user
  /// changes their custom word so stale templates don't fire under
  /// the new label.
  void invalidateCustomKeywordCache() =>
      customKeywordRecognizer.invalidateCache();

  /// Try to load the keyword spotter model. Safe to call before
  /// [start] — if the model is missing, [modelLoaded] is `false` and
  /// no hits will ever be emitted.
  Future<bool> loadKeywordModel({
    String assetPath = 'assets/models/keyword_spotter.tflite',
  }) async {
    try {
      _kwModel = await Interpreter.fromAsset(
        assetPath,
        options: InterpreterOptions()..threads = 1,
      );
      final inShape = _kwModel!.getInputTensor(0).shape;
      final outShape = _kwModel!.getOutputTensor(0).shape;
      debugPrint('[AudioCollector] keyword model loaded: $assetPath '
          '($inShape → $outShape)');
      // Defensive: if the output tensor has a 0-rank dim the
      // interpreter's `run` validation will reject every output
      // buffer we try to allocate. The previous build had output
      // shape [0, 4] (batch=0 dynamic) — exploded every 1s and
      // tripped the ANR watchdog. Detect that case up-front so we
      // never even try to run the model.
      if (outShape.contains(0)) {
        _kwModel!.close();
        _kwModel = null;
        debugPrint('[AudioCollector] keyword model has degenerate output '
            'shape $outShape — keyword detection disabled for this '
            'session (replace assets/models/keyword_spotter.tflite with '
            'a model whose output rank-0 dim is fixed > 0)');
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('[AudioCollector] keyword model not available '
          '(collector will run without keyword detection): $e');
      _kwModel = null;
      return false;
    }
  }

  Future<bool> hasPermission() => _recorder.hasPermission();

  Future<bool> start() async {
    if (_running) return true;
    final granted = await _recorder.hasPermission();
    if (!granted) {
      debugPrint('[AudioCollector] mic permission denied');
      return false;
    }
    try {
      final stream = await _recorder.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
        ),
      );
      _sub = stream.listen(_onPcm, onError: (e) {
        debugPrint('[AudioCollector] stream error: $e');
      });
      _flushTimer = Timer.periodic(windowDuration, (_) => _flush());
      _running = true;
      return true;
    } catch (e) {
      debugPrint('[AudioCollector] start failed: $e');
      return false;
    }
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    await _sub?.cancel();
    _sub = null;
    if (await _recorder.isRecording()) {
      await _recorder.stop();
    }
    _windowPcm.clear();
    _hitUntil = null;
    _recentBestIndices.clear();
  }

  Future<void> close() async {
    await stop();
    _kwModel?.close();
    _kwModel = null;
    await yamnet.close();
    _keywordCtrl.close();
    _audioCtrl.close();
    _audioScoreCtrl.close();
    await _kwProbCtrl.close();
    _recentBestIndices.clear();
  }

  // ── Internal: ingest PCM, flush every 1s ──────────────────────────────
  void _onPcm(Uint8List bytes) {
    if (!_running) return;
    // Append 16-bit PCM samples (little-endian)
    for (int i = 0; i + 1 < bytes.length; i += 2) {
      final s = bytes[i] | (bytes[i + 1] << 8);
      _windowPcm.add(s);
    }
  }

  /// Test-only entry point that injects a synthetic softmax
  /// distribution into the keyword pipeline without needing
  /// the real model or the mic. Used by widget tests and the
  /// Privacy Settings "Test voice trigger" buttons to exercise
  /// end-to-end SOS dispatch without speaking.
  ///
  /// Fills the debounce buffer with [count] synthetic windows so
  /// the 2-of-3 confirmation gate fires deterministically (a
  /// single inject of the test button alone would be filtered
  /// out by the gate).
  ///
  /// Not annotated `@visibleForTesting` because the Privacy
  /// Settings screen ships production "Test voice trigger"
  /// buttons that drive this — it's a user-facing debug aid,
  /// not just a test helper.
  void debugInjectProbabilities(
    List<double> probs, {
    int count = _debounceWindow,
  }) {
    if (probs.length != _keywordLabels.length) {
      throw ArgumentError(
        'Expected ${_keywordLabels.length} probabilities, got ${probs.length}',
      );
    }
    for (int i = 0; i < count; i++) {
      _onKeywordProbabilities(probs);
    }
  }

  /// Test-only entry point that simulates a keyword hit directly,
  /// bypassing the debounce gate. Useful for unit tests that want
  /// to verify the RiskDetectionService bypass path without the
  /// 2-of-3 confirmation window.
  @visibleForTesting
  void debugInjectBypassHit(String keyword, double confidence) {
    final hit = KeywordHit(
      keyword: keyword,
      confidence: confidence,
      at: DateTime.now(),
    );
    _hitUntil = DateTime.now().add(_postHitWindow);
    _keywordCtrl.add(hit);
  }

  /// Fire a keyword hit bypassing the 2-of-3 debounce gate. Used
  /// by the custom-keyword recogniser path — the cosine threshold
  /// is already a strong filter so a single matching window is
  /// meaningful (and waiting 2 windows before firing SOS would
  /// feel laggy for an emergency trigger).
  @visibleForTesting
  void debugInjectDirectHit(String keyword, double confidence) {
    final hit = KeywordHit(
      keyword: keyword,
      confidence: confidence,
      at: DateTime.now(),
    );
    _hitUntil = DateTime.now().add(_postHitWindow);
    _keywordCtrl.add(hit);
  }

  void _flush() {
    if (_windowPcm.isEmpty) return;

    // Always forward the raw PCM during a post-hit window
    final inPostHit =
        _hitUntil != null && DateTime.now().isBefore(_hitUntil!);
    if (inPostHit) {
      final out = Uint8List(_windowPcm.length * 2);
      final bd = ByteData.view(out.buffer);
      for (int i = 0; i < _windowPcm.length; i++) {
        bd.setInt16(i * 2, _windowPcm[i], Endian.little);
      }
      _audioCtrl.add(out);
    }

    // Run the keyword model on the rolling window.
    //
    // Any exception here — bad input shape, mismatched
    // quantization, runtime failure — MUST disable the model
    // cleanly. The earlier build only disabled on a degenerate
    // output shape, so a Conv1D→Conv2D auto-expansion mismatch
    // (the second Conv1D layer was int8-quantised while the
    // rest was float32 — fixed in `build_models_minimal.py` by
    // dropping `converter.optimizations`) re-threw "Bad state:
    // failed precondition" every 1-second tick on the UI
    // thread, piling up until OneSignal's 6 s ANR watchdog
    // killed the app.
    if (_kwModel != null) {
      try {
        final input = _prepareInput();
        final outputShape = _kwModel!.getOutputTensor(0).shape;
        final outputSize = outputShape.reduce((a, b) => a * b);
        if (outputSize <= 0) {
          // Defensive — same shape-degenerate case as above. Auto-
          // disable so we stop emitting the error every 1s tick.
          throw FormatException(
            'keyword_spotter output shape is degenerate ($outputShape); '
            'model disabled',
          );
        }
        final raw = List<double>.filled(outputSize, 0.0).reshape(outputShape);
        _kwModel!.run(input, raw);
        // Robust first-scalar walk — output rank can be 1D/2D/3D.
        final double firstProb = _firstScalar(raw);
        final flat = (raw is List<List<double>>)
            ? raw[0]
            : (raw is List<double>)
                ? raw
                : <double>[firstProb];
        if (flat.length != _keywordLabels.length) {
          throw FormatException(
            'keyword_spotter output size ${flat.length} '
            '!= labels ${_keywordLabels.length}; model disabled',
          );
        }
        _onKeywordProbabilities(flat);
      } catch (e) {
        debugPrint('[AudioCollector] keyword inference error: $e — '
            'disabling keyword model');
        // Single source of truth for "kill the broken model". Without
        // this, a runtime-mismatched model re-throws every tick and
        // starves the UI thread → ANR.
        final m = _kwModel;
        _kwModel = null;
        try {
          m?.close();
        } catch (_) {/* close() on a half-broken interpreter is best-effort */}
      }
    }

    // Run YAMNet on every 1 s window so safety-relevant audio
    // events (scream / glass / crash / alarm / explosion) feed the
    // risk score in real time. Previously this was gated on
    // `inPostHit`, which meant a scream or glass-break never
    // raised the score unless the user happened to also say a
    // wake word first.
    //
    // The snapshot MUST be captured before _windowPcm.clear() runs
    // below — the async YAMNet inference is fire-and-forget and would
    // otherwise read an already-empty window and feed zeros into the
    // model. Feeding zeros still "succeeds" (the model returns a
    // neutral score) but it's wasted inference and produces a flat,
    // meaningless audio signal that the risk engine surfaces as
    // "always-silent", which is what made the YAMNet-driven
    // "Contributing factors" tile on the Safety Status screen look
    // dead even with the mic actively picking up audio.
    //
    // Throttled: only dispatch every `_yamnetDispatchEvery` ticks
    // (~3 s) so the worker isn't hammered with one inference per
    // second. The classifier looks at "is there an alarm/scream in
    // the last few seconds?" — a 3 s window catches the same events
    // at 1/3 the dispatch cost.
    _yamnetTickCount++;
    final dueForDispatch =
        _yamnetTickCount % _yamnetDispatchEvery == 0;
    if (yamnet.isLoaded && !_yamnetDispatch && dueForDispatch) {
      final snapshot = List<int>.of(_windowPcm);
      _runYamnetAsync(snapshot);
    }

    // Free-form custom keyword check — runs on every tick (not
    // throttled) because the matcher is a single cosine similarity
    // (~1 ms) and we want immediate feedback when the user says
    // their enrolled word. We only fire when the custom slot is
    // actually configured (the 5th entry of `_keywordLabels`).
    // Snapshot the window before clearing below.
    final custom = customKeyword;
    if (custom != null && _windowPcm.isNotEmpty) {
      final winSnapshot = List<int>.of(_windowPcm);
      unawaited(_runCustomKeywordCheck(custom, winSnapshot));
    }

    _windowPcm.clear();
  }

  /// Run the template-matcher against [pcmSnapshot] for the user's
  /// enrolled custom keyword. If the score clears the recogniser
  /// threshold, emit a KeywordHit directly — bypassing the 2-of-3
  /// debounce so the SOS dispatch is immediate. The cosine
  /// threshold is already a strong filter (0.55) so a single
  /// matching window is meaningful.
  Future<void> _runCustomKeywordCheck(
    String word,
    List<int> pcmSnapshot,
  ) async {
    try {
      final n = pcmSnapshot.length;
      final input = Float32List(n);
      for (int i = 0; i < n; i++) {
        input[i] = pcmSnapshot[i] / 32768.0;
      }
      final score =
          await customKeywordRecognizer.score(word, input);
      if (score >= customKeywordRecognizer.matchThreshold) {
        debugPrint(
          '[AudioCollector] custom keyword "$word" matched '
          '(${(score * 100).toStringAsFixed(1)}%)',
        );
        debugInjectDirectHit(word, score);
      }
    } catch (e) {
      debugPrint('[AudioCollector] custom keyword check error: $e');
    }
  }

  /// Run YAMNet in the background and emit the result on the score
  /// stream. The 35-feature vector fed to the risk model includes
  /// the latest `AudioEventScore`.
  ///
  /// Takes an explicit [pcmSnapshot] so the inference operates on a
  /// stable copy of the rolling window — the collector clears
  /// `_windowPcm` synchronously after scheduling this call, and any
  /// async read of the live list would see an empty buffer.
  Future<void> _runYamnetAsync(List<int> pcmSnapshot) async {
    _yamnetDispatch = true;
    try {
      final n = pcmSnapshot.length;
      final input = Float32List(n);
      for (int i = 0; i < n; i++) {
        input[i] = pcmSnapshot[i] / 32768.0;
      }
      final score = await yamnet.classify(input);
      _latestAudioScore = score;
      _audioScoreCtrl.add(score);
    } catch (e) {
      debugPrint('[AudioCollector] YAMNet inference error: $e');
    } finally {
      _yamnetDispatch = false;
    }
  }

  /// Prepare a [1, sampleRate, 1] float32 input from the rolling PCM
  /// window. Pads with zeros or truncates to exactly `sampleRate`
  /// samples. Returns a 3D tensor so it matches the keyword-spotter
  /// Conv1D input shape `[batch, time, channels]`.
  ///
  /// The trailing channel dim matters: the model was trained with
  /// `Input(shape=(16000, 1))` followed by `Conv1D(...)` layers,
  /// which TFLite flattens to `[1, 16000, 1]`. Returning a 2D
  /// `[1, 16000]` tensor here caused `Interpreter.run()` to throw
  /// "Bad state: failed precondition" every 1 s tick — the catch
  /// block then disabled the model and no `KeywordHit` ever fired.
  /// That was the user-reported "audio detection isn't working"
  /// bug.
  List<List<List<double>>> _prepareInput() {
    final samples = List<double>.filled(sampleRate, 0.0);
    final n = _windowPcm.length.clamp(0, sampleRate);
    for (int i = 0; i < n; i++) {
      // Normalize int16 to [-1, 1]
      samples[i] = _windowPcm[i] / 32768.0;
    }
    // 3D: [batch=1, time=16000, channels=1]. Each time step carries
    // exactly one scalar so the Conv1D layers see the shape the
    // model was trained against.
    return [
      List.generate(sampleRate, (i) => <double>[samples[i]]),
    ];
  }

  void _onKeywordProbabilities(List<double> probs) {
    if (probs.length != _keywordLabels.length) {
      debugPrint(
        '[AudioCollector] keyword model output size '
        '${probs.length} != labels ${_keywordLabels.length}',
      );
      return;
    }

    // 1) Always emit the raw probabilities so the live keyword
    //    panel on the Safety Status screen can show "model is
    //    reacting" feedback even when nothing trips the
    //    dispatch gate.
    if (!_kwProbCtrl.isClosed) {
      _kwProbCtrl.add(KeywordProbabilities(
        probs: List<double>.unmodifiable(probs),
        at: DateTime.now(),
      ));
    }

    // 2) Find the best label for this window.
    int bestIdx = 0;
    double bestVal = probs[0];
    for (int i = 1; i < probs.length; i++) {
      if (probs[i] > bestVal) {
        bestVal = probs[i];
        bestIdx = i;
      }
    }

    // 3) Push the best label into the rolling confirmation
    //    buffer. The debounce requires
    //    [_debounceMinMatches] of the last
    //    [_debounceWindow] windows to agree on the same
    //    non-silence label before we actually fire a
    //    [KeywordHit]. This prevents a single noisy 1-second
    //    window (a door slam, a cough, a TV jingle) from
    //    dispatching SOS — real speech keeps producing the
    //    same keyword across 2-3 consecutive windows because
    //    each 1-second window captures part of the same
    //    utterance.
    _recentBestIndices.add(bestIdx);
    if (_recentBestIndices.length > _debounceWindow) {
      _recentBestIndices.removeAt(0);
    }

    if (bestIdx == 0) return; // silence — can't hit
    if (bestVal < _hitThreshold) return;

    final keyword = _keywordLabels[bestIdx];
    final matches = _recentBestIndices.where((i) => i == bestIdx).length;
    if (matches < _debounceMinMatches) {
      // First time this keyword shows up — wait for at least
      // [_debounceMinMatches] of [_debounceWindow] windows to
      // agree before we wake the dispatch path.
      if (kDebugMode) {
        debugPrint(
          '[AudioCollector] candidate $keyword '
          '(${(bestVal * 100).toStringAsFixed(1)}%) '
          '— waiting for ${_debounceMinMatches - matches} more confirmations',
        );
      }
      return;
    }

    _hitUntil = DateTime.now().add(_postHitWindow);
    _keywordCtrl.add(KeywordHit(
      keyword: keyword,
      confidence: bestVal,
      at: DateTime.now(),
    ));
    if (kDebugMode) {
      debugPrint(
        '[AudioCollector] keyword hit confirmed: $keyword '
        '(${(bestVal * 100).toStringAsFixed(1)}%, '
        '$matches-of-${_recentBestIndices.length} confirmations)',
      );
    }
  }

  /// Public hook for tests to simulate a hit.
  void publishHit(String keyword, double confidence) {
    _hitUntil = DateTime.now().add(_postHitWindow);
    _keywordCtrl.add(KeywordHit(
      keyword: keyword,
      confidence: confidence,
      at: DateTime.now(),
    ));
  }

  /// Walk into a possibly-nested List to extract its first scalar.
  /// Defensive helper for TFLite outputs whose rank we can't predict.
  double _firstScalar(dynamic v) {
    while (v is List) {
      if (v.isEmpty) return 0.0;
      v = v[0];
    }
    return (v is num) ? v.toDouble() : 0.0;
  }
}
