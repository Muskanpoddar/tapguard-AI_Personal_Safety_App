// lib/presentation/safety_status/widgets/live_keyword_scores_widget.dart
//
// Phase 7 — Live keyword probability readout for the Safety Status
// screen. Subscribes to [RiskDetectionService.keywordProbabilitiesStream]
// and renders the latest per-window softmax as three coloured bars
// (help / stop / danger) plus a "listening" pulse when the stream is
// active. Lets the user see the model reacting in real time even when
// no [KeywordHit] has crossed the 2-of-3 debounce gate yet.
//
// Why this widget exists: when voice trigger is enabled, the
// "LISTENING" pill in the AppBar shows the mic is open but says
// nothing about what the model is hearing. Without this readout a
// user saying "help" sees nothing happen on screen until SOS fires,
// and a single misheard window looks identical to silence. The
// bars make the model's behaviour visible in real time so the
// user can confirm the pipeline is live.

import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../data/services/risk/audio_collector.dart';
import '../../../data/services/risk_detection_service.dart';

class LiveKeywordScoresWidget extends StatefulWidget {
  final RiskDetectionService risk;
  const LiveKeywordScoresWidget({super.key, required this.risk});

  @override
  State<LiveKeywordScoresWidget> createState() =>
      _LiveKeywordScoresWidgetState();
}

class _LiveKeywordScoresWidgetState extends State<LiveKeywordScoresWidget>
    with SingleTickerProviderStateMixin {
  StreamSubscription<KeywordProbabilities>? _sub;
  KeywordProbabilities? _latest;

  // Highlight the bars briefly whenever a new window arrives —
  // gives the readout a "live" feel even when scores barely move.
  late final AnimationController _flashCtrl;
  late final Animation<double> _flash;

  @override
  void initState() {
    super.initState();
    _flashCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _flash = CurvedAnimation(parent: _flashCtrl, curve: Curves.easeOut);
    _sub = widget.risk.keywordProbabilitiesStream.listen((p) {
      if (!mounted) return;
      setState(() {
        _latest = p;
      });
      _flashCtrl.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _flashCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _latest;
    final hasData = p != null;
    // Render a fixed order so the bars don't shuffle around as the
    // model's argmax changes. The 4th bar is the user's chosen
    // custom keyword — its label comes from `risk.customKeyword`
    // so the readout stays in sync with whatever the user picked
    // in Privacy & Permissions.
    final customKeyword = widget.risk.customKeyword;
    final entries = <(String, Color)>[
      ('help', const Color(0xFFEF4444)),
      ('stop', const Color(0xFFF59E0B)),
      ('danger', const Color(0xFF7C3AED)),
      (customKeyword, const Color(0xFF0EA5E9)),
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: AppColors.sos.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.graphic_eq_rounded,
                  color: AppColors.sos,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              const Text(
                'Live keyword scores',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const Spacer(),
              AnimatedBuilder(
                animation: _flash,
                builder: (_, _) => Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: hasData
                        ? Color.lerp(
                            AppColors.success.withValues(alpha: 0.4),
                            AppColors.success,
                            _flash.value,
                          )
                        : Colors.grey.shade400,
                    boxShadow: hasData
                        ? [
                            BoxShadow(
                              color: AppColors.success.withValues(
                                alpha: 0.3 + _flash.value * 0.5,
                              ),
                              blurRadius: 4 + _flash.value * 4,
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                hasData ? 'live' : 'waiting…',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: hasData
                      ? AppColors.success
                      : Colors.grey.shade500,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final e in entries) ...[
            _KeywordBar(
              label: e.$1,
              color: e.$2,
              value: hasData ? _lookup(p, e.$1) : 0.0,
              isTop: hasData
                  && _argmaxLabel(p, entries.map((x) => x.$1).toList()) == e.$1,
            ),
            const SizedBox(height: 6),
          ],
          if (!hasData)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Speak a keyword — bars update every second.',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 11,
                  color: Colors.grey.shade500,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Look up the probability for a label using the model's active
  /// keyword ordering. Silence is always index 0; the rest follow
  /// the AudioCollector's current `_keywordLabels` list, which the
  /// widget reads via `risk.audio.activeKeywords`.
  double _lookup(KeywordProbabilities p, String label) {
    if (label == 'silence') {
      return p.probs.isNotEmpty ? p.probs[0] : 0.0;
    }
    final labels = widget.risk.audio.activeKeywords;
    final idx = labels.indexOf(label);
    if (idx < 0) return 0.0;
    // activeKeywords excludes 'silence' — index `idx` in that list
    // corresponds to index `idx + 1` in the model's full output
    // (which always has silence at slot 0).
    final modelIdx = idx + 1;
    return modelIdx < p.probs.length ? p.probs[modelIdx] : 0.0;
  }

  /// The label with the highest probability in the current window.
  /// Returns 'silence' when nothing is set. Walks the model's full
  /// softmax in the same order as the AudioCollector uses, so the
  /// "top" highlight matches the dispatch label exactly.
  String _argmaxLabel(KeywordProbabilities p, List<String> candidates) {
    if (p.probs.isEmpty) return 'silence';
    int idx = 0;
    double best = p.probs[0];
    for (int i = 1; i < p.probs.length; i++) {
      if (p.probs[i] > best) {
        best = p.probs[i];
        idx = i;
      }
    }
    if (idx == 0) return 'silence';
    if (idx - 1 < candidates.length) return candidates[idx - 1];
    return 'silence';
  }
}

class _KeywordBar extends StatelessWidget {
  final String label;
  final Color color;
  final double value;
  final bool isTop;

  const _KeywordBar({
    required this.label,
    required this.color,
    required this.value,
    required this.isTop,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 11.5,
              fontWeight: isTop ? FontWeight.w800 : FontWeight.w500,
              color: isTop ? color : Colors.grey.shade700,
            ),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: value.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: color.withValues(alpha: 0.10),
              valueColor: AlwaysStoppedAnimation<Color>(
                color.withValues(alpha: isTop ? 1.0 : 0.7),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 36,
          child: Text(
            '${(value * 100).toStringAsFixed(0)}%',
            textAlign: TextAlign.end,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 10.5,
              fontWeight: isTop ? FontWeight.w800 : FontWeight.w500,
              color: isTop ? color : Colors.grey.shade500,
            ),
          ),
        ),
      ],
    );
  }
}
