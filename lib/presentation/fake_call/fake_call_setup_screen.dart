// lib/presentation/fake_call/fake_call_setup_screen.dart
//
// Tier 1.3 — Fake Call setup.
//
// The user picks:
//   1. How long until the fake call fires (30 s / 1 min / 5 min).
//   2. Who is "calling" them (default: "Mom"). Anything non-empty
//      is accepted.
//
// On submit:
//   * Calls [FakeCallService.schedule] with the chosen delay +
//     caller name.
//   * Pops back to the previous screen so the user can put the
//     phone away and wait.
//
// If a call is already scheduled, the screen renders a "Cancel
// pending call" button alongside the schedule button. We do NOT
// push the user out of the screen — they may want to update the
// caller name or change the delay.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../data/services/fake_call_service.dart';

class FakeCallSetupScreen extends StatefulWidget {
  const FakeCallSetupScreen({super.key});

  @override
  State<FakeCallSetupScreen> createState() => _FakeCallSetupScreenState();
}

/// Unit selection for the custom-delay dialog. Multiplier is the
/// number of seconds one whole unit represents (1 for seconds, 60 for
/// minutes, 3600 for hours). `max` caps the input to keep the dialed
/// delay sane — the FakeCallSchedule path uses an in-memory Dart Timer
/// that has no real upper bound, but we don't want the user setting
/// "9999 hours" by mistake.
enum _DelayUnit {
  seconds(multiplier: 1, label: 'seconds', max: 86400),  // 1 day
  minutes(multiplier: 60, label: 'minutes', max: 1440),  // 24 hours
  hours(multiplier: 3600, label: 'hours', max: 24);

  const _DelayUnit({
    required this.multiplier,
    required this.label,
    required this.max,
  });

  final int multiplier;
  final String label;
  final int max;
}

class _FakeCallSetupScreenState extends State<FakeCallSetupScreen> {
  /// Quick-pick delays. The `null` delay at the end is the "Custom"
  /// entry — tapping it opens the custom-time dialog
  /// ([_pickCustomDelay]) which lets the user dial in any value from
  /// 1 second up to 24 hours, in seconds / minutes / hours.
  static final List<({String label, Duration? delay})> _presets = [
    (label: AppStrings.fakeCallDelay30s, delay: const Duration(seconds: 30)),
    (label: AppStrings.fakeCallDelay1m, delay: const Duration(minutes: 1)),
    (label: AppStrings.fakeCallDelay5m, delay: const Duration(minutes: 5)),
    (label: AppStrings.fakeCallDelayCustom, delay: null),
  ];

  Duration _delay = _presets.first.delay!;
  final TextEditingController _callerCtrl =
      TextEditingController(text: AppStrings.fakeCallDefaultCaller);

