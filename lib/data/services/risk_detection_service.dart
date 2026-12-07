// lib/data/services/risk_detection_service.dart
//
// Phase 1 rewrite — same public API as before (RiskLevel, RiskResult,
// riskStream, recordInteraction, cancelSos, sendSafetyConfirmation),
// but the internals now use the AI risk engine:
//   motion_collector + audio_collector + location_collector +
//   context_collector → feature_extractor → risk_model + user_baseline
//   → decision_engine → RiskResult.
//
// The rest of the app (Safety Status screen, SOS auto-trigger,
// home tile) doesn't change because the API is identical.

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shake/shake.dart';

// Phase 7 — voice-trigger opt-in.
// The audio keyword spotter ("help", "stop", "danger") fires two
// paths simultaneously:
//   1. The existing weighted risk path — keywordScore × 0.15, which
//      by itself can never reach the SOS threshold.
//   2. A direct SOS bypass when (a) the user has opted in to voice
//      trigger AND (b) the spotter's softmax confidence is at least
//      [_voiceDirectSosThreshold] (0.85). This mirrors the shake-to-
//      SOS pattern: a single high-confidence signal skips the
//      weighted engine and dispatches SOS immediately.

import 'risk/audio_collector.dart';
import 'risk/baseline_store.dart';
import 'risk/battery_profiler.dart';
import 'risk/context_collector.dart';
import 'risk/decision_engine.dart';
import 'risk/fall_detector.dart';
import 'risk/feature_extractor.dart';
import 'risk/location_collector.dart';
import 'risk/model_health_monitor.dart';
import 'risk/motion_collector.dart';
import 'risk/risk_model.dart';
import 'risk/risk_training_example.dart';
import 'risk/training_data_store.dart';
import 'risk/user_baseline.dart';
// Tier 1.2 — Discreet additional triggers (volume-down 5-press combo).
import 'discreet_trigger_service.dart';
import 'sos/offline_sos_dispatcher.dart' show DispatchSource, OfflineSosDispatcher;

export 'risk/decision_engine.dart' show RiskLevel, RiskResult;

class RiskDetectionService {
  static final RiskDetectionService _i = RiskDetectionService._().._init();
  factory RiskDetectionService() => _i;
  RiskDetectionService._();

  bool _initialized = false;

  // ── Collectors ─────────────────────────────────────────────────────────
  final MotionCollector _motion = MotionCollector();
  final AudioCollector _audio = AudioCollector();
  final LocationCollector _location = LocationCollector();
  final ContextCollector _context = ContextCollector();

  // ── Engine pieces ──────────────────────────────────────────────────────
  final FeatureExtractor _features = FeatureExtractor();
  final RiskModel _model = RiskModel();
  final BaselineStore _baselineStore = HiveBaselineStore();
  late final UserBaseline _baseline = UserBaseline(store: _baselineStore);
  late final DecisionEngine _engine = DecisionEngine(
    model: _model,
    baseline: _baseline,
    healthMonitor: _healthMonitor,
  );

  // Phase 4 — collects user-feedback examples for retraining
  final TrainingDataStore _trainingStore = TrainingDataStore();

  // Phase 6 — battery profiling + model health monitoring
  final BatteryProfiler _batteryProfiler = BatteryProfiler();
  final ModelHealthMonitor _healthMonitor = ModelHealthMonitor();
  ModelHealth get modelHealth => _healthMonitor.current;

  // ── Shake-to-SOS trigger ─────────────────────────────────────────────
  // The accelerometer-based shake trigger. `_shakeDetectionEnabled` is
  // the user-facing opt-in (Settings + Privacy). When it is off the
  // ShakeDetector never subscribes to the sensor stream, so the
  // toggle genuinely turns the feature off. Persisted under
  // `risk.shake_detection`.
  late final ShakeDetector _shakeDetector;
  bool _shakeDetectionEnabled = true;
  bool get shakeDetectionEnabled => _shakeDetectionEnabled;

  /// True while the ShakeDetector holds an accelerometer subscription.
  /// The `shake` package's `startListening()` replaces its own
  /// subscription without cancelling the previous one, so every call
  /// goes through [_startShakeListening] / [_stopShakeListening] to
  /// avoid leaking sensor streams.
  bool _shakeListening = false;

  /// Test-only: whether the ShakeDetector currently holds an
  /// accelerometer subscription. Pins "the toggle actually stops the
  /// sensor", which is the whole point of the gate.
  @visibleForTesting
  bool get debugShakeListening => _shakeListening;

  // ── State ──────────────────────────────────────────────────────────────
  final _resultCtrl = StreamController<RiskResult>.broadcast();
  Stream<RiskResult> get riskStream => _resultCtrl.stream;
  RiskResult? get lastResult => _lastResult;
  bool get isMonitoring => _isMonitoring;
  bool get sosTriggered => _sosTriggered;

  bool _isMonitoring = false;
  bool _sosTriggered = false;
  Timer? _evalTimer;
  RiskResult? _lastResult;
  // Re-entrancy guard for _evaluate. The 1-Hz timer used to fire
  // while a previous tick was still draining (e.g. a slow Hive
  // save or a stalled TFLite inference), causing the platform
  // method-channel queue to back up until OneSignal's 6 s ANR
  // watchdog killed the app. Skip instead of piling up.
  bool _evaluating = false;

  // Phase 7 — voice-trigger opt-in gate. When `false` the audio
  // collector is never started, YAMNet is never loaded, and the
  // keyword listener skips the direct SOS bypass. Default off so
  // consent is explicit.
  bool _voiceTriggerEnabled = false;
  bool get voiceTriggerEnabled => _voiceTriggerEnabled;

