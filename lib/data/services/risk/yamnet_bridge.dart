// lib/data/services/risk/yamnet_bridge.dart
//
// Audio safety-event score container — the value type returned by
// YAMNet inference.
//
// Phase 4 history: this file originally shipped a `YamnetBridge`
// class that ran the YAMNet TFLite model synchronously on the UI
// isolate. That single inference call (3.8 MB MobileNet on 15600
// samples) cost ~80-200 ms of UI-thread time per call, which is
// what caused the user-reported app hang when voice detection was
// enabled.
//
// The model-loading and inference logic now lives in a long-lived
// background isolate at
// [yamnet_worker.dart](lib/data/services/risk/yamnet_worker.dart)
// (`YamnetWorker`). The `AudioEventScore` value type stays here
// because it's a plain immutable class — moving it would just
// churn the existing call sites in
// [feature_extractor.dart](lib/data/services/risk/feature_extractor.dart),
// [risk_detection_service.dart](lib/data/services/risk_detection_service.dart),
// and [feature_extractor_phase4_test.dart](test/risk/feature_extractor_phase4_test.dart)
// for no benefit.

/// Aggregated safety-relevant audio scores produced by YAMNet.
class AudioEventScore {
  /// Probability that an aggressive verbal signal was detected
  /// (scream, shout, cry, scream, …).
  final double verbalAggression;

  /// Probability that glass breaking was detected.
  final double glassBreaking;

  /// Probability that a vehicle impact/crash sound was detected.
  final double vehicleImpact;

  /// Probability that a gunshot / explosion was detected.
  final double explosion;

  /// Probability that an alarm / siren was detected.
  final double alarm;

  /// Best raw YAMNet class probability.
  final double topClassScore;

  /// Name of the top YAMNet class.
  final String topClassName;

  const AudioEventScore({
    required this.verbalAggression,
    required this.glassBreaking,
    required this.vehicleImpact,
    required this.explosion,
    required this.alarm,
    required this.topClassScore,
    required this.topClassName,
  });

  /// Neutral score — used when the model isn't available.
  static const AudioEventScore neutral = AudioEventScore(
    verbalAggression: 0,
    glassBreaking: 0,
    vehicleImpact: 0,
    explosion: 0,
    alarm: 0,
    topClassScore: 0,
    topClassName: '',
  );

  /// The single highest-priority concern. The decision engine uses
  /// this as a binary "is there an audio alarm right now?" flag.
  double get maxConcern {
    final c = [
      verbalAggression,
      glassBreaking,
      vehicleImpact,
      explosion,
      alarm,
    ];
    var m = 0.0;
    for (final v in c) {
      if (v > m) m = v;
    }
    return m;
  }
}
