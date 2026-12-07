// lib/presentation/fake_call/fake_call_screen.dart
//
// Tier 1.3 — Fake Call ESCAPE TOOL.
//
// Full-screen UI that mimics a real Android incoming call. When
// the [FakeCallService] timer fires, this screen is pushed via
// the global navigator key and the user is presented with:
//
//   • Caller avatar (initial in a soft purple circle)
//   • Caller name (the value the user typed in the setup screen,
//     defaulting to "Mom")
//   • Three expanding "ring" pulses (visual only — no audio asset
//     in v1, see fake_call_service.dart for the trade-off note)
//   • Two large round buttons: green Accept + red Decline
//   • "Swipe up to answer" hint
//
// States:
//
//   * `ringing` — initial state. Vibration pulses every second.
//     Accept transitions to `inCall`. Decline pops the screen.
//   * `inCall`  — after Accept. Shows elapsed call timer and a
//     glowing "End call" button.
//
// Back-press while `ringing` is treated as Decline (so the user
// doesn't accidentally get stuck on a fake-call screen with no
// way out — the back gesture is the universal "decline call"
// gesture on Android).
//
// While `inCall`, the back press pops the screen so the user can
// return to the app. There's no system call-state to mirror; the
// "End call" button is the primary exit path.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';

class FakeCallScreen extends StatefulWidget {
  /// Caller display name passed via route arguments from
  /// [FakeCallService]. Defaults to "Mom" if the argument is
  /// missing or empty — the service sanitises this upstream.
  final String callerName;

  const FakeCallScreen({
    super.key,
    required this.callerName,
  });

  @override
  State<FakeCallScreen> createState() => _FakeCallScreenState();
}

