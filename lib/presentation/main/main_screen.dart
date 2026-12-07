import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/constants/app_colors.dart';
import '../../core/routes/app_routes.dart';
import '../../data/services/risk/fall_detector.dart';
import '../../data/services/risk_detection_service.dart';
import '../contacts/contacts_screen.dart';
import '../home/home_screen.dart';
import '../profile/profile_screen.dart';

class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key});

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen> {
  int _currentIndex = 0;

  /// Tier 2 — when a fall is confirmed we push the existing
  /// Walk-Active screen in "fall mode". Use a Set to debounce
  /// duplicate events fired within the same cooldown window.
  final Set<DateTime> _fallPushTimestamps = <DateTime>{};
  StreamSubscription<FallEvent>? _fallSub;

  static const _tabs = [
    {'icon': Icons.home_rounded, 'label': 'Home'},
    {'icon': Icons.people_alt_rounded, 'label': 'Contacts'},
    {'icon': Icons.sos_rounded, 'label': 'SOS'},
    {'icon': Icons.person_rounded, 'label': 'Profile'},
  ];

  @override
  void initState() {
    super.initState();
    // Tier 2 — subscribe to the fall-event stream from the risk
    // service. We listen in initState (instead of via Riverpod's
    // listen in build) so we can hold a direct subscription
    // handle we can `cancel()` on dispose. The
    // `fallEventStreamProvider` is still available for widgets
    // that prefer the standard Riverpod pattern; MainScreen just
    // owns the navigator-push side effect.
    _fallSub = RiskDetectionService()
        .fallEventStream
        .listen(_onFallEvent);
  }

  @override
  void dispose() {
    _fallSub?.cancel();
    super.dispose();
  }

  void _onFallEvent(FallEvent e) {
    if (e.type != FallEventType.confirmed) return;
    // Debounce: ignore any confirmed event that lands within 5
    // seconds of a previous push. The detector itself enforces a
    // 30-second cooldown, but push-and-restore races can produce
    // duplicates on slow devices.
    final now = DateTime.now();
    _fallPushTimestamps.removeWhere(
      (t) => now.difference(t) > const Duration(seconds: 5),
    );
    if (_fallPushTimestamps.any(
      (t) => now.difference(t) < const Duration(seconds: 5),
    )) {
      return;
    }
    _fallPushTimestamps.add(now);

    if (!mounted) return;
    HapticFeedback.heavyImpact();
    Navigator.of(context).pushNamed(
      AppRoutes.safetyTimerActive,
      arguments: {
        'sessionId': '', // safety-timer-active screen bypasses session lookup in fall mode
        'isFallAlert': true,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F3F8),
      body: IndexedStack(
        index: _currentIndex,
        children: [
          const HomeScreen(),
          const ContactsScreen(),
          const _SosPlaceholder(),
          const ProfileScreen(),
        ],
      ),
      bottomNavigationBar: Container(
        height: 68,
        decoration: BoxDecoration(
          color: Colors.white,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.07),
              blurRadius: 20,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: List.generate(_tabs.length, (i) {
            final sel = i == _currentIndex;
            return Expanded(
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.lightImpact();
                  if (i == 2) {
                    Navigator.of(context).pushNamed(AppRoutes.sos);
                    return;
                  }
                  if (i == _currentIndex) return;
                  setState(() => _currentIndex = i);
                },
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _tabs[i]['icon'] as IconData,
                      color: sel ? AppColors.primary : Colors.grey.shade400,
                      size: 24,
                    ),
                    const SizedBox(height: 3),
                    Flexible(
                      child: Text(
                        _tabs[i]['label'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                        style: TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 11,
                          fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                          color: sel ? AppColors.primary : Colors.grey.shade400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

class _SosPlaceholder extends StatelessWidget {
  const _SosPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFFF4F3F8),
      body: Center(
        child: Text(
          'Tap SOS to trigger emergency',
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 16,
            color: Colors.grey,
          ),
        ),
      ),
    );
  }
}
