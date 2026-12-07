// lib/presentation/emergency_services/emergency_services_screen.dart
//
// Tier 1.A — Emergency Help screen.
//
// Single-pane surface that gives the user, in one tap:
//   1. Country-specific quick-dial helplines (112, 100, 181,
//      988, 999, etc.) — selected automatically from the
//      device's resolved country, with a manual country
//      picker in the AppBar for travelers.
//   2. A live list of nearest police stations / hospitals /
//      24h pharmacies pulled from OpenStreetMap's Overpass
//      API and sorted by distance, with phone numbers
//      preserved for one-tap calling.
//
// Surfaced from:
//   • Home screen — dedicated CTA card below the quick actions
//   • SOS screen — floating "NEAREST HELP" button always
//     accessible (so the user can call police / fire /
//     ambulance without leaving the active-SOS flow)
//
// Design constraints:
//   • One-tap dial uses `url_launcher` with `tel:` URI — no
//     `CALL_PHONE` runtime permission required.
//   • First launch reads GPS and shows a loading state. The
//     screen never blocks on a network call without a
//     spinner + cancel path.
//   • Falls back to India helplines when the device country
//     isn't recognised, so the screen is never empty.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_colors.dart';
import '../../data/constants/helplines.dart';
import '../../data/services/emergency_services_service.dart';
import '../../data/services/sos_service.dart';
import '../../providers/emergency_services_provider.dart';

class EmergencyServicesScreen extends ConsumerStatefulWidget {
  const EmergencyServicesScreen({super.key});

  @override
  ConsumerState<EmergencyServicesScreen> createState() =>
      _EmergencyServicesScreenState();
}

