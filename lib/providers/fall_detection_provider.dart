// lib/providers/fall_detection_provider.dart
//
// Riverpod exposure for the Tier 2 Fall Detection pipeline.
//
// Two providers:
//
//  • [fallEventStreamProvider] — broadcasts the latest
//    [FallEvent] from [RiskDetectionService.fallEventStream]. UI
//    layers (MainScreen, background listeners) watch this and push
//    the existing Walk-Active screen in "fall mode" on a confirmed
//    event.
//
//  • [fallDetectionEnabledProvider] — wraps the opt-in state and
//    exposes a setter that round-trips through SharedPreferences
//    via [RiskDetectionService.setFallDetectionEnabled].

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/services/risk/fall_detector.dart';
import '../data/services/risk_detection_service.dart';

/// Stream of FallEvents from the risk service. Confirmed events
/// drive the post-fall countdown screen; impact-only events are
/// exposed for diagnostics and the factors map of RiskResult.
final fallEventStreamProvider = StreamProvider<FallEvent>((ref) {
  final svc = RiskDetectionService();
  return svc.fallEventStream;
});

/// Opt-in state for the privacy toggle. Defaults to false so
/// consent is explicit (mirrors voice-trigger + discreet-triggers).
/// The screen reads this to render the toggle; the privacy screen
/// writes it via the setter below.
class FallDetectionEnabledController extends Notifier<bool> {
  @override
  bool build() {
    // Defer hydration to a microtask so the build() return type
    // stays sync — SharedPreferences is async.
    Future<void>.microtask(_hydrate);
    return false;
  }

  Future<void> _hydrate() async {
    final prefs = await RiskDetectionService().loadPreferences();
    if (!kHydrationLatch.contains(prefs['fallDetectionEnabled'])) {
      kHydrationLatch.add(prefs['fallDetectionEnabled'] as bool?);
      state = prefs['fallDetectionEnabled'] == true;
    }
  }

  Future<void> set(bool value) async {
    state = value;
    await RiskDetectionService().setFallDetectionEnabled(value);
  }
}

/// Tiny latch so the asynchronous hydrate runs at most once per
/// container lifetime. Without it, re-building this provider in
/// rapid succession (e.g. on tab switches) would race on state.
final Set<bool?> kHydrationLatch = <bool?>{};

final fallDetectionEnabledProvider =
    NotifierProvider<FallDetectionEnabledController, bool>(
  FallDetectionEnabledController.new,
);
