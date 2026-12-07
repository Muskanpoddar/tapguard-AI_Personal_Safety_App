// lib/providers/scheduled_checkin_provider.dart
//
// Riverpod exposure for the Safety Timer Scheduled Check-in opt-in
// toggle.
//
// Mirrors fall_detection_provider.dart's pattern: a NotifierProvider
// that owns the bool + persists via RiskDetectionService. The
// screen reads this to render the toggle; the privacy screen
// writes it via the setter below.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/services/risk_detection_service.dart';

class ScheduledCheckInEnabledController extends Notifier<bool> {
  @override
  bool build() {
    // Hydrate from SharedPreferences on first build. The
    // RiskDetectionService.get is sync (it's a getter that reads
    // the in-memory cache initialised at startup); main.dart
    // also primes that cache via `initialize()` so this is a
    // constant-time lookup. Default to true (on) if hydration
    // somehow returns null.
    return RiskDetectionService().scheduledCheckInEnabled;
  }

  Future<void> set(bool value) async {
    state = value;
    await RiskDetectionService().setScheduledCheckInEnabled(value);
  }
}

final scheduledCheckInEnabledProvider =
    NotifierProvider<ScheduledCheckInEnabledController, bool>(
  ScheduledCheckInEnabledController.new,
);
