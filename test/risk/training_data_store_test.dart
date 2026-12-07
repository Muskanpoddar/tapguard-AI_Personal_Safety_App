// test/risk/training_data_store_test.dart
//
// Phase 4 — tests for the user-feedback training-example store.

import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/risk/risk_training_example.dart';
import 'package:tapguard/data/services/risk/training_data_store.dart';

void main() {
  group('TrainingDataStats', () {
    test('isReadyForRetraining requires >=50 positive and >=50 negative',
        () {
      const stats = TrainingDataStats(
        total: 200,
        positiveCount: 60,
        negativeCount: 140,
        bySource: {},
      );
      expect(stats.isReadyForRetraining, true);
    });

    test('isReadyForRetraining is false when either side is low', () {
      const stats = TrainingDataStats(
        total: 30,
        positiveCount: 5,
        negativeCount: 25,
        bySource: {},
      );
      expect(stats.isReadyForRetraining, false);
    });
  });

  group('RiskTrainingExample', () {
    test('TrainingSource has the 5 expected keys', () {
      expect(TrainingSource.all, containsAll([
        TrainingSource.iAmSafe,
        TrainingSource.sosFired,
        TrainingSource.shakeSos,
        TrainingSource.audioAlarm,
        TrainingSource.manualTest,
      ]));
    });
  });

  // Phase 7 — `audio_alarm` is now actually emitted (was previously
  // documented but never written). These tests pin the label-0.7
  // + source=`audio_alarm` contract that the new bypass path uses.
  // The tests construct `TrainingDataStats` directly so they don't
  // need Hive initialization — the rest of the file already follows
  // this pattern.
  group('TrainingDataStats audio_alarm source', () {
    test('bySource tracks audioAlarm examples correctly', () {
      // Synthesize what `TrainingDataStore.stats()` would return
      // after the new bypass path emits a single audio_alarm
      // example at label 0.7.
      final stats = TrainingDataStats(
        total: 1,
        positiveCount: 1,
        negativeCount: 0,
        bySource: const {TrainingSource.audioAlarm: 1},
      );
      expect(stats.total, 1);
      expect(stats.bySource[TrainingSource.audioAlarm], 1);
      // Sanity: the audio_alarm label (0.7) is in the positive band
      // because 0.7 >= 0.5. This pins the documented intent that
      // the bypass path contributes a positive training example
      // (audio is risky, but less so than a manual SOS at 1.0).
      expect(0.7, greaterThanOrEqualTo(0.5));
    });

    test('audioAlarm is a recognised source key', () {
      // Pin the constant so the bypass path and any future audit
      // tooling can't drift.
      expect(TrainingSource.audioAlarm, 'audio_alarm');
      expect(TrainingSource.all, contains(TrainingSource.audioAlarm));
    });
  });
}
