// lib/presentation/session/live_session_screen.dart
//
// Bidirectional live session screen — replaces the standalone
// ActiveSessionScreen + LiveMapScreen for the QR-pairing flow.
//
// This screen renders three different UIs depending on the session
// state and which side of the session this phone is on:
//
//   • state == 'pending' && amOwner  → "Waiting for {name} to
//                                       accept…" panel with Cancel
//   • state == 'pending' && !amOwner → "Accept / Decline" panel
//                                       (this is the contact's
//                                        accept gate)
//   • state == 'active'              → live map (both phones)
//
// The `pending → active` flip happens via Firestore; both phones'
// `watchSession` listeners fire and the screen rebuilds without any
// extra navigation. The owner's screen also shows the live map's
// owner pin while waiting (their GPS stream is already running),
// giving them visual feedback that "I'm streaming, just waiting for
// {name} to join".
//
// Bidirectional logic (preserved):
//   • Owner phone: `_sessionService._startOwnerStream` writes
//     `ownerLat`/`ownerLng` to the session doc on every GPS tick
//     (started immediately on session create, matches QR pattern).
//   • Receiver phone: when this screen opens for a session where
//     `_amOwner == false`, `startReceiverStream(sessionId)` is
//     called by `acceptSession`, which writes `receiverLat`/
//     `receiverLng` on every GPS tick.
//   • Both phones subscribe to the session doc via `watchSession()`,
//     so each side sees the other's pin moving in real time.
//
// Note: the previous 2-minute "Are you safe?" auto-SOS check-in was
// removed per product request — live location sharing now stays
// passive and the safety auto-escalation is owned by the AI risk
// engine (risk_detection_service.dart) instead.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../../core/navigation/safe_nav.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_colors.dart';
import '../../core/routes/app_routes.dart';
import '../../data/models/session_model.dart';
import '../../data/services/session_service.dart';
import '../../providers/session_provider.dart';

class LiveSessionScreen extends ConsumerStatefulWidget {
  const LiveSessionScreen({super.key, this.sessionId = ''});

  /// Optional session id passed via route arguments (deep links,
  /// contact-share banner taps). When non-empty this short-circuits
  /// the `_sessionService.activeSession` + `sharedSessions` lookup
  /// and binds directly to the given session — the only reliable way
  /// to land on the right session on cold start.
  final String sessionId;

  @override
  ConsumerState<LiveSessionScreen> createState() => _LiveSessionScreenState();
}

