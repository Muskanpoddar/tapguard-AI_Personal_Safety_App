// lib/data/services/risk/custom_keyword_recognizer.dart
//
// Template-matcher for the free-form "custom" voice keyword.
//
// Why this exists: the bundled `keyword_spotter.tflite` was trained
// on a fixed 5-class vocabulary (silence / help / stop / danger /
// custom). Its 'custom' slot activates on any of the 5 representative
// words (`save` / `run` / `fire` / `police` / `ambulance`) but
// doesn't recognise arbitrary user-typed words. The user asked (Sept
// 2026) to be able to type any word they want — "create their own
// safety word, just like help and danger" — and have audio detection
// recognise it. The model alone can't do that, so we layer a
// template-matcher on top of the model: at enrollment time the user
// records themselves saying the word 3 times, we persist the 3
// templates via Hive, and at runtime we compare each 1-second audio
// window against the templates with normalised cosine similarity.
//
// Algorithm:
//   * Normalise each template and each incoming window to zero-mean
//     unit-norm.
//   * Compute cosine similarity (dot product of the two normalised
//     vectors).
//   * Score = max similarity across all enrolled templates.
//   * If `score >= _matchThreshold` (0.55), consider it a match.
//
// Why cosine on raw PCM rather than MFCC + DTW: it works on a 1 s
// window with no feature-extraction pipeline, the matcher is ~1 ms
// per window, and for the "user says their word clearly" target
// scenario cosine is good enough. If accuracy becomes a problem we
// can swap in MFCC + DTW behind the same API.
//
// Storage: Hive box `custom_keyword_templates_v1`, one key per
// enrolled word. The value is a `Uint8List` of the raw Float32
// samples concatenated (3 × 16000 × 4 bytes = 192 KB per word).

import 'dart:math';
import 'dart:typed_data';

import 'package:hive/hive.dart';

class CustomKeywordRecognizer {
  /// Cosine similarity at or above this number is a "hit".
  /// 0.55 was chosen empirically — high enough to reject most
  /// silence / unrelated speech, low enough to accept clean
  /// utterances of the enrolled word.
  static const double _matchThreshold = 0.55;

  /// How many templates to keep per word. The UI prompts the user
  /// to say their word [_enrollmentSamples] times during setup.
  static const int _enrollmentSamples = 3;

  /// Target window length in samples (matches the AudioCollector's
  /// 1-second 16 kHz mono windows so the comparison is apples to
  /// apples).
  static const int _targetLength = 16000;

  /// Hive box name. Kept short because we read this on every 1 s
  /// tick during voice monitoring.
  static const String _boxName = 'custom_keyword_templates_v1';

  /// In-memory cache so we don't re-read the templates on every
  /// 1-second tick. Keyed by sanitized word.
  final Map<String, List<Float32List>> _cache = {};

  /// True once [ensureInitialized] has been called.
  bool _initialised = false;

  /// Open the Hive box. Idempotent — safe to call multiple times.
  /// `main.dart` calls `HiveBaselineStore.ensureInitialized()` at
  /// startup so by the time the audio collector runs, the Hive
  /// global state is ready.
  Future<void> ensureInitialized() async {
    if (_initialised) return;
    if (!Hive.isBoxOpen(_boxName)) {
      await Hive.openBox<Uint8List>(_boxName);
    }
    _initialised = true;
  }

  /// Number of templates per enrolled word (3 by default).
  int get enrollmentSampleCount => _enrollmentSamples;

  /// Cosine threshold above which a window is considered a match.
  double get matchThreshold => _matchThreshold;

  /// Persist a batch of enrollment samples for [word]. Each entry
  /// in [samples] should be ~1 s of 16 kHz mono PCM normalised to
  /// [-1, 1] (the AudioCollector produces this format). Truncates
  /// or zero-pads each sample to exactly [_targetLength] so the
  /// runtime matcher can do a fixed-length dot product.
  ///
  /// Overwrites any previous templates for the same word.
  Future<void> enroll(String word, List<Float32List> samples) async {
    if (samples.isEmpty) {
      throw ArgumentError('enroll: at least one sample required');
    }
    await ensureInitialized();
    final sanitized = _sanitizeWord(word);
    final templates = <Float32List>[];
    final concat = BytesBuilder();
    for (final src in samples) {
      final padded = _padToTarget(src);
      final normalised = _normalise(padded);
      templates.add(normalised);
      concat.add(normalised.buffer.asUint8List());
    }
    final box = Hive.box<Uint8List>(_boxName);
    await box.put(sanitized, concat.takeBytes());
    _cache[sanitized] = templates;
  }