class _FakeCallScreenState extends State<FakeCallScreen>
    with TickerProviderStateMixin {
  /// `ringing` or `inCall`. Drives the entire UI.
  _CallState _state = _CallState.ringing;

  /// Vibration + ring-pulse cadence (1 s) while `ringing`.
  Timer? _ringTimer;

  /// Elapsed "in-call" time. Updated every second after accept.
  Timer? _callTimer;
  Duration _elapsed = Duration.zero;
  late final DateTime _acceptedAt;

  // ── Animation controllers ─────────────────────────────────────────────
  // Three independent rings so each pulse is offset, giving the
  // sequence a wave-like feel rather than a rigid "all together" tick.
  late final AnimationController _ring1;
  late final AnimationController _ring2;
  late final AnimationController _ring3;

  late final Animation<double> _ring1Scale;
  late final Animation<double> _ring1Opacity;
  late final Animation<double> _ring2Scale;
  late final Animation<double> _ring2Opacity;
  late final Animation<double> _ring3Scale;
  late final Animation<double> _ring3Opacity;

  /// One-shot delays that stagger the second + third ring pulses
  /// into a "wave" pattern. Held as fields so [dispose] can cancel
  /// them — otherwise the pending timers leak into the next test
  /// (Flutter's test binding asserts zero pending timers after the
  /// widget tree tears down).
  Timer? _ring2Start;
  Timer? _ring3Start;

  @override
  void initState() {
    super.initState();

    // Full-screen — looks like a real incoming call.
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.immersiveSticky,
    );

    _ring1 = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _ring2 = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _ring3 = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );

    _ring1Scale = CurvedAnimation(parent: _ring1, curve: Curves.easeOut)
        .drive(Tween(begin: 0.85, end: 1.5));
    _ring1Opacity = CurvedAnimation(parent: _ring1, curve: Curves.easeOut)
        .drive(Tween(begin: 0.45, end: 0.0));
    _ring2Scale = CurvedAnimation(parent: _ring2, curve: Curves.easeOut)
        .drive(Tween(begin: 0.85, end: 1.5));
    _ring2Opacity = CurvedAnimation(parent: _ring2, curve: Curves.easeOut)
        .drive(Tween(begin: 0.45, end: 0.0));
    _ring3Scale = CurvedAnimation(parent: _ring3, curve: Curves.easeOut)
        .drive(Tween(begin: 0.85, end: 1.5));
    _ring3Opacity = CurvedAnimation(parent: _ring3, curve: Curves.easeOut)
        .drive(Tween(begin: 0.45, end: 0.0));

    _ring1.repeat();
    _ring2Start = Timer(const Duration(milliseconds: 800), () {
      if (mounted) _ring2.repeat();
    });
    _ring3Start = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) _ring3.repeat();
    });

    _startRinging();
  }

  /// While ringing: vibrate once per second. The visual pulses are
  /// driven by the animation controllers above; the haptic feedback
  /// makes the screen feel alive even when the user isn't looking
  /// at it (e.g. phone in a pocket).
  void _startRinging() {
    HapticFeedback.lightImpact();
    _ringTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      HapticFeedback.lightImpact();
    });
  }

  void _stopRinging() {
    _ringTimer?.cancel();
    _ringTimer = null;
    HapticFeedback.heavyImpact();
  }

  void _onAccept() {
    if (_state != _CallState.ringing) return;
    setState(() {
      _state = _CallState.inCall;
      _acceptedAt = DateTime.now();
    });
    _stopRinging();

    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _elapsed = DateTime.now().difference(_acceptedAt);
      });
    });
  }

  void _onDecline() {
    HapticFeedback.mediumImpact();
    Navigator.of(context).maybePop();
  }

  void _onEndCall() {
    HapticFeedback.heavyImpact();
    Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    _ringTimer?.cancel();
    _callTimer?.cancel();
    _ring2Start?.cancel();
    _ring3Start?.cancel();
    _ring1.dispose();
    _ring2.dispose();
    _ring3.dispose();
    // Restore system chrome so the rest of the app shows the
    // status / nav bars again. The platform default is restored
    // by passing `manual` (or `edgeToEdge`) instead of leaving
    // immersiveSticky permanently on.
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.edgeToEdge,
    );
    super.dispose();
  }

  // ── Build ──────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Treat the Android back gesture as Decline while ringing so
      // the user can dismiss the fake call with the same motion as
      // a real one.
      canPop: true,
      child: Scaffold(
        backgroundColor: const Color(0xFF0F0F1A),
        body: SafeArea(
          child: _state == _CallState.ringing
              ? _buildRinging()
              : _buildInCall(),
        ),
      ),
    );
  }

  Widget _buildRinging() {
    final initial = _initialsFor(widget.callerName);
    return Column(
      children: [
        const SizedBox(height: 24),
        _topLabel(AppStrings.fakeCallRinging),
        const Spacer(),
        // Concentric ring pulses + central avatar. The avatar is
        // built once; the rings are positioned around it.
        SizedBox(
          width: 280,
          height: 280,
          child: Stack(
            alignment: Alignment.center,
            children: [
              _ring(_ring1, _ring1Scale, _ring1Opacity),
              _ring(_ring2, _ring2Scale, _ring2Opacity),
              _ring(_ring3, _ring3Scale, _ring3Opacity),
              Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: 0.5),
                      blurRadius: 32,
                      spreadRadius: 4,
                    ),
                  ],
                ),
                child: Center(
                  child: Text(
                    initial,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 48,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            widget.callerName,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 32,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              letterSpacing: -0.5,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'TapGuard',
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 14,
            color: Colors.white.withValues(alpha: 0.55),
            fontWeight: FontWeight.w500,
          ),
        ),
        const Spacer(),
        _actionsRow(),
        const SizedBox(height: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            'Swipe down or tap decline to dismiss',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 11,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildInCall() {
    final initial = _initialsFor(widget.callerName);
    final mm = _elapsed.inMinutes.remainder(60).toString().padLeft(2, '0');
    final ss = _elapsed.inSeconds.remainder(60).toString().padLeft(2, '0');
    return Column(
      children: [
        const SizedBox(height: 24),
        _topLabel(AppStrings.fakeCallInCall),
        const Spacer(),
        Container(
          width: 140,
          height: 140,
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.15),
            shape: BoxShape.circle,
            border: Border.all(
              color: AppColors.success.withValues(alpha: 0.6),
              width: 2,
            ),
          ),
          child: Center(
            child: Text(
              initial,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 56,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            widget.callerName,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '$mm:$ss',
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: Colors.white.withValues(alpha: 0.65),
            letterSpacing: 1.2,
          ),
        ),
        const Spacer(),
        _endCallButton(),
        const SizedBox(height: 40),
      ],
    );
  }

  Widget _topLabel(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(50),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: AppColors.success,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              text,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: 0.8,
              ),
            ),
          ],
        ),
      );

  Widget _actionsRow() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _circleAction(
              label: AppStrings.fakeCallDecline,
              background: AppColors.sos,
              icon: Icons.call_end_rounded,
              onTap: _onDecline,
            ),
            _circleAction(
              label: AppStrings.fakeCallAccept,
              background: AppColors.success,
              icon: Icons.call_rounded,
              onTap: _onAccept,
            ),
          ],
        ),
      );

  Widget _endCallButton() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: GestureDetector(
          onTap: _onEndCall,
          child: Container(
            height: 64,
            decoration: BoxDecoration(
              color: AppColors.sos,
              borderRadius: BorderRadius.circular(32),
              boxShadow: [
                BoxShadow(
                  color: AppColors.sos.withValues(alpha: 0.5),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.call_end_rounded, color: Colors.white, size: 28),
                SizedBox(width: 12),
                Text(
                  AppStrings.fakeCallEnd,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: 1.0,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _circleAction({
    required String label,
    required Color background,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: background,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: background.withValues(alpha: 0.45),
                  blurRadius: 20,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Icon(icon, color: Colors.white, size: 36),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  // ── Ring pulse ─────────────────────────────────────────────────────────
  Widget _ring(
    AnimationController ctrl,
    Animation<double> scale,
    Animation<double> opacity,
  ) {
    return AnimatedBuilder(
      animation: ctrl,
      builder: (_, _) {
        return Transform.scale(
          scale: scale.value,
          child: Container(
            width: 200,
            height: 200,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: AppColors.primary.withValues(alpha: opacity.value),
                width: 2,
              ),
            ),
          ),
        );
      },
    );
  }

  /// First 1–2 letters of the caller name for the avatar bubble.
  /// "Mom" → "M", "Sarah Jenkins" → "SJ", "Dr." → "D".
  String _initialsFor(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length == 1) return trimmed[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }
}

enum _CallState { ringing, inCall }