class _LiveSessionScreenState extends ConsumerState<LiveSessionScreen>
    with TickerProviderStateMixin {
  final _sessionService = SessionService();
  final _db = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;

  final _mapCtrl = MapController();
  StreamSubscription? _sessionSub;

  // Live session state
  SessionModel? _session;
  String _sessionId = '';
  String _ownerName = 'You';
  String _receiverName = 'Contact';
  bool _amOwner = true;
  bool _loading = true;

  // Locations
  LatLng? _ownerLoc;
  LatLng? _receiverLoc;
  double _distanceKm = 0.0;

  // Animations
  late AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
      ),
    );

    _loadSession();
  }

  Future<void> _loadSession() async {
    if (!mounted) return;

    // 1. Route argument wins — the deep link / banner tap already
    //    told us which session to open. _sessionService.activeSession
    //    is local to the OWNER phone; on the RECEIVER phone it's
    //    null forever, so without this we'd silently open whatever
    //    sharedSessions happens to have most-recent.
    final requestedId = widget.sessionId;
    if (requestedId.isNotEmpty) {
      _sessionId = requestedId;
      _amOwner = false;
      try {
        final snap =
            await _db.collection('sessions').doc(_sessionId).get();
        // snap.exists doesn't guarantee data() != null — a doc can
        // exist but have a null payload. Force-unwrap would throw
        // at the worst possible moment (during a SOS). Defensive
        // null check + early return.
        if (!mounted) return;
        final data = snap.data();
        if (data == null) return;
        _ownerName = data['ownerName'] as String? ?? 'Contact';
        final lat = data['ownerLat'] as double?;
        final lng = data['ownerLng'] as double?;
        if (lat != null && lng != null) {
          _ownerLoc = LatLng(lat, lng);
        }
        _receiverName = _auth.currentUser?.displayName ?? 'You';
      } catch (e) {
        debugPrint('sharedSession lookup error: $e');
      }
    } else {
      final active = _sessionService.activeSession;
      if (active != null) {
        _sessionId = active.sessionId;
        _ownerName = active.ownerName;
        _ownerLoc = LatLng(active.ownerLat, active.ownerLng);
        final myUid = _auth.currentUser?.uid;
        // Only flip _amOwner to true when we have a UID and it
        // matches; previously the null-uid branch silently labelled
        // unauthenticated receivers as owners, dropping them into the
        // "Waiting for {name}…" panel with no Accept button.
        _amOwner = myUid != null && myUid == active.ownerUid;
        _session = active;
      } else {
        // No in-memory session — this phone is probably the RECEIVER of a
        // session that was created on the owner's phone. Look it up in
        // `users/{myUid}/sharedSessions` (written by the owner when they
        // tapped "Share Live Location").
        _sessionId = await _lookupSharedSessionId() ?? '';
        if (_sessionId.isNotEmpty) {
          _amOwner = false;
          try {
            final snap =
                await _db.collection('sessions').doc(_sessionId).get();
            if (snap.exists && mounted) {
              final d = snap.data()!;
              _ownerName = d['ownerName'] as String? ?? 'Contact';
              final lat = d['ownerLat'] as double?;
              final lng = d['ownerLng'] as double?;
              if (lat != null && lng != null) {
                _ownerLoc = LatLng(lat, lng);
              }
              _receiverName = _auth.currentUser?.displayName ?? 'You';
            }
          } catch (e) {
            debugPrint('sharedSession lookup error: $e');
          }
        }
      }
    }

    if (_sessionId.isNotEmpty) {
      _watchSession(_sessionId);
      // Bi-directional fix: if I'm the receiver, start streaming MY GPS
      // to the session so the owner sees my pin moving in real time.
      // Guarded with mounted check — the Firestore read above can take
      // a few seconds on cold start, and the user can pop the route
      // while we're waiting; starting a stream on a torn-down widget
      // would leak the GPS subscription.
      if (!_amOwner && mounted) {
        _sessionService.startReceiverStream(_sessionId);
      }
    } else {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Returns the most recent active sessionId from this user's
  /// `sharedSessions` subcollection (written by the owner phone when
  /// they tapped "Share Live Location"). Used by the receiver phone to
  /// discover the session — its in-memory `_active` is empty because it
  /// never called `createSession`.
  Future<String?> _lookupSharedSessionId() async {
    try {
      final uid = _auth.currentUser?.uid;
      if (uid == null) return null;
      final snap = await _db
          .collection('users')
          .doc(uid)
          .collection('sharedSessions')
          .where('isActive', isEqualTo: true)
          .orderBy('createdAt', descending: true)
          .limit(1)
          .get();
      if (snap.docs.isEmpty) return null;
      return snap.docs.first.id;
    } catch (e) {
      debugPrint('_lookupSharedSessionId error: $e');
      return null;
    }
  }

  void _watchSession(String sessionId) {
    _sessionSub?.cancel();
    _sessionSub = _sessionService.watchSession(sessionId).listen((s) {
      if (!mounted || s == null) return;
      setState(() {
        _session = s;
        _ownerName = s.ownerName;
        _receiverName = s.receiverName ?? 'Contact';
        _ownerLoc = LatLng(s.ownerLat, s.ownerLng);
        if (s.receiverLat != null && s.receiverLng != null) {
          _receiverLoc = LatLng(s.receiverLat!, s.receiverLng!);
        }
        _loading = false;
      });
      _updateDistance();
      _updateMapBounds();
      // If the contact declined (or the owner cancelled), bounce
      // back. We treat `state == 'ended'` and `isActive == false`
      // both as terminal — the latter covers SOS-ended sessions.
      if (s.isEnded || !s.isActive) {
        if (mounted) _navigateHome();
      }
    });
  }

  void _updateDistance() {
    if (_ownerLoc == null || _receiverLoc == null) return;
    const Distance dist = Distance();
    _distanceKm = dist.as(LengthUnit.Kilometer, _ownerLoc!, _receiverLoc!);
  }

  void _updateMapBounds() {
    // The MapController is only valid once FlutterMap has actually
    // been rendered. While the screen is showing the
    // "Waiting for {name}…" / "Accept / Decline" panel the FlutterMap
    // widget isn't in the tree at all, so `_mapCtrl.move()` would
    // throw "You need to have the FlutterMap widget rendered at
    // least once before using the MapController." Defer every call
    // to the next post-frame callback — by then the widget has
    // either been laid out (active state) or been swapped out
    // again (pending state) and the mounted check below short-
    // circuits the move cleanly.
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        if (_ownerLoc != null && _receiverLoc != null) {
          final bounds = LatLngBounds(
            LatLng(
              _ownerLoc!.latitude < _receiverLoc!.latitude
                  ? _ownerLoc!.latitude
                  : _receiverLoc!.latitude,
              _ownerLoc!.longitude < _receiverLoc!.longitude
                  ? _ownerLoc!.longitude
                  : _receiverLoc!.longitude,
            ),
            LatLng(
              _ownerLoc!.latitude > _receiverLoc!.latitude
                  ? _ownerLoc!.latitude
                  : _receiverLoc!.latitude,
              _ownerLoc!.longitude > _receiverLoc!.longitude
                  ? _ownerLoc!.longitude
                  : _receiverLoc!.longitude,
            ),
          );
          _mapCtrl.move(bounds.center, 14);
        } else if (_ownerLoc != null) {
          _mapCtrl.move(_ownerLoc!, 16);
        }
      } catch (_) {
        // FlutterMap not in the tree yet (still on the pending
        // panel). The next watch event will retry.
      }
    });
  }

  // ── End session ───────────────────────────────────────────────────────────

  // ── Accept / decline (pending state) ───────────────────────────────────
  Future<void> _acceptInvite() async {
    if (_sessionId.isEmpty) return;
    HapticFeedback.mediumImpact();
    await ref.read(sessionActionsProvider).accept(_sessionId);
    // The watchSession listener picks up the state→'active' flip and
    // rebuilds the screen into the live map. No navigation needed.
  }

  Future<void> _declineInvite() async {
    if (_sessionId.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Decline invite?',
          style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w700),
        ),
        content: const Text(
          'The other person will be notified that you declined.',
          style: TextStyle(fontFamily: 'Poppins', fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text(
              'Keep waiting',
              style: TextStyle(fontFamily: 'Poppins', color: AppColors.primary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.sos,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Decline',
              style: TextStyle(
                fontFamily: 'Poppins',
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    await ref.read(sessionActionsProvider).decline(_sessionId);
    // Watch listener will fire state='ended' and navigate home.
  }

  Future<void> _cancelPending() async {
    if (_sessionId.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Cancel invite?',
          style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w700),
        ),
        content: const Text(
          'The other person will be notified that you cancelled the share.',
          style: TextStyle(fontFamily: 'Poppins', fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text(
              'Keep waiting',
              style: TextStyle(fontFamily: 'Poppins', color: AppColors.primary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.sos,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Cancel',
              style: TextStyle(
                fontFamily: 'Poppins',
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    // `decline()` only flips `state` to 'ended' on the Firestore doc
    // — it doesn't tear down the local SessionService state. We also
    // call `_sessionService.endSession()` so `_active` is cleared and
    // the owner GPS stream is stopped. Without this, tapping
    // "Share Live Location" again on the same contact picks up the
    // stale `_active` from the previous attempt, and the
    // LiveSessionScreen mounted for the *new* session races the
    // watch listener firing for the *old* session — that race was
    // tripping OneSignal's 5 s ANR watchdog on re-share.
    await ref.read(sessionActionsProvider).decline(_sessionId);
    await _sessionService.endSession();
    if (!mounted) return;
    _navigateHome();
  }

  Future<void> _endSession() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'End Session?',
          style: TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w700),
        ),
        content: const Text(
          'Live location sharing will stop for both of you.',
          style: TextStyle(fontFamily: 'Poppins', fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text(
              'Cancel',
              style: TextStyle(fontFamily: 'Poppins', color: AppColors.primary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.sos,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'End',
              style: TextStyle(
                fontFamily: 'Poppins',
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    if (!mounted) return;

    HapticFeedback.mediumImpact();

    try {
      await _sessionService.endSession();
      final uid = _auth.currentUser?.uid;
      if (uid != null && _session != null) {
        final snap = await _db
            .collection('users')
            .doc(uid)
            .collection('contacts')
            .where('sessionId', isEqualTo: _session!.sessionId)
            .get();
        for (final doc in snap.docs) {
          await doc.reference.update({
            'isActive': false,
            'lastSeen': FieldValue.serverTimestamp(),
          });
        }
      }
    } catch (_) {}

    _navigateHome();
  }

  void _navigateHome() {
    if (!mounted) return;
    final nav = Navigator.of(context);
    // Pop to whatever was below us. If there's nothing to pop back to
    // (cold-start deep link landed us at the bottom of the stack),
    // use pushAndRemoveUntil home instead so the user doesn't get
    // stranded on a blank navigator.
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushNamedAndRemoveUntil(AppRoutes.home, (_) => false);
    }
  }

  @override
  void dispose() {
    _sessionSub?.cancel();
    _pulseCtrl.dispose();
    super.dispose();
  }

  // ══════════════════════════════════════════════════════════════════════════
  //  BUILD
  // ══════════════════════════════════════════════════════════════════════════

  List<Polyline> get _polylines {
    if (_ownerLoc == null || _receiverLoc == null) return [];
    return [
      Polyline(
        points: [_ownerLoc!, _receiverLoc!],
        color: AppColors.primary.withValues(alpha: 0.6),
        strokeWidth: 3,
        borderStrokeWidth: 0,
      ),
    ];
  }

  List<Marker> get _markers {
    final marks = <Marker>[];
    if (_amOwner) {
      if (_ownerLoc != null) {
        marks.add(Marker(
          point: _ownerLoc!,
          width: 50,
          height: 64,
          child: _buildMarkerPin(
            icon: Icons.person_rounded,
            color: AppColors.primary,
            label: _ownerName,
            isYou: true,
          ),
        ));
      }
      if (_receiverLoc != null) {
        marks.add(Marker(
          point: _receiverLoc!,
          width: 50,
          height: 64,
          child: _buildMarkerPin(
            icon: Icons.person_rounded,
            color: AppColors.success,
            label: _receiverName,
            isYou: false,
          ),
        ));
      }
    } else {
      if (_ownerLoc != null) {
        marks.add(Marker(
          point: _ownerLoc!,
          width: 50,
          height: 64,
          child: _buildMarkerPin(
            icon: Icons.person_rounded,
            color: AppColors.success,
            label: _ownerName,
            isYou: false,
          ),
        ));
      }
      if (_receiverLoc != null) {
        marks.add(Marker(
          point: _receiverLoc!,
          width: 50,
          height: 64,
          child: _buildMarkerPin(
            icon: Icons.person_rounded,
            color: AppColors.primary,
            label: _receiverName,
            isYou: true,
          ),
        ));
      }
    }
    return marks;
  }

  Widget _buildMarkerPin({
    required IconData icon,
    required Color color,
    required String label,
    required bool isYou,
  }) {
    return SizedBox(
      width: 50,
      height: 64,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.4),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Icon(icon, color: Colors.white, size: 18),
          ),
          const SizedBox(height: 2),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 3,
                ),
              ],
            ),
            constraints: const BoxConstraints(maxWidth: 90),
            child: Text(
              isYou ? 'YOU' : label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 8,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final otherName = _amOwner ? _receiverName : _ownerName;

    // ── Pending state ──────────────────────────────────────────────────
    // Contact-shared sessions go through an explicit Accept/Decline
    // gate before both sides see the live map. The QR/NFC flow and
    // SOS-triggered sessions never enter 'pending' so this branch
    // only fires for the contact-share path.
    //
    // Exception: if the OTHER side has already joined (receiverJoined
    // == true) — typically because they came in via the
    // /session.html web fallback and started streaming their GPS back
    // through the browser — we drop straight into the live map so
    // the owner sees their pin move in real time. The web page
    // can't flip `state` to 'active' directly (Firestore rules
    // restrict which fields an anonymous session can write), so we
    // treat `receiverJoined` as the join signal in addition to
    // `state == 'active'`.
    final sessionJoined = _session != null &&
        (_session!.isActiveState || _session!.receiverJoined);
    if (_session?.isPending == true && !sessionJoined) {
      return Scaffold(
        backgroundColor: const Color(0xFFF4F3F8),
        body: SafeArea(
          child: _amOwner
              ? _buildOwnerWaitingPanel(otherName)
              : _buildReceiverAcceptPanel(otherName),
        ),
      );
    }

    // ── Active / ended → live map ──────────────────────────────────────
    return Scaffold(
      backgroundColor: const Color(0xFFF4F3F8),
      body: SafeArea(
        child: _loading
            ? _buildLoading()
            : Column(
                children: [
                  Expanded(flex: 60, child: _buildMapSection(otherName)),
                  Expanded(flex: 40, child: _buildLivePanel(otherName)),
                ],
              ),
      ),
    );
  }

  Widget _buildLoading() => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(
              color: AppColors.primary,
              strokeWidth: 3,
            ),
            const SizedBox(height: 16),
            Text(
              'Connecting to session…',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 14,
                color: Colors.grey.shade500,
              ),
            ),
          ],
        ),
      );

  Widget _buildMapSection(String otherName) {
    return Stack(
      children: [
        if (_ownerLoc != null)
          FlutterMap(
            mapController: _mapCtrl,
            options: MapOptions(
              initialCenter: (_amOwner ? _ownerLoc : _receiverLoc) ?? _ownerLoc!,
              initialZoom: 15,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all,
              ),
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.tapguard.app',
              ),
              PolylineLayer(polylines: _polylines),
              MarkerLayer(markers: _markers),
            ],
          )
        else
          Container(
            color: Colors.grey.shade200,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.gps_fixed_rounded,
                      color: Colors.grey.shade400, size: 48),
                  const SizedBox(height: 8),
                  Text(
                    'Waiting for GPS…',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Colors.grey.shade500,
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Top bar (back + LIVE pill)
        Positioned(
          top: 12,
          left: 12,
          right: 12,
          child: Row(
            children: [
              GestureDetector(
                onTap: () => safePop(context),
                child: Container(
                  width: 40,
                  height: 40,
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
                  child: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 16,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(50),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedBuilder(
                      animation: _pulseCtrl,
                      builder: (_, _) => Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.primary.withValues(
                              alpha: 0.5 + _pulseCtrl.value * 0.5),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'LIVE',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Distance chip (bottom-left of map)
        if (_distanceKm > 0)
          Positioned(
            left: 12,
            bottom: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(50),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.straighten_rounded,
                      size: 14, color: Colors.grey.shade700),
                  const SizedBox(width: 4),
                  Text(
                    '${_distanceKm.toStringAsFixed(1)} km apart',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Colors.grey.shade800,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLivePanel(String otherName) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),

              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.location_on_rounded,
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
                          'Sharing with $otherName',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1A1A2E),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _receiverLoc != null
                              ? 'Live location is on — both sides can see each other.'
                              : 'Waiting for $otherName to open the session…',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 12,
                            height: 1.4,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 16),

              // End Session button
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _endSession,
                  icon: const Icon(Icons.stop_circle_rounded, size: 20),
                  label: const Text(
                    'End Session',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.sos,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  //  PENDING-STATE PANELS
  //  (only rendered for state == 'pending' — i.e. contact-shared sessions
  //   where the receiver hasn't tapped Accept yet)
  // ══════════════════════════════════════════════════════════════════════════

  /// Owner's view while waiting for the contact to accept. Shows a
  /// pulsing dot + "Waiting for {name} to accept…" + Cancel button.
  /// The owner's GPS stream is already running in the background so
  /// the moment the contact accepts, both sides see live pins.
  Widget _buildOwnerWaitingPanel(String otherName) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Column(
        children: [
          // Back button row
          Row(
            children: [
              GestureDetector(
                onTap: () => safePop(context),
                child: Container(
                  width: 40,
                  height: 40,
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
                  child: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 16,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
              ),
            ],
          ),
          const Spacer(),
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: AnimatedBuilder(
              animation: _pulseCtrl,
              builder: (_, _) => Center(
                child: Icon(
                  Icons.share_location_rounded,
                  color: AppColors.primary
                      .withValues(alpha: 0.6 + _pulseCtrl.value * 0.4),
                  size: 56,
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Text(
            'Waiting for $otherName…',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: Color(0xFF1A1A2E),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Your live location is streaming. As soon as $otherName taps Accept, '
            'you\'ll see each other on the map.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 13,
              height: 1.5,
              color: Colors.grey.shade600,
            ),
          ),
          const Spacer(),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton(
              onPressed: _cancelPending,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.sos,
                side: BorderSide(
                  color: AppColors.sos.withValues(alpha: 0.4),
                  width: 1.5,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Cancel',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Contact's view: the explicit Accept / Decline gate. The screen
  /// auto-discovers the pending session via `sharedSessions` so any
  /// way the user lands here (push notification, home banner, deep
  /// link) renders the same gate.
  Widget _buildReceiverAcceptPanel(String otherName) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Column(
        children: [
          Row(
            children: [
              GestureDetector(
                onTap: () => safePop(context),
                child: Container(
                  width: 40,
                  height: 40,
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
                  child: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
              ),
            ],
          ),
          const Spacer(),
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.share_location_rounded,
              color: AppColors.primary,
              size: 56,
            ),
          ),
          const SizedBox(height: 28),
          Text(
            'Accept live location?',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: Color(0xFF1A1A2E),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '$otherName wants to share their live location with you. '
            'If you accept, you\'ll see each other on the map in real time.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 13,
              height: 1.5,
              color: Colors.grey.shade600,
            ),
          ),
          const Spacer(),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: ElevatedButton.icon(
              onPressed: _acceptInvite,
              icon: const Icon(Icons.check_circle_rounded, size: 22),
              label: const Text(
                'Accept',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton(
              onPressed: _declineInvite,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.grey.shade700,
                side: BorderSide(color: Colors.grey.shade300),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text(
                'Decline',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