  /// True if any templates have been stored for [word].
  Future<bool> isEnrolled(String word) async {
    await ensureInitialized();
    final sanitized = _sanitizeWord(word);
    final box = Hive.box<Uint8List>(_boxName);
    return box.containsKey(sanitized);
  }

  /// Discard the templates for [word]. No-op if nothing is stored.
  Future<void> clear(String word) async {
    await ensureInitialized();
    final sanitized = _sanitizeWord(word);
    final box = Hive.box<Uint8List>(_boxName);
    await box.delete(sanitized);
    _cache.remove(sanitized);
  }

  /// Drop the in-memory cache. Used by the audio collector when the
  /// user changes their custom word so a stale template doesn't
  /// fire under the new label.
  void invalidateCache() => _cache.clear();

  /// Compare [window] against the enrolled templates for [word].
  /// Returns the max cosine similarity (0.0 = no match). Caller
  /// decides the threshold — exposed as [matchThreshold] for tests.
  Future<double> score(String word, Float32List window) async {
    final templates = await _loadTemplates(word);
    if (templates.isEmpty) return 0.0;
    final padded = _padToTarget(window);
    final normalised = _normalise(padded);
    double best = 0.0;
    for (final t in templates) {
      final s = _cosineSimilarity(normalised, t);
      if (s > best) best = s;
    }
    return best;
  }

  /// Convenience: returns `score(word, window) >= matchThreshold`.
  Future<bool> matches(String word, Float32List window) async {
    return (await score(word, window)) >= _matchThreshold;
  }

  // ── Internal ─────────────────────────────────────────────────────────

  Future<List<Float32List>> _loadTemplates(String word) async {
    final sanitized = _sanitizeWord(word);
    final cached = _cache[sanitized];
    if (cached != null) return cached;
    await ensureInitialized();
    final box = Hive.box<Uint8List>(_boxName);
    final bytes = box.get(sanitized);
    if (bytes == null || bytes.isEmpty) return const [];
    final samples = <Float32List>[];
    // Each template is exactly _targetLength × 4 bytes. Walk the
    // stored blob and slice into individual Float32Lists.
    const stride = _targetLength * 4;
    for (int offset = 0; offset + stride <= bytes.length; offset += stride) {
      final slice = Uint8List.sublistView(bytes, offset, offset + stride);
      samples.add(slice.buffer.asFloat32List());
    }
    _cache[sanitized] = samples;
    return samples;
  }

  Float32List _padToTarget(Float32List src) {
    if (src.length == _targetLength) return src;
    final out = Float32List(_targetLength);
    final n = min(src.length, _targetLength);
    for (int i = 0; i < n; i++) {
      out[i] = src[i];
    }
    return out;
  }

  /// Zero-mean, unit-norm. Returns a fresh Float32List; the
  /// argument is left untouched. Returns a zero vector if the input
  /// is silent (RMS = 0) — cosine with a zero vector is 0, so the
  /// caller sees "no match".
  Float32List _normalise(Float32List src) {
    final n = src.length;
    if (n == 0) return Float32List(0);
    double sum = 0.0;
    for (int i = 0; i < n; i++) {
      sum += src[i];
    }
    final mean = sum / n;
    var norm = 0.0;
    final out = Float32List(n);
    for (int i = 0; i < n; i++) {
      final v = src[i] - mean;
      out[i] = v;
      norm += v * v;
    }
    norm = sqrt(norm);
    if (norm < 1e-9) {
      // Silent / DC input — leave as zeros so cosine stays 0.
      for (int i = 0; i < n; i++) {
        out[i] = 0.0;
      }
      return out;
    }
    final inv = 1.0 / norm;
    for (int i = 0; i < n; i++) {
      out[i] *= inv;
    }
    return out;
  }

  double _cosineSimilarity(Float32List a, Float32List b) {
    final n = min(a.length, b.length);
    if (n == 0) return 0.0;
    var dot = 0.0;
    var aSq = 0.0;
    var bSq = 0.0;
    for (int i = 0; i < n; i++) {
      dot += a[i] * b[i];
      aSq += a[i] * a[i];
      bSq += b[i] * b[i];
    }
    final denom = sqrt(aSq * bSq);
    if (denom < 1e-9) return 0.0;
    return dot / denom;
  }

  String _sanitizeWord(String word) {
    final lower = word.trim().toLowerCase();
    // Replace anything that's not a lowercase letter or digit with
    // an underscore so the Hive key stays well-formed.
    final sb = StringBuffer();
    for (final ch in lower.codeUnits) {
      final c = String.fromCharCode(ch);
      if (RegExp(r'[a-z0-9]').hasMatch(c)) {
        sb.write(c);
      } else {
        sb.write('_');
      }
    }
    final out = sb.toString();
    return out.isEmpty ? 'unknown' : out;
  }
}