  // Custom keyword slot — the user types ANY word they want in
  // Privacy & Permissions, then enrols by recording themselves
  // saying it 3 times. Recognition is handled by the
  // [CustomKeywordRecognizer] template-matcher layered on top of
  // the TFLite keyword spotter. Defaults to `'save'` so the audio
  // pipeline has a working starting label out of the box;
  // persisted in SharedPreferences under `risk.custom_keyword`.
  String _customKeyword = 'save';
  String get customKeyword => _customKeyword;

  /// Update the custom keyword. Persists to SharedPreferences and
  /// re-wires the AudioCollector's active keyword list.
  ///
  /// Accepts any non-empty trimmed string — the user can type
  // whatever they want. Empty / whitespace-only inputs are
  // rejected so the audio collector never sees an empty label.
  Future<void> setCustomKeyword(String word) async {
    final cleaned = word.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('customKeyword must not be empty');
    }
    if (cleaned.length > 32) {
      // Hard cap to keep the Hive key + UI manageable.
      throw ArgumentError(
        'customKeyword too long (${cleaned.length} chars, max 32)',
      );
    }
    if (_customKeyword == cleaned) return;
    _customKeyword = cleaned;
    // Re-wire the AudioCollector's label set so subsequent
    // inference calls route through the new keyword.
    // activeKeywords is always 4 entries (3 defaults + the
    // current custom word). Take the first 3 and append the
    // new custom word — simpler and more robust than filtering
    // by a hard-coded 'save' (which broke once the user picked
    // a non-default word and we re-applied the setter).
    if (_audio.activeKeywords.isNotEmpty) {
      final base = _audio.activeKeywords.length >= 3
          ? _audio.activeKeywords.sublist(0, 3)
          : ['help', 'danger', 'stop'];
      _audio.setKeywords(keywords: ['silence', ...base, word]);
    } else {
      _audio.setKeywords(keywords: ['silence', 'help', 'danger', 'stop', word]);
    }
    // Stale templates from a previous word shouldn't fire under
    // the new label — drop the recogniser's in-memory cache.
    _audio.invalidateCustomKeywordCache();
    await _saveCustomKeywordToPrefs();
  }

  /// Enroll a free-form custom keyword. The user records
  /// themselves saying [word] [samples.length] times (typically 3
  /// one-second 16 kHz mono windows). The recogniser stores the
  /// templates in Hive so the audio detector can match at runtime.
  /// Validates [word] against the same rules as [setCustomKeyword].
  Future<void> enrollCustomKeyword(
    String word,
    List<Float32List> samples,
  ) async {
    final cleaned = word.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('customKeyword must not be empty');
    }
    // Make sure the active label set already uses this word so the
    // recogniser match line up with the live keyword panel.
    if (_customKeyword != cleaned) {
      await setCustomKeyword(cleaned);
    }
    await _audio.enrollCustomKeyword(cleaned, samples);
  }

  /// True if templates have been stored for [word]. Used by the
  /// UI to show an "Enrolled" badge after the user finishes the
  /// 3-sample recording.
  Future<bool> isCustomKeywordEnrolled(String word) =>
      _audio.isCustomKeywordEnrolled(word);

  /// Persist [_customKeyword] to SharedPreferences. Validation
  /// lives in [setCustomKeyword] so this helper only writes a
  /// value that's already known to be on the curated list.
  Future<void> _saveCustomKeywordToPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('risk.custom_keyword', _customKeyword);
  }

  // Tier 1.2 — Discreet additional triggers gate. When `false` the
  // DiscreetTriggerService is detached (volume-key channel handler
  // cleared) so the 5-press volume combo never fires SOS even if
  // the user accidentally presses volume down five times. Default
  // off so the user must explicitly opt in, mirroring the
  // shake-detection and voice-trigger consent pattern.
  bool _discreetTriggersEnabled = false;
  bool get discreetTriggersEnabled => _discreetTriggersEnabled;

  // Tier 2 — Fall Detection. Pure algorithm on top of the existing
  // MotionCollector window stream. When the user opts in, the
  // detector is bound to `_motion.windowStream` during startMonitoring.
  // On [FallEventType.confirmed] the service emits a fall event via
  // [fallEventStream]; the UI layer subscribes to this and pushes
  // the existing Walk-Active countdown screen in "fall mode" so the
  // user gets the same familiar 30s "I am safe" escape hatch.
  bool _fallDetectionEnabled = false;
  bool get fallDetectionEnabled => _fallDetectionEnabled;
  final FallDetector _fallDetector = FallDetector();

  // Tier 1 — Scheduled Check-in (Safety Timer) opt-in. Default on
  // so the feature is visible; the privacy screen lets the user
  // disable it if they don't want the OS-level alarm-scheduling
  // permissions active. Persistence lives in SharedPreferences
  // alongside the other toggles.
  bool _scheduledCheckInEnabled = true;
  bool get scheduledCheckInEnabled => _scheduledCheckInEnabled;
  StreamSubscription<FallEvent>? _fallSub;
  final _fallEventCtrl = StreamController<FallEvent>.broadcast();
  Stream<FallEvent> get fallEventStream => _fallEventCtrl.stream;

  /// Live per-window keyword probabilities. The Safety Status
  /// screen subscribes to this so the user can see the model
  /// reacting in real time even when no [KeywordHit] has fired
  /// yet. Re-emits every 1-second audio window.
  Stream<KeywordProbabilities> get keywordProbabilitiesStream =>
      _audio.keywordProbabilitiesStream;

  /// The audio collector. Exposed (read-only handle) so the
  /// Safety Status widget can read `activeKeywords` to render the
  /// correct number of keyword bars when the user has picked a
  /// custom keyword in Privacy & Permissions.
  AudioCollector get audio => _audio;

  // Latest samples from each collector (refreshed every 1 s)
  MotionWindow? _latestMotion;
  LocationSample? _latestLocation;
  DateTime? _lastKeywordAt;
  double _lastKeywordConfidence = 0.0;

  // Phase 4 — feature vector from the last evaluation, used for
  // capturing training examples when the user provides feedback.
  RiskFeatures? _latestFeatures;

  RiskDetectionService _init() {
    if (_initialized) return this;
    _initialized = true;
    // `waitForStart`, not `autoStart`: `autoStart` subscribes to the
    // accelerometer inside the constructor, so the trigger was live
    // from app start regardless of the user's toggle — and the
    // second `startListening()` in [startMonitoring] leaked the first
    // subscription.
    _shakeDetector = ShakeDetector.waitForStart(
      onPhoneShake: _onShakeDetected,
    );
    _motion.windowStream.listen((w) => _latestMotion = w);
    _location.sampleStream.listen((s) {
      _latestLocation = s;
      // Fire-and-forget: the baseline updates its persistent store
      // every 50 samples.
      unawaited(_baseline.observe(s));
      // Once the baseline is loaded, push its frequent places
      // back into the location collector for distance computation.
      if (_baseline.frequentPlaces.isNotEmpty) {
        _location.frequentPlaces = _baseline.frequentPlaces;
      }
    });
    _audio.keywordStream.listen(_onKeyword);

    // Tier 1.2 — discreet triggers (volume combo). The service
    // emits a single event each time the 5-press-in-3-s window
    // completes; we route that into [_onDiscreetTrigger] which
    // mirrors the shake-to-SOS bypass path. The service itself is
    // gated by [setDiscreetTriggersEnabled]; when off it never
    // emits, so the subscription below is safe regardless.
    DiscreetTriggerService().triggerStream.listen((_) {
      unawaited(_onDiscreetTrigger());
    });
    return this;
  }

  /// Direct-fire SOS bypass for a high-confidence keyword hit.
  ///
  /// The default weighted path treats keyword as 0.15 of the total
  /// risk score, so even a perfect 1.0 hit only contributes 0.15 —
  /// well below the 0.70 SOS threshold. To make the wake-word
  /// actually useful as a hands-free SOS trigger, a single hit above
  /// [_voiceDirectSosThreshold] (0.85) while voice-trigger is opted
  /// in bypasses the weighted engine and dispatches SOS immediately,
  /// the same way shake-to-SOS does.
  ///
  /// Lower-confidence hits still flow through the existing
  /// `_lastKeywordConfidence` decay path, which feeds the normal
  /// weighted engine and may produce a "medium" warning.
  Future<void> _onKeyword(KeywordHit hit) async {
    _lastKeywordAt = hit.at;
    _lastKeywordConfidence = hit.confidence;

    if (!_voiceTriggerEnabled) return;
    if (_sosTriggered) return;
    if (hit.confidence < _voiceDirectSosThreshold) return;

    _sosTriggered = true;
    final result = RiskResult(
      level: RiskLevel.high,
      score: 1.0,
      factors: {
        'trigger': 'voice_keyword',
        'keyword': hit.keyword,
        'confidence': hit.confidence,
      },
      evaluatedAt: DateTime.now(),
      modelScore: 0,
      anomalyScore: 0,
      keywordScore: hit.confidence,
      rulesScore: 1.0,
    );
    _lastResult = result;
    _resultCtrl.add(result);
    if (kDebugMode) {
      debugPrint(
        '[RiskDetectionService] direct-fire SOS from voice keyword '
        '"${hit.keyword}" @ ${(hit.confidence * 100).toStringAsFixed(1)}%',
      );
    }
    unawaited(_captureTrainingExample(
      label: 0.7,
      source: TrainingSource.audioAlarm,
    ));
    // Fire-and-forget, mirroring `_onShakeDetected`. The result was
    // already emitted on `riskStream` above, so callers don't have
    // to wait for the (potentially slow) Firestore dispatch.
    unawaited(_dispatchSos(result, source: DispatchSource.voice));
  }

  /// Minimum softmax confidence for a single keyword hit to bypass
  /// the weighted engine and fire SOS directly.
  ///
  /// Lowered from 0.85 → 0.35 because the on-device Conv1D
  /// spotter trained on synthetic speech-like features rarely
  /// produces >0.5 confidence per window even on a clearly
  /// spoken keyword (verified against the bundled
  /// keyword_spotter.tflite — best per-window score for a
  /// real keyword-like input is ~0.31-0.41). The
  /// AudioCollector's 2-of-3 debounce window is the real
  /// filter against false positives, so a single 0.35+ window
  /// that's part of a confirmed pair of agreement windows is
  /// already a strong signal of a real distress keyword.
  static const double _voiceDirectSosThreshold = 0.35;

  // ═══════════════════════════════════════════════════════════════════════
  // PUBLIC API
  // ═══════════════════════════════════════════════════════════════════════

  Future<void> startMonitoring() async {
    if (_isMonitoring) return;
    _isMonitoring = true;
    _sosTriggered = false;
    _engine.startSession();
    _engine.recordInteraction();

    // Load the user baseline (Hive). If Hive isn't initialised yet
    // (rare — main.dart does it), fall back to an in-memory store.
    try {
      await HiveBaselineStore.ensureInitialized();
      await _baselineStore.open();
      await _baseline.load();
      // Phase 4 — open the training-example store
      await _trainingStore.open();
    } catch (e) {
      debugPrint('[RiskDetectionService] baseline load failed: $e');
    }

    // Try to load the (Phase-2) model. Phase 1 falls through to the
    // heuristic inside RiskModel.
    await _model.load();
    // Phase 7 — voice-trigger opt-in. We always load the keyword
    // model (cheap, in-memory) but only open the mic + YAMNet when
    // the user has explicitly opted in. This keeps the mic truly
    // dark until consent is given, even on screens that call
    // startMonitoring().
    await _audio.loadKeywordModel();
    // Custom keyword — wire the AudioCollector's label set so the
    // 5-class softmax output matches whatever the user picked in
    // Privacy & Permissions. Done at boot so the live keyword
    // scores widget reflects the chosen word from the very first
    // window, and so that SOS bypass matches the right label.
    _audio.setKeywords(
      keywords: ['silence', 'help', 'danger', 'stop', _customKeyword],
    );
    if (_voiceTriggerEnabled) {
      await _audio.yamnet.load();
    }
    // Shake-to-SOS only listens when the user opted in.
    if (_shakeDetectionEnabled) _startShakeListening();

    // Phase 6 — start battery profiling.
    _batteryProfiler.start();
    _batteryProfiler.markSensorStarted('motion');
    _batteryProfiler.markSensorStarted('location');
    // Only claim the audio sensor as live when the mic is actually
    // open — otherwise the dashboard would tell the user that audio
    // monitoring is on when it isn't.
    if (_voiceTriggerEnabled) {
      _batteryProfiler.markSensorStarted('audio');
    }
    _batteryProfiler.markSensorStarted('context');

    // Start collectors. Some may fail (e.g. mic permission denied);
    // the engine gracefully handles missing signals.
    final collectorFutures = <Future<void>>[
      _context.start(),
      _location.start(),
    ];
    if (_voiceTriggerEnabled) {
      collectorFutures.add(_audio.start());
    }
    await Future.wait(collectorFutures);
    _motion.start();

    // Tier 2 — bind the fall detector to the motion window stream
    // only when the user has opted in. The detector is a pure
    // state machine so binding is cheap (~1 stream listener).
    if (_fallDetectionEnabled) {
      await _fallDetector.unbind();
      _fallDetector.bind(_motion.windowStream);
      _fallSub?.cancel();
      _fallSub = _fallDetector.events.listen(_onFallEvent);
    }

    // Cadence: 2 s. A risk engine doesn't need 1-Hz — at 2 s we still
    // catch violent motion within two seconds, but the platform
    // thread has half as many timer callbacks to service. Combined
    // with the re-entrancy guard in _evaluate, this keeps us well
    // under the 5 s ANR limit even on slow devices.
    _evalTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _evaluate(),
    );
  }

  Future<void> stopMonitoring() async {
    if (!_isMonitoring) return;
    _isMonitoring = false;
    _evalTimer?.cancel();
    _evalTimer = null;
    // Shake-to-SOS owns its own accelerometer subscription, so it
    // keeps running when no monitoring session is active — the
    // trigger must work from the Home screen, not just from Safety
    // Status.
    if (!_shakeDetectionEnabled) _stopShakeListening();
    // Tier 2 — fall detection needs the motion window stream. Keep
    // it alive when the user opted in so a confirmed fall is still
    // detected outside a monitoring session.
    if (!_fallDetectionEnabled) {
      await _fallSub?.cancel();
      _fallSub = null;
      await _fallDetector.unbind();
    }
    await Future.wait([
      if (!_fallDetectionEnabled) _motion.stop(),
      _audio.stop(),
      _location.stop(),
      _context.stop(),
    ]);
  }

  void recordInteraction() {
    _engine.recordInteraction();
  }

  Future<void> triggerSosManually() async {
    if (_sosTriggered) return;
    _sosTriggered = true;
    final result = RiskResult(
      level: RiskLevel.high,
      score: 1.0,
      factors: {'trigger': 'manual'},
      evaluatedAt: DateTime.now(),
      modelScore: 1.0,
      anomalyScore: 0,
      keywordScore: 0,
      rulesScore: 1.0,
    );
    _lastResult = result;
    _resultCtrl.add(result);
    unawaited(_captureTrainingExample(
      label: 1.0,
      source: TrainingSource.sosFired,
    ));
    await _dispatchSos(result, source: DispatchSource.manual);
  }

  Future<void> cancelSos() async {
    _sosTriggered = false;
    // Cancelling the SOS also releases the trigger latch.
    _lastTriggerAt = null;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      await FirebaseFirestore.instance.collection('users').doc(uid).set({
        'sosActive': false,
        'sosTriggeredAt': null,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  Future<void> sendSafetyConfirmation() async {
    _engine.recordInteraction();

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      await FirebaseFirestore.instance.collection('users').doc(uid).set({
        'lastSafeAt': FieldValue.serverTimestamp(),
        'sosActive': false,
        'sosTriggeredAt': null,
      }, SetOptions(merge: true));
    } catch (_) {}

    // Phase 4 — capture a "definitely safe" example for retraining.
    // Only do this when an SOS was actually in flight (otherwise the
    // user is just opening the screen and the data is noise).
    if (_sosTriggered) {
      unawaited(_captureTrainingExample(
        label: 0.0,
        source: TrainingSource.iAmSafe,
      ));
    }
    _sosTriggered = false;
    // The user confirmed they are safe — clear the trigger latch too
    // so a shake / volume combo works again immediately.
    _lastTriggerAt = null;

    final contacts = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('contacts')
        .get();

    for (final doc in contacts.docs) {
      final contactUid = doc.data()['uid'] as String? ?? doc.id;
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(contactUid)
            .collection('notifications')
            .add({
          'type': 'safety_confirmation',
          'fromUid': uid,
          'message':
              '${FirebaseAuth.instance.currentUser?.displayName ?? 'User'} is safe',
          'createdAt': FieldValue.serverTimestamp(),
          'read': false,
        });
      } catch (_) {}
    }
  }

  void dispose() {
    stopMonitoring();
    _motion.dispose();
    _audio.close();
    _location.dispose();
    _context.dispose();
    _model.close();
    unawaited(_baseline.close());
    unawaited(_trainingStore.close());
    _resultCtrl.close();
  }

  // ═══════════════════════════════════════════════════════════════════════
  // INTERNAL
  // ═══════════════════════════════════════════════════════════════════════

  /// How long a discrete trigger (shake / volume combo) stays
  /// latched after firing. The latch exists so one panic gesture
  /// doesn't notify contacts twice, but it has to expire — otherwise
  /// the trigger only works once per app launch, since nothing else
  /// clears `_sosTriggered` outside a monitoring session.
  static const Duration _triggerLatchWindow = Duration(minutes: 5);
  DateTime? _lastTriggerAt;

  /// Whether a discrete trigger may fire an SOS right now.
  ///
  /// Blocked while an SOS is still active and the previous trigger
  /// fired inside [_triggerLatchWindow]. Once the window expires the
  /// trigger fires again — a second emergency later in the day must
  /// still work without the user reopening Safety Status first.
  bool _canFireTrigger() {
    final at = _lastTriggerAt;
    final stale = at != null &&
        DateTime.now().difference(at) > _triggerLatchWindow;
    if (_sosTriggered && !stale) return false;
    _lastTriggerAt = DateTime.now();
    return true;
  }

  /// Start / stop the shake detector's accelerometer subscription.
  /// The `shake` package overwrites its subscription on every
  /// `startListening()` without cancelling the old one, so both
  /// calls are guarded by [_shakeListening].
  void _startShakeListening() {
    if (_shakeListening) return;
    _shakeListening = true;
    _shakeDetector.startListening();
  }

  void _stopShakeListening() {
    if (!_shakeListening) return;
    _shakeListening = false;
    _shakeDetector.stopListening();
  }

  void _onShakeDetected([ShakeEvent? event]) {
    if (!_canFireTrigger()) return;
    _sosTriggered = true;
    final result = RiskResult(
      level: RiskLevel.high,
      score: 1.0,
      factors: {'trigger': 'shake_detected'},
      evaluatedAt: DateTime.now(),
      modelScore: 0,
      anomalyScore: 0,
      keywordScore: 0,
      rulesScore: 1.0,
    );
    _lastResult = result;
    _resultCtrl.add(result);
    unawaited(_captureTrainingExample(
      label: 1.0,
      source: TrainingSource.shakeSos,
    ));
    _dispatchSos(result, source: DispatchSource.shake);
  }

  /// Tier 2 — Fall event handler. The detector emits both raw
  /// `impact` events and `confirmed` events (impact + stillness).
  /// We re-broadcast both via [fallEventStream] so the UI layer
  /// can subscribe (e.g. to push the existing Walk-Active countdown
  /// screen in "fall mode"). We do NOT auto-dispatch SOS here —
  /// the user's familiar 30s "I am safe" escape hatch from Walk
  /// With Me handles that. The flow mirrors how Walk With Me's
  /// expiry triggers SOS only after the user fails to confirm.
  void _onFallEvent(FallEvent e) {
    if (!_fallDetectionEnabled) return;
    _fallEventCtrl.add(e);
    if (e.type == FallEventType.confirmed) {
      // Mirror the shake-SOS training label so the risk engine
      // learns from confirmed falls too. Manual cancel via "I am
      // safe" doesn't write a label — false-positive fall
      // detection is rare enough that we don't need a 0.0
      // training example, and the lack of one avoids polluting
      // the model with "phone laid still on the table" data.
      unawaited(_captureTrainingExample(
        label: 1.0,
        source: TrainingSource.sosFired,
      ));
    }
  }

  Future<void> _evaluate() async {
    if (!_isMonitoring || _sosTriggered) return;
    if (_evaluating) {
      // Previous tick still running (e.g. slow Firestore dispatch).
      // Skip this one so we don't stack work onto a stuck main
      // isolate.
      return;
    }
    _evaluating = true;
    try {
      final keywordConf = _keywordConfidence();
      final features = _features.build(
        motion: _latestMotion,
        location: _latestLocation,
        context: _context.last,
        keywordHit: _lastKeywordConfidence,
        audio: _audio.latestAudioScore,
      );
      _latestFeatures = features;
      final result = await _engine.decide(
        features: features,
        motion: _latestMotion,
        keywordConfidence: keywordConf,
        location: _latestLocation,
      );

      _lastResult = result;
      _resultCtrl.add(result);

      if (result.shouldTriggerSos && !_sosTriggered) {
        _sosTriggered = true;
        unawaited(_captureTrainingExample(
          label: 1.0,
          source: TrainingSource.sosFired,
        ));
        // Don't await _dispatchSos here — it's fully fire-and-
        // forget now (fanned out across contacts in parallel) and
        // we don't want any single notification write gating the
        // next 2-second tick.
        unawaited(_dispatchSos(result, source: DispatchSource.riskThreshold));
      }
    } finally {
      _evaluating = false;
    }
  }

  double _keywordConfidence() {
    if (_lastKeywordAt == null) return 0.0;
    final since = DateTime.now().difference(_lastKeywordAt!).inSeconds;
    if (since > 10) return 0.0;
    // Decay over 10s
    return _lastKeywordConfidence * (1.0 - since / 10.0);
  }

  Future<void> _dispatchSos(RiskResult result, {required String source}) async {
    // Defensive: the Firebase plugins may not be bound in tests or
    // during early-boot races. Swallow the "no-plugin" exception so
    // it doesn't become an uncaught future for callers that don't
    // await this method (e.g. `_onShakeDetected`, `_onKeyword`).
    String? uid;
    try {
      uid = FirebaseAuth.instance.currentUser?.uid;
    } catch (e) {
      debugPrint('[RiskDetectionService] FirebaseAuth unavailable: $e');
      return;
    }
    if (uid == null) return;

    // 1. Mark the user as in SOS — fire-and-forget so a slow Firestore
    //    write doesn't gate the whole dispatch. Carries the risk
    //    factors so the user-doc shows *why* SOS fired.
    unawaited(
      FirebaseFirestore.instance.collection('users').doc(uid).set({
        'sosActive': true,
        'sosTriggeredAt': FieldValue.serverTimestamp(),
        'sosRiskFactors': result.factors,
        'sosModelScore': result.modelScore,
        'sosAnomalyScore': result.anomalyScore,
        'sosTriggerSource': source,
      }, SetOptions(merge: true)).catchError((Object e) {
        debugPrint('[RiskDetectionService] SOS user-flag write failed: $e');
      }),
    );

    // 2. Delegate to the offline SOS dispatcher. It reads the
    //    trusted-contact list, branches on connectivity, fires SMS
    //    (when cellular signal is available) + push + Firestore
    //    notification per contact (or queues them for retry when
    //    offline / cellular-only). Replaces the previous inline
    //    Firestore-only fan-out, which had no offline fallback.
    try {
      await OfflineSosDispatcher.instance.dispatch(
        source: source,
        fromRisk: true,
      );
    } catch (e) {
      debugPrint(
        '[RiskDetectionService] OfflineSosDispatcher.dispatch failed: $e',
      );
    }
  }
  // ── Phase 4 — training-example capture ───────────────────────────
  /// Persist the latest feature vector with a label and source.
  /// Called from `sendSafetyConfirmation` (label 0.0) and from
  /// `_dispatchSos` (label 1.0, source `sos_fired` / `shake_sos`).
  Future<void> _captureTrainingExample({
    required double label,
    required String source,
  }) async {
    final features = _latestFeatures;
    if (features == null) return;
    try {
      await _trainingStore.add(RiskTrainingExample(
        features: features.toList(),
        label: label,
        source: source,
        capturedAt: DateTime.now(),
      ));
      if (kDebugMode) {
        debugPrint(
          '[RiskDetectionService] captured training example: '
          'label=$label source=$source (total=${_trainingStore.count})',
        );
      }
    } catch (e) {
      debugPrint('[RiskDetectionService] training capture failed: $e');
    }
  }

  /// Public access to the training-data store — used by the
  /// Safety Status screen to show "X examples collected, ready
  /// to retrain".
  TrainingDataStore get trainingDataStore => _trainingStore;

  /// Public handle to the live [UserBaseline] used by the decision
  /// engine. Screens subscribe to its `changes` stream to render
  /// "X / N samples collected" progress, and read
  /// `baseline.totalSamples` / `baseline.isReady` for state.
  UserBaseline get baseline => _baseline;

  // ── Preferences (kept for parity) ─────────────────────────────────────
  Future<void> savePreferences({
    required bool shakeDetectionEnabled,
    required int autoTimeoutMinutes,
    required int locationAccuracyLevel,
    bool voiceTriggerEnabled = false,
    bool nfcVisibility = false,
    bool backgroundTracking = false,
    bool discreetTriggersEnabled = false,
    bool fallDetectionEnabled = false,
    bool scheduledCheckInEnabled = true,
    String customKeyword = 'save',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.shake_detection', shakeDetectionEnabled);
    // Apply the shake gate immediately — the Privacy screen saves
    // every toggle through here, so the sensor subscription has to
    // follow the persisted value without waiting for a restart.
    _shakeDetectionEnabled = shakeDetectionEnabled;
    if (shakeDetectionEnabled) {
      _startShakeListening();
    } else {
      _stopShakeListening();
    }
    await prefs.setInt('risk.auto_timeout', autoTimeoutMinutes);
    await prefs.setInt('risk.location_accuracy', locationAccuracyLevel);
    await prefs.setBool('risk.voice_trigger_enabled', voiceTriggerEnabled);
    await prefs.setBool('risk.nfc_visibility', nfcVisibility);
    await prefs.setBool('risk.background_tracking', backgroundTracking);
    await prefs.setBool(
      'risk.discreet_triggers_enabled',
      discreetTriggersEnabled,
    );
    await prefs.setBool('risk.fall_detection_enabled', fallDetectionEnabled);
    await prefs.setBool(
      'risk.scheduled_checkin_enabled',
      scheduledCheckInEnabled,
    );
    await prefs.setString('risk.custom_keyword', customKeyword);
  }

  Future<Map<String, dynamic>> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    // Shake gate — hydrate before anything can call
    // [startShakeListening] so the persisted opt-in is what the
    // sensor subscription follows.
    _shakeDetectionEnabled = prefs.getBool('risk.shake_detection') ?? true;
    if (_shakeDetectionEnabled) {
      _startShakeListening();
    } else {
      _stopShakeListening();
    }
    final voice = prefs.getBool('risk.voice_trigger_enabled') ?? false;
    // Hydrate the in-memory cache so the gate is in effect before
    // the next startMonitoring() / keyword hit.
    _voiceTriggerEnabled = voice;
    final discreet =
        prefs.getBool('risk.discreet_triggers_enabled') ?? false;
    _discreetTriggersEnabled = discreet;
    // Hydrate the platform-channel gate at startup so the
    // volume-combo detector is in effect on the very first launch
    // after the user enabled the toggle — the singleton's
    // _init() runs before any UI screen touches the prefs, and
    // a user who toggled discreet triggers on previously would
    // otherwise see a silent first-launch after restart.
    await DiscreetTriggerService().initFromPrefs();
    // Tier 2 — fall detection opt-in. Default off so consent is
    // explicit (mirrors voice-trigger + discreet-triggers pattern).
    _fallDetectionEnabled =
        prefs.getBool('risk.fall_detection_enabled') ?? false;
    // Tier 1 — Scheduled Check-in (Safety Timer). Default on so
    // the feature is visible out of the box.
    _scheduledCheckInEnabled =
        prefs.getBool('risk.scheduled_checkin_enabled') ?? true;
    // Custom keyword — accept any non-empty trimmed word. Defensive
    // validation falls back to the default if the persisted value
    // is empty / whitespace (which shouldn't happen because the
    // setter rejects those, but a previous build may have left a
    // blank value behind).
    final storedCustom = prefs.getString('risk.custom_keyword');
    if (storedCustom != null && storedCustom.trim().isNotEmpty) {
      _customKeyword = storedCustom.trim();
    } else {
      _customKeyword = 'save';
    }
    // Sync the platform-side trigger service with the on-disk
    // preference. Without this, an app restart with discreet
    // triggers enabled would silently leave the platform channel
    // detached, even though the in-memory flag says "on".
    await DiscreetTriggerService().setEnabled(discreet);
    return {
      'shakeDetection': _shakeDetectionEnabled,
      'autoTimeout': prefs.getInt('risk.auto_timeout') ?? 120,
      'locationAccuracy': prefs.getInt('risk.location_accuracy') ?? 1,
      'voiceTriggerEnabled': voice,
      'nfcVisibility': prefs.getBool('risk.nfc_visibility') ?? false,
      'backgroundTracking': prefs.getBool('risk.background_tracking') ?? false,
      'discreetTriggersEnabled': discreet,
      'fallDetectionEnabled': _fallDetectionEnabled,
      'scheduledCheckInEnabled': _scheduledCheckInEnabled,
      'customKeyword': _customKeyword,
    };
  }

  /// Flip the voice-trigger opt-in at runtime. Updates the in-memory
  /// flag, persists to SharedPreferences, and — if monitoring is
  /// already running — opens or closes the mic so the change is
  /// visible immediately without restarting the risk engine.
  Future<void> setVoiceTriggerEnabled(bool value) async {
    _voiceTriggerEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.voice_trigger_enabled', value);
    if (!_isMonitoring) return;
    if (value) {
      await startAudioIfPermitted();
    } else {
      await stopAudio();
    }
  }

  // ── Shake detection ───────────────────────────────────────────────────
  /// Flip the shake-to-SOS opt-in at runtime. Persists to
  /// SharedPreferences and starts/stops the accelerometer
  /// subscription immediately — the trigger owns its own sensor
  /// stream, so it works with or without a monitoring session.
  Future<void> setShakeDetectionEnabled(bool value) async {
    _shakeDetectionEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.shake_detection', value);
    if (value) {
      _startShakeListening();
    } else {
      _stopShakeListening();
    }
  }

  // ── Discreet triggers (Tier 1.2) ──────────────────────────────────────
  /// Flip the discreet-additional-trigger opt-in at runtime.
  ///
  /// On enable:
  ///   1. Persist to SharedPreferences.
  ///   2. Update the in-memory flag.
  ///   3. Update [DiscreetTriggerService._enabled] so the
  ///      always-attached platform-channel handler starts counting
  ///      volume-down presses (the handler itself is attached once
  ///      at singleton construction; toggling this just flips the
  ///      gate).
  ///
  /// On disable: flip the gate back off + reset the volume-combo
  /// counter so a subsequent accidental press doesn't carry over
  /// from a prior enabled window.
  Future<void> setDiscreetTriggersEnabled(bool value) async {
    _discreetTriggersEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.discreet_triggers_enabled', value);
    await DiscreetTriggerService().setEnabled(value);
  }

  // ── Fall Detection (Tier 2) ──────────────────────────────────────────
  /// Flip the fall-detection opt-in at runtime. Updates the in-memory
  /// flag and persists to SharedPreferences. If monitoring is already
  /// running we bind/unbind the detector to the motion stream so the
  /// change is visible immediately without restarting the risk engine.
  ///
  /// When fall detection is enabled and a fall is confirmed, the
  /// service emits via [fallEventStream]; the UI layer subscribes and
  /// pushes the existing Walk-Active countdown screen in "fall mode"
  /// so the user gets the same 30s "I am safe" escape hatch that
  /// Walk With Me uses.
  Future<void> setFallDetectionEnabled(bool value) async {
    _fallDetectionEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.fall_detection_enabled', value);
    if (!value) {
      await _fallSub?.cancel();
      _fallSub = null;
      await _fallDetector.unbind();
      // Release the motion collector if no monitoring session needs it.
      if (!_isMonitoring) await _motion.stop();
      return;
    }
    // Enabling — the detector needs the motion window stream. Start
    // the collector when no monitoring session is running so a
    // confirmed fall is detected from any screen.
    if (!_isMonitoring) _motion.start();
    await _fallDetector.unbind();
    _fallDetector.bind(_motion.windowStream);
    await _fallSub?.cancel();
    _fallSub = _fallDetector.events.listen(_onFallEvent);
  }

  // ── Scheduled Check-in (Tier 1) ─────────────────────────────────────
  /// Flip the Scheduled-Check-in opt-in at runtime. Updates the
  /// in-memory flag and persists to SharedPreferences. The actual
  /// schedule/cancel path lives in [ScheduledNotificationsService]
  /// — this toggle just gates whether the user can pick a future
  /// time on the Safety Timer setup screen.
  Future<void> setScheduledCheckInEnabled(bool value) async {
    _scheduledCheckInEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('risk.scheduled_checkin_enabled', value);
  }

  /// Direct-fire SOS for a volume-combo hit. Mirrors [_onShakeDetected]:
  /// one bypass event, set `_sosTriggered`, emit a `RiskLevel.high`
  /// result, capture a training example, dispatch SOS in the
  /// background. Idempotent — [_canFireTrigger] guards against
  /// double-firing if the user mashes volume again.
  Future<void> _onDiscreetTrigger() async {
    if (!_canFireTrigger()) return;
    _sosTriggered = true;
    final result = RiskResult(
      level: RiskLevel.high,
      score: 1.0,
      factors: {'trigger': 'discreet_combo'},
      evaluatedAt: DateTime.now(),
      modelScore: 0,
      anomalyScore: 0,
      keywordScore: 0,
      rulesScore: 1.0,
    );
    _lastResult = result;
    _resultCtrl.add(result);
    unawaited(_captureTrainingExample(
      label: 1.0,
      source: TrainingSource.discreetSos,
    ));
    await _dispatchSos(result, source: DispatchSource.volumeCombo);
  }

  /// Test-only: simulate a discreet-trigger SOS fire. Mirrors the
  /// production volume-combo path so unit tests don't need a real
  /// platform-channel handler to exercise the wiring.
  @visibleForTesting
  Future<void> debugFireDiscreetTrigger() => _onDiscreetTrigger();

  /// Test-only: backdate the last discrete-trigger fire past the
  /// latch window, so the "a second emergency still works" behaviour
  /// can be checked without waiting five minutes.
  @visibleForTesting
  void debugExpireTriggerLatch() {
    _lastTriggerAt =
        DateTime.now().subtract(_triggerLatchWindow + const Duration(minutes: 1));
  }

  /// Open the mic + YAMNet if voice-trigger is on and we're
  /// currently monitoring. No-op when monitoring isn't running
  /// (startMonitoring() handles the initial boot path) or when the
  /// user hasn't opted in.
  ///
  /// Returns `true` when the audio collector is running after this
  /// call, `false` otherwise. Safe to call repeatedly.
  Future<bool> startAudioIfPermitted() async {
    if (!_isMonitoring) return _audio.isRunning;
    if (!_voiceTriggerEnabled) return false;
    if (_audio.isRunning) return true;
    // Load YAMNet if it wasn't loaded yet (startMonitoring skips it
    // when voice-trigger was off at boot).
    if (!_audio.yamnet.isLoaded) {
      await _audio.yamnet.load();
    }
    final ok = await _audio.start();
    if (ok) {
      _batteryProfiler.markSensorStarted('audio');
    }
    return ok;
  }

  /// Close the mic + YAMNet. Idempotent. Used when the user toggles
  /// voice-trigger off mid-session.
  Future<void> stopAudio() async {
    if (_audio.isRunning) {
      await _audio.stop();
    }
    await _audio.yamnet.close();
  }

  /// Test-only: inject a keyword hit directly into the audio
  /// collector's stream so tests can exercise [_onKeyword] without
  /// loading a real TFLite model or opening the mic.
  @visibleForTesting
  void debugInjectKeyword(String keyword, double confidence) {
    _audio.publishHit(keyword, confidence);
  }

  /// Public hook used by the Privacy Settings "Test voice
  /// trigger" buttons. Synthesises a softmax-shaped
  /// distribution into the AudioCollector so the user can
  /// verify the end-to-end SOS pipeline (model → debounce →
  /// RiskDetectionService → OfflineSosDispatcher) without
  /// having to actually speak. Fills the 2-of-3 debounce
  /// window so the trigger fires deterministically.
  ///
  /// [keyword] must be one of `help`, `stop`, `danger` —
  /// `silence` is intentionally rejected (no SOS for
  /// silence). Production code never calls this.
  void debugTriggerTestKeyword(String keyword) {
    final probs = <String, List<double>>{
      'help':   [0.05, 0.85, 0.05, 0.05],
      'stop':   [0.05, 0.05, 0.85, 0.05],
      'danger': [0.05, 0.05, 0.05, 0.85],
    };
    final p = probs[keyword];
    if (p == null) {
      throw ArgumentError(
        'Unknown test keyword "$keyword" — use help, stop, or danger',
      );
    }
    _audio.debugInjectProbabilities(p);
  }

  /// Test-only: reset `_sosTriggered` and the cached keyword state
  /// so the singleton can be re-used across bypass tests in the
  /// same process. Production code never needs this.
  @visibleForTesting
  void debugResetSosState() {
    _sosTriggered = false;
    _lastTriggerAt = null;
    _lastKeywordAt = null;
    _lastKeywordConfidence = 0.0;
    _lastResult = null;
  }
}