class _EmergencyServicesScreenState
    extends ConsumerState<EmergencyServicesScreen> {
  @override
  void initState() {
    super.initState();
    // Kick off the first fetch on first build. We schedule it
    // for after the first frame so the screen paints before
    // we await on Geolocator.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(emergencyServicesProvider.notifier).refresh();
    });
  }

  // ── Phone call helper ────────────────────────────────────────────────
  // One-tap dial via `tel:` URI. We don't auto-place the
  // call — the OS dialer opens with the number pre-filled
  // and the user taps the call button. This is the standard
  // pattern for safety apps on both Android and iOS and
  // doesn't require the runtime `CALL_PHONE` permission.
  Future<void> _dial(String number) async {
    HapticFeedback.lightImpact();
    final uri = Uri(scheme: 'tel', path: number);
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.sos,
            content: Text(
              'No dialer app available on this device.',
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.sos,
          content: Text(
            'Could not place call: $number',
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }
  }

  // ── Cancel-then-SOS trigger ─────────────────────────────────────────
  // Long-press style "I'm in danger" flow bound to the CALL buttons
  // on the Emergency Help screen. On long-press we show a
  // full-screen 3-second countdown overlay. If the user cancels,
  // nothing happens (the call is not placed, no SOS is dispatched).
  // If the timer expires we:
  //   * fire the SOS pipeline (notify trusted contacts, broadcast
  //     live location, write the Firestore notification), and
  //   * auto-dial the chosen emergency number (police station,
  //     hospital, or the country primary helpline) so the user
  //     doesn't have to navigate back to a phone app while panicking.
  //
  // A plain tap on the same button just dials the number — no
  // countdown, no SOS. That matches the user-facing expectation
  // that a phone-call button should behave like a phone-call
  // button unless they explicitly opt into the danger flow by
  // holding for ~1 s.
  Future<void> _triggerSosThenDial({
    required String number,
    required String title,
    String? subTitle,
  }) async {
    HapticFeedback.heavyImpact();

    final fired = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.78),
      builder: (ctx) => _SosCountdownDialog(
        title: title,
        subTitle: subTitle,
        // User asked (Sept 2026): "make it 3 sec" — the cancel
        // window before SOS+dial fires. Was 5 s; trimmed to 3 s
        // so the emergency flow doesn't feel slow while still
        // giving the user enough time to abort an accidental
        // long-press.
        seconds: 3,
        onCancel: () => Navigator.of(ctx).pop(false),
        onExpire: () => Navigator.of(ctx).pop(true),
      ),
    );

    if (fired != true || !mounted) return;

    // Fire-and-forget the SOS pipeline. We don't await — the SOS
    // dispatch is the standard pipeline (SMS via outbox + push +
    // Firestore notification). We don't block the dialer launch on
    // it because the user is in an emergency and the phone call is
    // the more time-critical action.
    unawaited(
      SosService().triggerSos().catchError((Object e) {
        debugPrint('[EmergencyHelp] SOS trigger failed: $e');
        return 0;
      }),
    );

    // Auto-dial the chosen number. Goes through the same `tel:`
    // URI as `_dial` so we don't need CALL_PHONE permission.
    unawaited(_dial(number));

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.sos,
        duration: const Duration(seconds: 3),
        content: Text(
          'SOS triggered. Dialing $title.',
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(emergencyServicesProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Emergency Help',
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
        actions: [
          _countryPicker(state),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            color: AppColors.primary,
            onPressed: () =>
                ref.read(emergencyServicesProvider.notifier).refresh(),
          ),
        ],
      ),
      body: RefreshIndicator(
        color: AppColors.primary,
        onRefresh: () =>
            ref.read(emergencyServicesProvider.notifier).refresh(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            _locationCard(state),
            const SizedBox(height: 12),
            _sosCallHintBanner(),
            const SizedBox(height: 18),
            _helplinesSection(state),
            const SizedBox(height: 18),
            _nearbySection(state),
          ],
        ),
      ),
    );
  }

  // ── In-app hint banner ─────────────────────────────────────────────
  // One-tap SOS+Call flow has a non-obvious interaction model
  // (5-second cancel countdown + auto-dial). Surface a short hint
  // banner under the location card so the user reads it before
  // they ever need to use the feature.
  Widget _sosCallHintBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.20),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.touch_app_rounded,
            color: AppColors.primary,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Tap CALL = dial only. Long-press (3 s) to also '
              'alert your trusted contact + broadcast location '
              '(3 s to cancel).',
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF1A1A2E),
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Country picker (AppBar action) ──────────────────────────────────
  Widget _countryPicker(EmergencyServicesState state) {
    final current = helplinesFor(state.countryCode);
    return PopupMenuButton<String>(
      tooltip: 'Change country',
      offset: const Offset(0, 48),
      onSelected: (code) =>
          ref.read(emergencyServicesProvider.notifier).setCountry(code),
      itemBuilder: (_) => [
        for (final code in kHelplineCountryOrder)
          PopupMenuItem<String>(
            value: code,
            child: Row(
              children: [
                Text(
                  kHelplinesByCountry[code]!.flag,
                  style: const TextStyle(fontSize: 18),
                ),
                const SizedBox(width: 10),
                Text(
                  kHelplinesByCountry[code]!.countryName,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontWeight: code == state.countryCode
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: code == state.countryCode
                        ? AppColors.primary
                        : const Color(0xFF1A1A2E),
                  ),
                ),
                if (code == state.countryCode) ...[
                  const SizedBox(width: 8),
                  const Icon(
                    Icons.check_rounded,
                    color: AppColors.primary,
                    size: 16,
                  ),
                ],
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(current.flag, style: const TextStyle(fontSize: 20)),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down_rounded,
                color: Color(0xFF1A1A2E)),
          ],
        ),
      ),
    );
  }

  // ── Current location card ───────────────────────────────────────────
  Widget _locationCard(EmergencyServicesState state) {
    return Container(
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
            Icons.my_location_rounded,
            color: AppColors.primary,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Your location',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                    letterSpacing: 0.4,
                  ),
                ),
                const SizedBox(height: 4),
                if (state.position != null)
                  Text(
                    '${state.position!.latitude.toStringAsFixed(5)}, '
                    '${state.position!.longitude.toStringAsFixed(5)}',
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                  )
                else if (state.loading)
                  const Text(
                    'Locating you…',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF1A1A2E),
                    ),
                  )
                else if (state.error != null)
                  Text(
                    state.error!,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: AppColors.sos,
                    ),
                  )
                else
                  const Text(
                    'Tap refresh to detect your location.',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                if (state.position != null &&
                    state.position!.accuracy < 100) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Accuracy: ±${state.position!.accuracy.toStringAsFixed(0)} m',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 11,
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
  }

  // ── Quick-dial helplines ────────────────────────────────────────────
  Widget _helplinesSection(EmergencyServicesState state) {
    final country = helplinesFor(state.countryCode);
    final primary = country.primary;
    final rest = country.helplines.skip(1).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          title: 'Quick-dial helplines',
          subtitle: '${country.flag} ${country.countryName}',
        ),
        const SizedBox(height: 10),
        // Big "primary" call card — the unified emergency number
        // for the user's country. Tap → 5 s cancel countdown → SOS
        // pipeline + auto-dial. See [_triggerSosThenDial].
        _primaryHelplineCard(
          primary: primary,
          // Tap = plain dial (no SOS). The user just wants to call.
          onTap: () => _dial(primary.number),
          // Long-press (3 s) = SOS + auto-dial with cancel window.
          onLongPress: () => _triggerSosThenDial(
            number: primary.number,
            title: 'Calling ${primary.label}',
            subTitle: '${primary.number} • ${primary.description ?? ''}',
          ),
        ),
        if (rest.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (final h in rest) ...[
            _helplineRow(
              h: h,
              onTap: () => _dial(h.number),
              onLongPress: () => _triggerSosThenDial(
                number: h.number,
                title: 'Calling ${h.label}',
                subTitle: h.description,
              ),
            ),
            const SizedBox(height: 6),
          ],
        ],
      ],
    );
  }

  Widget _primaryHelplineCard({
    required Helpline primary,
    required VoidCallback onTap,
    required VoidCallback onLongPress,
  }) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.sos, Color(0xFFFF6B5B)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: AppColors.sos.withValues(alpha: 0.4),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.20),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.call_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'CALL NOW',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: 1.4,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    primary.label,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    primary.number,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                      letterSpacing: 1.2,
                    ),
                  ),
                  if (primary.description != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      primary.description!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.85),
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(
              Icons.arrow_forward_ios_rounded,
              color: Colors.white,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  Widget _helplineRow({
    required Helpline h,
    required VoidCallback onTap,
    required VoidCallback onLongPress,
  }) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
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
                color: AppColors.sosLight,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: Text(
                  h.icon ?? '📞',
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    h.label,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  if (h.description != null)
                    Text(
                      h.description!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.grey.shade600,
                      ),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: AppColors.sos,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                h.number,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const Icon(
              Icons.call_rounded,
              color: AppColors.sos,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  // ── Nearest places ──────────────────────────────────────────────────
  Widget _nearbySection(EmergencyServicesState state) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          title: 'Nearest services',
          subtitle: state.queriedAt != null
              ? 'Updated ${_formatTimeAgo(state.queriedAt!)}'
              : 'Based on your location',
        ),
        const SizedBox(height: 10),
        _filterChips(state),
        const SizedBox(height: 12),
        if (state.loading && state.places.isEmpty)
          const _LoadingCard()
        else if (state.error != null && state.places.isEmpty)
          _ErrorCard(error: state.error!, onRetry: () =>
              ref.read(emergencyServicesProvider.notifier).refresh())
        else if (state.places.isEmpty)
          const _EmptyCard()
        else
          for (final p in state.places) ...[
            _placeCard(p),
            const SizedBox(height: 8),
          ],
      ],
    );
  }

  String _formatTimeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    return '${diff.inHours}h ago';
  }

  Widget _filterChips(EmergencyServicesState state) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final f in EmergencyFilter.values) ...[
            _chip(
              label: f.label,
              selected: state.filter == f,
              onTap: () => ref
                  .read(emergencyServicesProvider.notifier)
                  .setFilter(f),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary
              : AppColors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(50),
          border: Border.all(
            color: selected
                ? AppColors.primary
                : AppColors.primary.withValues(alpha: 0.25),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : AppColors.primary,
          ),
        ),
      ),
    );
  }

  Widget _placeCard(EmergencyPlace p) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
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
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: _amenityBgColor(p.amenity),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _amenityIcon(p.amenity),
                  color: _amenityFgColor(p.amenity),
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A1A2E),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          p.amenityLabel,
                          style: TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 11,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        const Text(
                          '  •  ',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFFBDBDBD),
                          ),
                        ),
                        Icon(
                          Icons.near_me_rounded,
                          size: 12,
                          color: AppColors.primary,
                        ),
                        const SizedBox(width: 2),
                        Text(
                          p.distanceLabel,
                          style: const TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (p.address != null) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(left: 52),
              child: Row(
                children: [
                  Icon(
                    Icons.place_outlined,
                    size: 13,
                    color: Colors.grey.shade500,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      p.address!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.grey.shade600,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              if (p.phone != null)
                Expanded(
                  child: GestureDetector(
                    // Tap → plain dial (no SOS). Long-press (3 s) →
                    // SOS + auto-dial with a cancel window.
                    onTap: () => _dial(p.phone!),
                    onLongPress: () => _triggerSosThenDial(
                      number: p.phone!,
                      title: 'Calling ${p.name}',
                      subTitle:
                          '${p.amenityLabel} • ${p.distanceLabel} • ${p.phone}',
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.sos,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.call_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'CALL',
                            style: TextStyle(
                              fontFamily: 'Poppins',
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (p.phone != null) const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  onTap: () => _openInMaps(p),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.map_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                        SizedBox(width: 6),
                        Text(
                          'MAPS',
                          style: TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // Open the place in the system maps app (Google Maps on
  // Android, Apple Maps on iOS, browser-based fallback).
  Future<void> _openInMaps(EmergencyPlace p) async {
    HapticFeedback.lightImpact();
    // Try a geo: URI first (Android). On iOS, maps:// works.
    // geo:lat,lng?q=lat,lng(name) pre-fills the search.
    final geoUri = Uri.parse(
      'geo:${p.lat},${p.lng}?q=${p.lat},${p.lng}(${Uri.encodeComponent(p.name)})',
    );
    final mapsUri = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=${p.lat},${p.lng}',
    );
    try {
      if (await canLaunchUrl(geoUri)) {
        await launchUrl(geoUri);
        return;
      }
      if (await canLaunchUrl(mapsUri)) {
        await launchUrl(mapsUri, mode: LaunchMode.externalApplication);
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No maps app available.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open maps.')),
      );
    }
  }

  IconData _amenityIcon(String amenity) => switch (amenity) {
        'police' => Icons.local_police_rounded,
        'hospital' => Icons.local_hospital_rounded,
        'clinic' => Icons.medical_services_rounded,
        'pharmacy' => Icons.local_pharmacy_rounded,
        'fire_station' => Icons.local_fire_department_rounded,
        'ambulance_station' => Icons.emergency_share_rounded,
        _ => Icons.place_rounded,
      };

  Color _amenityBgColor(String amenity) => switch (amenity) {
        'police' => const Color(0xFFDBEAFE),
        'hospital' => AppColors.sosLight,
        'clinic' => AppColors.sosLight,
        'pharmacy' => const Color(0xFFDCFCE7),
        'fire_station' => const Color(0xFFFEF3C7),
        'ambulance_station' => AppColors.primarySoft,
        _ => Colors.grey.shade100,
      };

  Color _amenityFgColor(String amenity) => switch (amenity) {
        'police' => const Color(0xFF2563EB),
        'hospital' => AppColors.sos,
        'clinic' => AppColors.sos,
        'pharmacy' => AppColors.success,
        'fire_station' => const Color(0xFFD97706),
        'ambulance_station' => AppColors.primary,
        _ => Colors.grey.shade600,
      };

  // ── Section header ──────────────────────────────────────────────────
  Widget _sectionHeader({required String title, String? subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 11,
              color: Colors.grey.shade500,
            ),
          ),
        ],
      ],
    );
  }
}

// ── Sub-widgets ─────────────────────────────────────────────────────
class _LoadingCard extends StatelessWidget {
  const _LoadingCard();
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                color: AppColors.primary,
                strokeWidth: 2.5,
              ),
            ),
            SizedBox(height: 12),
            Text(
              'Finding nearest services…',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 12,
                color: Color(0xFF1A1A2E),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard();
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.travel_explore_rounded,
            color: AppColors.primary,
            size: 40,
          ),
          const SizedBox(height: 12),
          const Text(
            'No nearby services in OSM data',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1A1A2E),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'OpenStreetMap has limited coverage in this area. '
            'The primary helplines above still work — tap any '
            'of them to alert contacts + auto-dial.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 12,
              color: Color(0xFF5B6079),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(
                Icons.phone_rounded,
                size: 16,
                color: AppColors.sos,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'If this is an emergency, dial 112 (India) '
                  'or your country primary number from the '
                  'helplines above.',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.sos,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;
  const _ErrorCard({required this.error, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.sosLight,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.sos.withValues(alpha: 0.30)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.location_off_rounded,
            color: AppColors.sos,
            size: 40,
          ),
          const SizedBox(height: 10),
          Text(
            error,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 12,
              color: Color(0xFF1A1A2E),
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            label: const Text(
              'Try again',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── SOS countdown dialog ────────────────────────────────────────────
// Full-screen overlay with a 5-second countdown. If the user taps
// CANCEL we pop with `false` (nothing happens — no SOS, no call).
// If the timer reaches 0 we pop with `true` and the caller fires
// the SOS pipeline + auto-dial. The pulse animation grows the SOS
// ring as the seconds count down so the user can read at a glance
// how much time they have left to abort.
class _SosCountdownDialog extends StatefulWidget {
  const _SosCountdownDialog({
    required this.title,
    required this.onCancel,
    required this.onExpire,
    this.subTitle,
    this.seconds = 5,
  });

  final String title;
  final String? subTitle;
  final int seconds;
  final VoidCallback onCancel;
  final VoidCallback onExpire;

  @override
  State<_SosCountdownDialog> createState() => _SosCountdownDialogState();
}

class _SosCountdownDialogState extends State<_SosCountdownDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulse;
  Timer? _ticker;
  int _remaining = 0;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _remaining = widget.seconds;
    _controller = AnimationController(
      vsync: this,
      duration: Duration(seconds: widget.seconds),
    )..forward();
    _pulse = Tween<double>(begin: 0.85, end: 1.10).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOut),
    );
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _remaining = (_remaining - 1).clamp(0, widget.seconds));
      if (_remaining <= 0 && !_expired) {
        _expired = true;
        _ticker?.cancel();
        widget.onExpire();
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.white,
                  size: 56,
                ),
                const SizedBox(height: 18),
                Text(
                  'TRIGGERING SOS',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: Colors.white70,
                    letterSpacing: 2.0,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  widget.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    height: 1.2,
                  ),
                ),
                if (widget.subTitle != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    widget.subTitle!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.85),
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: 32),
                ScaleTransition(
                  scale: _pulse,
                  child: _countdownRing(),
                ),
                const SizedBox(height: 28),
                Text(
                  'Auto-SOS in $_remaining second${_remaining == 1 ? '' : 's'}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 36),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      _ticker?.cancel();
                      widget.onCancel();
                    },
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    label: const Text(
                      'CANCEL',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        letterSpacing: 1.2,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.18),
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.6),
                          width: 1.4,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _countdownRing() {
    final pct = widget.seconds == 0 ? 0.0 : _remaining / widget.seconds;
    return SizedBox(
      width: 160,
      height: 160,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 160,
            height: 160,
            child: CircularProgressIndicator(
              value: pct,
              strokeWidth: 8,
              backgroundColor: Colors.white.withValues(alpha: 0.18),
              valueColor:
                  const AlwaysStoppedAnimation<Color>(Colors.white),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$_remaining',
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 56,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  height: 1.0,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _remaining == 1 ? 'second' : 'seconds',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
