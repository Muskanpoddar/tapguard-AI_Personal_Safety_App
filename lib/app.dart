// lib/app.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/routes/app_routes.dart';
import 'core/theme/app_theme.dart';
import 'data/services/deep_link_service.dart';
import 'main.dart' show rootNavigatorKey;

class TapGuardApp extends ConsumerStatefulWidget {
  const TapGuardApp({super.key});

  @override
  ConsumerState<TapGuardApp> createState() => _TapGuardAppState();
}

class _TapGuardAppState extends ConsumerState<TapGuardApp> {
  StreamSubscription<DeepLinkPayload>? _deepLinkSub;
  final List<DeepLinkPayload> _pending = [];
  bool _drained = false;

  @override
  void initState() {
    super.initState();
    _wireDeepLinks();
    // Drain any payloads that arrived before the MaterialApp
    // navigator finished mounting. Until `_drained` is true the
    // listener buffers into `_pending`; on the first completed
    // frame it flushes them in order.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _drained = true;
      final queued = List<DeepLinkPayload>.from(_pending);
      _pending.clear();
      for (final p in queued) {
        _handlePayload(p);
      }
    });
  }

  Future<void> _wireDeepLinks() async {
    // Both cold-start and warm/hot deep-links are funnelled through
    // this one stream. The service was already initialized in main()
    // before runApp(), and the cold-start URI (if any) is re-emitted
    // on the stream via `scheduleMicrotask` shortly after that init
    // returns. Subscribing here is early enough to catch that
    // microtask — anything that arrives before the first frame is
    // buffered into `_pending` and replayed after mount.
    _deepLinkSub = DeepLinkService().stream.listen((payload) {
      if (!_drained) {
        _pending.add(payload);
        return;
      }
      _handlePayload(payload);
    });
  }

  void _handlePayload(DeepLinkPayload payload) {
    final sessionId = payload.sessionId;
    if (sessionId == null) return;
    // The subscription was cancelled in dispose(), but a queued
    // stream event can still fire after dispose — guard before any
    // navigation so we don't push into a torn-down navigator.
    if (!mounted) return;

    final nav = rootNavigatorKey.currentState;
    if (nav == null) {
      // Navigator not ready yet — try again on the next frame. Retry
      // up to 12 times (~720 ms at 60 fps). If the navigator is
      // still empty after that, the link is dropped with a log
      // instead of looping forever.
      _retryDepth++;
      if (_retryDepth > 12) {
        debugPrint('[DeepLink] navigator not ready — dropping '
            'payload sessionId=$sessionId');
        _retryDepth = 0;
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _handlePayload(payload);
      });
      return;
    }
    _retryDepth = 0;

    // If we're already on the live-session screen, don't push
    // another copy on top of it. ModalRoute.of(navigator.context)
    // resolves to the active route on the navigator — that's the
    // correct call site (nav.context isn't a Route, and previously
    // made the guard always-null so live sessions were stacked).
    final activeName = ModalRoute.of(nav.context)?.settings.name;
    final isOnLiveSession = activeName == AppRoutes.liveSession;
    if (isOnLiveSession) return;

    // LiveSessionScreen now reads `arguments['sessionId']` so the
    // receiver phone lands on the exact session the link points to
    // (instead of whichever sharedSessions happens to be most
    // recent on this device).
    nav.pushNamed(
      AppRoutes.liveSession,
      arguments: {'sessionId': sessionId},
    );
  }

  // Retry-budget state. Capped so a stuck addPostFrameCallback
  // queue can't spin forever after dispose.
  int _retryDepth = 0;

  @override
  void dispose() {
    _deepLinkSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TapGuard',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,

      navigatorKey: rootNavigatorKey,

      // ── Use initialRoute + onGenerateRoute (NOT home:) ─────────────────
      // home: removed intentionally — it bypasses onGenerateRoute
      initialRoute: AppRoutes.splash,
      onGenerateRoute: AppRoutes.onGenerateRoute,
    );
  }
}