  /// Ticks once a second to refresh the "fires in 0:42" indicator
  /// when a call is already scheduled (e.g. user navigated here to
  /// cancel).
  Timer? _ticker;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _refreshFromService();
    // Tick only while there's a pending call. Started on demand.
  }

  void _refreshFromService() {
    final svc = FakeCallService();
    if (svc.isScheduled) {
      _remaining = svc.remaining;
      _callerCtrl.text = svc.currentConfig?.callerName ??
          AppStrings.fakeCallDefaultCaller;
      _startTicker();
    } else {
      _remaining = Duration.zero;
      _stopTicker();
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _remaining = FakeCallService().remaining);
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  /// Open a "Custom delay" dialog with a numeric input + a seconds /
  /// minutes / hours unit toggle. Returns the chosen [Duration] via
  /// `Navigator.pop`. Default value when the dialog opens: 5 seconds
  /// (matches the smallest preset we'd otherwise offer).
  Future<void> _pickCustomDelay() async {
    final valueCtrl = TextEditingController(text: '5');
    var unit = _DelayUnit.seconds;
    String? error;

    final picked = await showDialog<Duration>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final parsed = int.tryParse(valueCtrl.text);
          final previewText = parsed == null || parsed <= 0
              ? '—'
              : _formatDurationPreview(
                  Duration(seconds: parsed * unit.multiplier),
                );
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: const Text(
              'Custom call delay',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontWeight: FontWeight.w700,
              ),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: valueCtrl,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 16,
                  ),
                  decoration: InputDecoration(
                    labelText: 'How long until the fake call?',
                    hintText: '1 – ${unit.max}',
                    errorText: error,
                    helperText: previewText,
                  ),
                  onChanged: (_) => setLocal(() => error = null),
                ),
                const SizedBox(height: 16),
                SegmentedButton<_DelayUnit>(
                  segments: const [
                    ButtonSegment(
                      value: _DelayUnit.seconds,
                      label: Text('Sec'),
                    ),
                    ButtonSegment(
                      value: _DelayUnit.minutes,
                      label: Text('Min'),
                    ),
                    ButtonSegment(
                      value: _DelayUnit.hours,
                      label: Text('Hour'),
                    ),
                  ],
                  selected: {unit},
                  onSelectionChanged: (s) =>
                      setLocal(() => unit = s.first),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Cancel',
                  style: TextStyle(fontFamily: 'Poppins'),
                ),
              ),
              ElevatedButton(
                onPressed: () {
                  final v = int.tryParse(valueCtrl.text.trim());
                  if (v == null || v <= 0) {
                    setLocal(() =>
                        error = 'Enter a positive whole number');
                    return;
                  }
                  if (v > unit.max) {
                    setLocal(() => error =
                        'Max ${unit.max} ${unit.label} (${_formatDurationPreview(Duration(seconds: unit.max * unit.multiplier))})');
                    return;
                  }
                  Navigator.pop(
                    ctx,
                    Duration(seconds: v * unit.multiplier),
                  );
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text(
                  'Set',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (picked != null && mounted) {
      HapticFeedback.selectionClick();
      setState(() => _delay = picked);
    }
  }

  /// Human-friendly preview of the chosen delay for the dialog footer.
  /// Mirrors the existing `_schedule()` formatter so the user sees
  /// exactly what the SnackBar will say.
  String _formatDurationPreview(Duration d) {
    final t = d.inSeconds;
    if (t < 60) return '$t second${t == 1 ? '' : 's'}';
    if (t < 3600) {
      final m = t ~/ 60;
      final s = t % 60;
      return s == 0 ? '$m min' : '$m min $s s';
    }
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    return m == 0 ? '$h hr' : '$h hr $m min';
  }

  @override
  void dispose() {
    _stopTicker();
    _callerCtrl.dispose();
    super.dispose();
  }

  void _schedule() {
    HapticFeedback.mediumImpact();
    final name = _callerCtrl.text.trim().isEmpty
        ? AppStrings.fakeCallDefaultCaller
        : _callerCtrl.text.trim();
    FakeCallService().schedule(delay: _delay, callerName: name);
    setState(_refreshFromService);

    final mm = _delay.inMinutes;
    final ss = _delay.inSeconds.remainder(60);
    final pretty = mm > 0
        ? '$mm min${ss > 0 ? ' $ss s' : ''}'
        : '$ss seconds';

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.primary,
        duration: const Duration(seconds: 2),
        content: Text(
          '${AppStrings.fakeCallScheduled} — ${AppStrings.fakeCallIn} $pretty',
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    // Pop after a short delay so the user sees the confirmation.
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      Navigator.of(context).maybePop();
    });
  }

  void _cancelPending() {
    HapticFeedback.lightImpact();
    FakeCallService().cancel();
    setState(_refreshFromService);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.warning,
        content: Text(
          AppStrings.fakeCallCancel,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  String get _remainingLabel {
    if (_remaining == Duration.zero) return '';
    final mm = _remaining.inMinutes.remainder(60);
    final ss = _remaining.inSeconds.remainder(60);
    return 'Calls in ${mm.toString().padLeft(2, '0')}:'
        '${ss.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final pending = FakeCallService().isScheduled;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          AppStrings.fakeCall,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
            fontSize: 18,
          ),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          color: const Color(0xFF1A1A2E),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _intro(),
            const SizedBox(height: 20),
            _sectionLabel(AppStrings.fakeCallPickDelay),
            const SizedBox(height: 10),
            _delayPicker(),
            const SizedBox(height: 20),
            _sectionLabel(AppStrings.fakeCallPickCaller),
            const SizedBox(height: 8),
            _callerInput(),
            const SizedBox(height: 28),
            if (pending) _pendingBanner(),
            const SizedBox(height: 16),
            _scheduleButton(),
            if (pending) ...[
              const SizedBox(height: 10),
              _cancelButton(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _intro() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.primary.withValues(alpha: 0.18)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.call_rounded,
              color: AppColors.primary,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                AppStrings.fakeCallSub,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 12,
                  color: Color(0xFF1A1A2E),
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _sectionLabel(String label) => Text(
        label,
        style: const TextStyle(
          fontFamily: 'Poppins',
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1A1A2E),
          letterSpacing: 0.3,
        ),
      );

  Widget _delayPicker() => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            for (int i = 0; i < _presets.length; i++) ...[
              Expanded(
                child: _delayChip(
                  label: _presets[i].label,
                  // Custom preset (i == 3) is "selected" when the
                  // current `_delay` doesn't match any quick-pick.
                  selected: _presets[i].delay == null
                      ? !_presets.any((p) => p.delay == _delay)
                      : _delay == _presets[i].delay,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (_presets[i].delay == null) {
                      _pickCustomDelay();
                    } else {
                      setState(() => _delay = _presets[i].delay!);
                    }
                  },
                ),
              ),
              if (i < _presets.length - 1) const SizedBox(width: 8),
            ],
          ],
        ),
      );

  Widget _delayChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary
              : AppColors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? AppColors.primary
                : AppColors.primary.withValues(alpha: 0.25),
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : AppColors.primary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _callerInput() => TextField(
        controller: _callerCtrl,
        maxLength: 30,
        style: const TextStyle(fontFamily: 'Poppins', fontSize: 14),
        decoration: InputDecoration(
          hintText: AppStrings.fakeCallCallerHint,
          hintStyle: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 13,
            color: Colors.grey.shade400,
          ),
          prefixIcon: const Icon(
            Icons.person_rounded,
            color: AppColors.primary,
          ),
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: AppColors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: AppColors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: AppColors.primary, width: 1.5),
          ),
          counterStyle: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 10,
            color: Colors.grey.shade400,
          ),
        ),
      );

  Widget _pendingBanner() => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.success.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: AppColors.success.withValues(alpha: 0.40),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.timer_rounded,
              color: AppColors.success,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _remainingLabel.isEmpty
                    ? 'A call is already scheduled.'
                    : '$_remainingLabel — '
                        'caller: ${FakeCallService().currentConfig?.callerName ?? ''}',
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _scheduleButton() => SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: _schedule,
          icon: const Icon(Icons.phone_in_talk_rounded, color: Colors.white),
          label: const Text(
            AppStrings.fakeCallSchedule,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      );

  Widget _cancelButton() => SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _cancelPending,
          icon: const Icon(Icons.cancel_outlined,
              color: AppColors.warning),
          label: const Text(
            AppStrings.fakeCallCancel,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.warning,
            ),
          ),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
            side: BorderSide(
              color: AppColors.warning.withValues(alpha: 0.6),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      );
}
