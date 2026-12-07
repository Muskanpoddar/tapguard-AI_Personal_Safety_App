// lib/data/services/deep_link_service.dart
//
// Listens for incoming deep-links via the `app_links` package and
// extracts the relevant parameters (e.g. sessionId from
// `https://tapguard-0.web.app/s/{sessionId}`). Exposes a broadcast
// stream that the app's router can listen to for navigation.
//
// Used so that the SMS invite we send from
// `contact_detail_screen._sendSessionInviteSms` opens the app
// directly into the live session when the recipient taps the link
// on a phone that has TapGuard installed. The same path is also
// handled by the Firebase Hosting rewrite (→ /session.html) so
// phones without the app get the web fallback automatically.

import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';

class DeepLinkPayload {
  const DeepLinkPayload({required this.sessionId});

  /// The session ID extracted from the URL path `/s/{sessionId}`.
  /// Null if the URL was malformed or didn't match a known shape.
  final String? sessionId;
}

class DeepLinkService {
  DeepLinkService._();
  static final DeepLinkService _i = DeepLinkService._();
  factory DeepLinkService() => _i;

  final _ctrl = StreamController<DeepLinkPayload>.broadcast();
  Stream<DeepLinkPayload> get stream => _ctrl.stream;

  AppLinks? _appLinks;
  StreamSubscription<Uri>? _sub;

  bool _initialized = false;

  /// Wire up the `app_links` plugin and start listening. Safe to
  /// call multiple times — only the first call does work. The
  /// cold-start link (if any) is emitted on [stream] after a small
  /// delay so subscribers that subscribed synchronously in `main()`
  /// are guaranteed to see it.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      _appLinks = AppLinks();
      _sub = _appLinks!.uriLinkStream.listen(
        (uri) => _handle(uri),
        onError: (Object e) {
          debugPrint('[DeepLinkService] stream error: $e');
        },
      );
    } catch (e) {
      debugPrint('[DeepLinkService] init failed: $e');
    }

    // Pull the cold-start URI and re-emit it on the broadcast
    // stream so any subscriber to [stream] (set up in main.dart
    // before runApp) sees both warm/hot and cold-start links
    // uniformly.
    final initial = await _parseInitialLink();
    if (initial?.sessionId != null) {
      // Defer to the next microtask so the listener set up in
      // main.dart's `runZonedGuarded` microtask has a chance to
      // attach.
      scheduleMicrotask(() {
        if (!_ctrl.isClosed) _ctrl.add(initial!);
      });
    }
  }

  /// Pull the cold-start link (if any). `getInitialAppLink` returns
  /// the URI the app was launched with, or null on a normal launch.
  Future<DeepLinkPayload?> _parseInitialLink() async {
    try {
      final appLinks = _appLinks ??= AppLinks();
      final uri = await appLinks.getInitialLink();
      if (uri == null) return const DeepLinkPayload(sessionId: null);
      return _build(uri);
    } catch (e) {
      debugPrint('[DeepLinkService] getInitialLink failed: $e');
      return const DeepLinkPayload(sessionId: null);
    }
  }

  void _handle(Uri uri) {
    final payload = _build(uri);
    if (payload.sessionId != null && !_ctrl.isClosed) {
      _ctrl.add(payload);
    }
  }

  DeepLinkPayload _build(Uri uri) {
    // Supported shapes:
    //   https://tapguard-0.web.app/s/{sessionId}
    //   http://tapguard-0.web.app/s/{sessionId}
    //   tapguard://session/{sessionId}   (custom scheme — wired even
    //                                      before the manifest advertises
    //                                      it so future intent-filter
    //                                      additions Just Work)
    final path = uri.pathSegments;
    if (path.length >= 2 && path.first == 's') {
      // HTTPS / HTTP Hosting path: /s/{sessionId}
      return DeepLinkPayload(sessionId: path[1]);
    }
    if (path.length >= 2 && path.first == 'session' &&
        (uri.scheme == 'tapguard' || uri.scheme == 'tapguard.dev')) {
      // Custom scheme: tapguard://session/{sessionId}
      return DeepLinkPayload(sessionId: path[1]);
    }
    return const DeepLinkPayload(sessionId: null);
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    if (!_ctrl.isClosed) await _ctrl.close();
  }
}
