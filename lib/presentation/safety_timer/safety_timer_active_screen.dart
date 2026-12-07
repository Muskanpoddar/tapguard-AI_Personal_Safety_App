// lib/presentation/safety_timer/safety_timer_active_screen.dart
//
// Replaces walk_active_screen.dart for the Safety Timer feature.
//
// Three modes share one screen:
//   1. Live Timer (`walkMode: 'timer'`) — counts down from now +
//      duration. At t=0 enters PROMPTING phase instead of firing
//      SOS. Grace window defaults to 30 s.
//   2. Scheduled Check-in (`walkMode: 'scheduled'`) — counts down
//      to a future wall-clock time. When that time passes the
//      screen jumps straight to PROMPTING (no countdown if the
//      time already passed before the user opened the screen).
//   3. Fall Alert (`isFallAlert: true`) — Tier 2 reuse. Same
//      synthetic 30 s countdown as before, no prompting phase.
//
// Phases:
//   counting  →  prompting  →  dispatching
//                            ↘  confirmed-safe
//
// PROMPTING is the new "Are you OK?" prompt. Three buttons:
//   * "I'm OK"            → confirmWalkSafe() → confirmed-safe
//   * "Alert now"         → OfflineSosDispatcher.dispatch() → dispatching
//   * "Cancel silent"     → confirmWalkSafe() (same as "I'm OK" but
//                            does NOT notify the contact via push)
//
// Auto-dispatch on grace expiry also fires
// OfflineSosDispatcher.dispatch(source: walkTimerExpiry or
// scheduledCheckInExpiry).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../core/routes/app_routes.dart';
import '../../data/models/session_model.dart';
import '../../data/services/notification_service.dart';
import '../../data/services/scheduled_notifications_service.dart';
import '../../data/services/sos/offline_sos_dispatcher.dart';
import '../../providers/session_provider.dart';

class SafetyTimerActiveScreen extends ConsumerStatefulWidget {
  const SafetyTimerActiveScreen({
    super.key,
    required this.sessionId,
    this.isFallAlert = false,
  });

  final String sessionId;
  final bool isFallAlert;

  @override
  ConsumerState<SafetyTimerActiveScreen> createState() =>
      _SafetyTimerActiveScreenState();
}

