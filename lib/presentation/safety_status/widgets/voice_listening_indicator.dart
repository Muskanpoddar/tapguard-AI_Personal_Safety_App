// lib/presentation/safety_status/widgets/voice_listening_indicator.dart
//
// Phase 7 — A small pulsing red pill rendered in the Safety Status
// AppBar whenever the user has opted in to voice trigger. It makes
// the always-on microphone visible to the user so the consent
// decision is never ambiguous — if the pill is on the screen, the
// app is actively listening for the distress keywords.
//
// The widget is purely presentational. Whether it should be visible
// is decided by the parent screen (it reads
// `RiskDetectionService.voiceTriggerEnabled`).

import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_strings.dart';

class VoiceListeningIndicator extends StatefulWidget {
  const VoiceListeningIndicator({super.key});

  @override
  State<VoiceListeningIndicator> createState() =>
      _VoiceListeningIndicatorState();
}

class _VoiceListeningIndicatorState extends State<VoiceListeningIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _glow;

  @override
  void initState() {
    super.initState();
    // ~1.1 s reverse cycle so the pulse feels "alive" without
    // over-animating the AppBar — slightly slower than a typical
    // "recording" pulse to read as a steady ambient heartbeat.
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _glow = CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut)
        .drive(Tween(begin: 0.0, end: 1.0));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.sos.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(50),
        border: Border.all(
          color: AppColors.sos.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedBuilder(
            animation: _glow,
            builder: (_, _) {
              return Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.sos,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.sos.withValues(alpha: 0.4 + _glow.value * 0.6),
                      blurRadius: 4 + _glow.value * 8,
                      spreadRadius: _glow.value * 2,
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(width: 6),
          const Text(
            AppStrings.voiceListening,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 9,
              fontWeight: FontWeight.w800,
              color: AppColors.sos,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ),
    );
  }
}
