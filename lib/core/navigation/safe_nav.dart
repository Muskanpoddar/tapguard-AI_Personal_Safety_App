// lib/core/navigation/safe_nav.dart
//
// A single, defensive entry point for "go back" gestures across the
// app. Two failure modes show up in the wild:
//
//   1. `Navigator.pop()` called when the current screen is the root
//      of the stack (cold-start deep link landed us on a screen with
//      no history below it) — Flutter throws
//      "Navigator.pop() called when there are no routes to pop."
//      and the framework replaces the screen with a black canvas
//      while the exception bubbles.
//
//   2. A Firestore / Geolocator / RiskEngine stream listener fires
//      one final time *after* `dispose()` already cancelled the
//      subscription but *before* the route is fully torn down.
//      `setState` runs on an unmounted State, Flutter asserts, the
//      device shows a red/black overlay, and OneSignal's ANR
//      watchdog (which fires after 6 s of main-thread unresponsiveness)
//      kills the process via SIGQUIT.
//
// Both produce the exact symptom users reported: "tap the back arrow
// and the screen goes black, then the app crashes". `safePop` and
// `SafeBackButton` wrap the navigation in a canPop check + a
// post-frame deferred pop, so the calling widget can finish laying
// out its cancellation paths before the route starts unmounting.

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../routes/app_routes.dart';

/// Pop the current route, falling back to a clean re-route to
/// `/home` (and clearing the stack) if there's nothing to pop.
/// Call this from any "back" gesture handler in the app.
void safePop(BuildContext context) {
  final navigator = Navigator.of(context);
  // Defer the pop by one frame so any pending setState calls
  // triggered by the gesture's ancestor build pass complete
  // before the route is removed. Without this, taps on Widgets
  // that also rebuild themselves (Scaffold, StreamBuilder
  // listeners) can race the dispose() of the back-button's
  // parent route and trip the assertion.
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (!navigator.mounted) return;
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      navigator.pushNamedAndRemoveUntil(AppRoutes.home, (_) => false);
    }
  });
}

/// Round back-arrow used in every screen's top-left corner. Drop
/// it in instead of rebuilding the same 40 × 40 white card with
/// shadow every time. `onTap` defaults to [safePop] so you can
/// write `SafeBackButton()`. Pass an explicit `onTap` only when
/// you need to navigate forward (e.g. login → home after sign-in).
class SafeBackButton extends StatelessWidget {
  const SafeBackButton({
    super.key,
    this.onTap,
    this.color = const Color(0xFF1A1A2E),
    this.iconSize = 16,
  });

  /// Default: pop the stack safely. Override to redirect after
  /// state changes (logout, sign-in success, etc).
  final VoidCallback? onTap;
  final Color color;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap ?? () => safePop(context),
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Icon(
          Icons.arrow_back_ios_new_rounded,
          size: iconSize,
          color: color,
        ),
      ),
    );
  }
}

/// Drop-in replacement for `Navigator.of(context).maybePop()` that
/// handles the cold-start deep-link case. Use this for the OS /
/// gesture back button via `PopScope`/`WillPopScope`.
Future<bool> safeMaybePop(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    return navigator.maybePop();
  }
  navigator.pushNamedAndRemoveUntil(AppRoutes.home, (_) => false);
  return Future.value(true);
}