class _SafetyTimerActiveScreenState
    extends ConsumerState<SafetyTimerActiveScreen> {
  Timer? _ticker;

  /// Single-shot guard so the auto-SOS only fires once when the
  /// grace window crosses zero.
  bool _autoDispatched = false;

  /// Local flag for "user confirmed safe" — survives Firestore
  /// lag so the success state holds if the network write hasn't
  /// landed yet.
  bool _localConfirmedSafe = false;

  /// True the moment we enter the "Are you OK?" prompting phase.
  /// Prevents the screen from re-entering prompting on every
  /// rebuild after t=0.
  bool _prompting = false;

  /// Tier 2 — wall-clock start for the synthetic 30 s fall-mode
  /// countdown.
  DateTime? _fallStartedAt;
  static const Duration _fallDuration = Duration(seconds: 30);

  @override
  void initState() {
    super.initState();
    if (widget.isFallAlert) {
      _fallStartedAt = DateTime.now();
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {}); // rebuild for countdown
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  // ── Live Timer / Scheduled Check-in confirmation ───────────────────
  Future<void> _confirmSafe(SessionModel s) async {
    if (_localConfirmedSafe) return;
    setState(() => _localConfirmedSafe = true);
    HapticFeedback.heavyImpact();

    // Cancel any pending local notification (Scheduled Check-in
    // case) — the timer resolved without an SOS so the system
    // reminder is no longer needed.
    if (s.isScheduledCheckInSession) {
      unawaited(ScheduledNotificationsService().cancel(s.sessionId));
    }

    unawaited(
      ref.read(sessionActionsProvider).confirmWalkSafe(s.sessionId),
    );
    NotificationService()
        .notifyWalkSafe(
          targetUid: s.receiverUid ?? '',
          ownerName: s.ownerName,
          sessionId: s.sessionId,
        )
        .catchError((Object e) {
      debugPrint('[SafetyTimerActive] notifyWalkSafe failed: $e');
      return false;
    });
  }

  /// User tapped "Alert my contacts now" inside the prompt phase.
  /// Fires SOS immediately, skipping the grace window.
  Future<void> _alertNow(SessionModel s) async {
    if (_autoDispatched || _localConfirmedSafe) return;
    setState(() => _autoDispatched = true);
    HapticFeedback.heavyImpact();
    await _dispatch(s, sourceOverride: s.isScheduledCheckInSession
        ? DispatchSource.scheduledCheckInExpiry
        : DispatchSource.walkTimerExpiry);
  }

  /// Grace window expired with no "I'm OK" tap. Fires SOS through
  /// the dispatcher so the offline-fallback outbox covers the
  /// poor-network case.
  Future<void> _autoDispatchSos(SessionModel s) async {
    if (_autoDispatched || _localConfirmedSafe) return;
    _autoDispatched = true;
    HapticFeedback.heavyImpact();
    await _dispatch(
      s,
      sourceOverride: s.isScheduledCheckInSession
          ? DispatchSource.scheduledCheckInExpiry
          : DispatchSource.walkTimerExpiry,
    );
  }

  Future<void> _dispatch(
    SessionModel s, {
    required String sourceOverride,
  }) async {
    try {
      // Walk-expiry targets ONLY the chosen contact for the SMS
      // path (matches the existing walk_expired push semantics).
      // All other contacts still get push + Firestore notification
      // via the dispatcher's fan-out.
      await OfflineSosDispatcher.instance.dispatch(
        source: sourceOverride,
        targetContactUid: s.receiverUid,
      );
    } catch (e) {
      debugPrint('[SafetyTimerActive] dispatch failed: $e');
    }
    final receiverUid = s.receiverUid;
    if (receiverUid != null && receiverUid.isNotEmpty) {
      NotificationService()
          .notifyWalkExpired(
            targetUid: receiverUid,
            ownerName: s.ownerName,
            sessionId: s.sessionId,
          )
          .catchError((Object e) {
        debugPrint('[SafetyTimerActive] notifyWalkExpired failed: $e');
        return false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isFallAlert) return _buildFallAlert();

    final sessionAsync = ref.watch(activeSessionProvider);
    final session = sessionAsync.maybeWhen(
      data: (s) => (s != null && s.sessionId == widget.sessionId) ? s : null,
      orElse: () => null,
    );

    if (session == null) return _loading();
    if (!session.isWalkSession) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushReplacementNamed(
          AppRoutes.liveSession,
          arguments: {'sessionId': session.sessionId},
        );
      });
      return _loading();
    }

    // Enter prompting phase the moment the timer crosses zero.
    // For Scheduled Check-in we enter immediately if the scheduled
    // time is already in the past (user opened via notification).
    final now = DateTime.now();
    final remaining = session.walkRemaining(now);
    final promptTriggered = session.isScheduledCheckInSession
        ? remaining == Duration.zero
        : remaining == Duration.zero;
    if (promptTriggered && !_prompting && !_localConfirmedSafe) {
      // Defer to post-frame so we don't setState inside build().
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _prompting) return;
        setState(() => _prompting = true);
      });
    }

    if (_localConfirmedSafe || session.walkConfirmedSafe) {
      return _successState(session);
    }
    if (_autoDispatched) return _dispatchedState(session);
    if (_prompting) return _promptingState(session);
    return _countingState(session, remaining);
  }

  // ── COUNTING PHASE ──────────────────────────────────────────────────
  Widget _countingState(SessionModel s, Duration remaining) {
    final mm = remaining.inMinutes.remainder(60).toString().padLeft(2, '0');
    final ss = remaining.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hh = remaining.inHours.toString().padLeft(2, '0');
    final isScheduled = s.isScheduledCheckInSession;
    final title = isScheduled
        ? AppStrings.safetyTimerRunningScheduled
        : AppStrings.safetyTimerRunning;
    final subtitle = isScheduled
        ? AppStrings.safetyTimerRunningSubScheduled
        : AppStrings.safetyTimerRunningSub;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_rounded),
                    color: const Color(0xFF1A1A2E),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A1A2E),
                        fontSize: 18,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _banner(
                'With ${s.receiverName ?? 'your contact'}.',
                subtitle: s.walkNote ?? '',
              ),
              const Spacer(),
              Center(child: _bigClock('$hh:$mm:$ss')),
              const SizedBox(height: 16),
              Center(
                child: Text(
                  _countSentence(remaining, isScheduled),
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 13,
                    color: Colors.grey.shade600,
                  ),
                ),
              ),
              const Spacer(),
              _bodyCard(subtitle),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: () => _confirmSafe(s),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  minimumSize: const Size.fromHeight(56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: const Text(
                  AppStrings.iArrivedSafely,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => _confirmSafe(s),
                child: const Text(
                  AppStrings.walkEndSession,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    color: AppColors.sos,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _countSentence(Duration remaining, bool isScheduled) {
    if (isScheduled) {
      final h = remaining.inHours;
      if (h >= 1) return 'Check-in fires in $h hour${h == 1 ? '' : 's'}.';
      final m = remaining.inMinutes;
      if (m <= 1) return 'Check-in fires in $m minute.';
      return 'Check-in fires in $m minutes.';
    }
    if (remaining.inHours >= 1) {
      final h = remaining.inHours;
      return 'Timer ends in $h hour${h == 1 ? '' : 's'} — tap "I arrived safely" early if you make it back.';
    }
    final m = remaining.inMinutes;
    if (m <= 5) {
      return 'Timer ends in $m min — make sure to tap "I arrived safely".';
    }
    return 'Timer ends in $m min — tap "I arrived safely" when you make it.';
  }

  Widget _bodyCard(String body) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.primary.withValues(alpha: 0.18),
          ),
        ),
        child: Text(
          body,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontSize: 12,
            color: Color(0xFF1A1A2E),
            height: 1.4,
          ),
        ),
      );

  Widget _banner(String title, {String? subtitle}) => Container(
        padding: const EdgeInsets.all(14),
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
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                _bannerIconFor(subtitle),
                color: AppColors.primary,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );

  IconData _bannerIconFor(String? subtitle) {
    if (subtitle == null || subtitle.isEmpty) {
      return Icons.timer_outlined;
    }
    return Icons.directions_walk_rounded;
  }

  Widget _bigClock(String hhMMss) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: AppColors.primary.withValues(alpha: 0.10),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Text(
          hhMMss,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontSize: 56,
            fontWeight: FontWeight.w800,
            color: AppColors.primary,
            letterSpacing: 1.5,
          ),
        ),
      );

  // ── PROMPTING PHASE ────────────────────────────────────────────────
  // New for Safety Timer. Replaces the previous "fire SOS at t=0"
  // behaviour. Shows a full-screen overlay with the grace countdown
  // and three buttons: I'm OK (safe), Alert now (immediate SOS),
  // Cancel silent (treats as cancelled without notifying).
  Widget _promptingState(SessionModel s) {
    final now = DateTime.now();
    final grace = s.walkGraceRemaining(now);
    final ss = grace.inSeconds.clamp(0, 999).toString().padLeft(2, '0');

    // Auto-dispatch the moment the grace window crosses zero.
    if (grace == Duration.zero && !_autoDispatched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _autoDispatchSos(s);
      });
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => _confirmSafe(s),
                    icon: const Icon(Icons.close_rounded),
                    color: const Color(0xFF1A1A2E),
                  ),
                  const Expanded(
                    child: SizedBox.shrink(),
                  ),
                ],
              ),
              const Spacer(),
              Container(
                width: 110,
                height: 110,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  '00:$ss',
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              const SizedBox(height: 22),
              const Text(
                AppStrings.promptAreYouOk,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                AppStrings.promptAreYouOkSub,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  color: Color(0xFF555555),
                  height: 1.4,
                ),
              ),
              const Spacer(),
              ElevatedButton(
                onPressed: () => _confirmSafe(s),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  minimumSize: const Size.fromHeight(56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: const Text(
                  AppStrings.promptImOk,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () => _alertNow(s),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.sos,
                ),
                child: const Text(
                  AppStrings.promptAlertNow,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${AppStrings.promptAutoSosInPrefix}$ss',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 11,
                  color: Colors.grey.shade500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── DISPATCHED STATE ───────────────────────────────────────────────
  Widget _dispatchedState(SessionModel s) => Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: AppColors.sos.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.warning_amber_rounded,
                      color: AppColors.sos,
                      size: 56,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    AppStrings.promptContactsNotified,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Your trusted contact and live location have been '
                    'sent automatically because the grace window expired.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF6B6B8A),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 32),
                  ElevatedButton(
                    onPressed: () => Navigator.of(context)
                        .pushNamedAndRemoveUntil(
                      AppRoutes.home,
                      (route) => route.isFirst,
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.sos,
                      minimumSize: const Size(180, 50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'OK',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  // ── SUCCESS STATE ─────────────────────────────────────────────────
  Widget _successState(SessionModel s) => Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      color: AppColors.success,
                      size: 56,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    AppStrings.promptWalkSafeTitle,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    AppStrings.promptWalkSafeBody,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF6B6B8A),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 32),
                  ElevatedButton(
                    onPressed: () => Navigator.of(context)
                        .pushNamedAndRemoveUntil(
                      AppRoutes.home,
                      (route) => route.isFirst,
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.success,
                      minimumSize: const Size(180, 50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Done',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  // ── Tier 2 — Fall Alert ────────────────────────────────────────────
  // Mirrors the original walk_active_screen.dart fall-mode behaviour:
  // synthetic 30 s countdown → straight to dispatch, no prompting.
  Widget _buildFallAlert() {
    final startedAt = _fallStartedAt ?? DateTime.now();
    final elapsed = DateTime.now().difference(startedAt);
    final remaining = _fallDuration - elapsed;

    if (remaining <= Duration.zero &&
        !_localConfirmedSafe &&
        !_autoDispatched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _autoDispatchSosFall();
      });
    }

    if (_localConfirmedSafe) return _successFallState();
    if (remaining <= Duration.zero || _autoDispatched) {
      return _expiredFallState();
    }
    return _activeFallState(remaining);
  }

  Future<void> _confirmSafeFall() async {
    if (_localConfirmedSafe) return;
    setState(() => _localConfirmedSafe = true);
    HapticFeedback.heavyImpact();
  }

  Future<void> _autoDispatchSosFall() async {
    if (_autoDispatched || _localConfirmedSafe) return;
    _autoDispatched = true;
    HapticFeedback.heavyImpact();
    try {
      // Fall mode fans out to ALL trusted contacts via the
      // dispatcher (no specific receiver). Reuses the same path
      // as a manual SOS tap on the big red button.
      await OfflineSosDispatcher.instance.dispatch(
        source: DispatchSource.fallExpiry,
      );
    } catch (e) {
      debugPrint('[SafetyTimerActive] fall-mode auto-SOS failed: $e');
    }
  }

  Widget _activeFallState(Duration remaining) {
    final ss = remaining.inSeconds.remainder(60).toString().padLeft(2, '0');
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close_rounded),
                    color: const Color(0xFF1A1A2E),
                  ),
                  const Expanded(
                    child: Text(
                      'Fall Detected',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A1A2E),
                        fontSize: 18,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _fallBanner(),
              const Spacer(),
              Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 36, vertical: 32),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.sos.withValues(alpha: 0.10),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.health_and_safety_rounded,
                        color: AppColors.sos,
                        size: 64,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '00:$ss',
                        style: const TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 56,
                          fontWeight: FontWeight.w800,
                          color: AppColors.sos,
                          letterSpacing: 1.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Did you fall?',
                        style: TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1A1A2E),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Center(
                child: Text(
                  "Tap \"I'm safe\" below -- if you don't, your trusted contacts will be alerted automatically.",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    color: Color(0xFF555555),
                    height: 1.4,
                  ),
                ),
              ),
              const Spacer(),
              ElevatedButton(
                onPressed: _confirmSafeFall,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  minimumSize: const Size.fromHeight(56),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: const Text(
                  "I'm safe — false alarm",
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: _autoDispatchSosFall,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.sos,
                ),
                child: const Text(
                  AppStrings.promptAlertNow,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fallBanner() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.sosLight,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.sos.withValues(alpha: 0.30),
          ),
        ),
        child: const Row(
          children: [
            // The icon container is duplicated here (vs. the
            // generic _banner helper) to keep the SOS-red colour
            // treatment that fall mode uses.
            _FallBannerIcon(),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Possible fall detected',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Motion sensor picked up an impact followed by stillness.',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 12,
                      color: Color(0xFF555555),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _successFallState() => Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 90,
                    height: 90,
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 56,
                      color: AppColors.success,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    "Glad you're OK",
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'No alert was sent. You can close this screen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF555555),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 28),
                  ElevatedButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.success,
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _expiredFallState() => Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 90,
                    height: 90,
                    decoration: BoxDecoration(
                      color: AppColors.sos.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.sos_rounded,
                      size: 56,
                      color: AppColors.sos,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Contacts alerted',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "Your trusted contacts and live location have been "
                    "sent automatically because the timer expired.",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF555555),
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 28),
                  ElevatedButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Open SOS',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _loading() => const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
          child: CircularProgressIndicator(
            color: AppColors.primary,
            strokeWidth: 2.5,
          ),
        ),
      );
}

class _FallBannerIcon extends StatelessWidget {
  const _FallBannerIcon();
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: AppColors.sos.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Icon(
        Icons.warning_rounded,
        color: AppColors.sos,
        size: 22,
      ),
    );
  }
}
