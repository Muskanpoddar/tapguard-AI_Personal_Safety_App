// lib/presentation/safety_timer/safety_timer_setup_screen.dart
//
// Safety Timer setup (replaces walk_with_me_setup_screen.dart).
//
// Two tabs at the top: Live Timer + Scheduled Check-in.
//
//   * Live Timer tab — pick a duration (1 min – 8 hours), a trusted
//     contact, and an optional short note. On submit creates a
//     SessionModel with kind='walk', walkMode='timer' and navigates
//     to the active screen where the countdown + "Are you OK?"
//     prompt runs.
//
//   * Scheduled Check-in tab — pick a future wall-clock time
//     (5 min – 7 days from now), a grace window (15s / 30s / 60s),
//     a trusted contact, and an optional note. On submit creates a
//     SessionModel with kind='walk', walkMode='scheduled' and
//     schedules a local notification that fires at that time. The
//     screen pops back to Home with a "Check-in set for X" toast.
//
// Both tabs reuse the same contact picker so visual rhythm matches
// the original Walk-With-Me screen. The privacy toggle
// (RiskDetectionService.scheduledCheckInEnabled) gates the
// Scheduled tab — when off the tab is disabled with a hint pointing
// to Privacy & Permissions.

import 'package:flutter/material.dart';
import '../../core/navigation/safe_nav.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../core/routes/app_routes.dart';
import '../../data/models/contact_model.dart';
import '../../data/services/notification_service.dart';
import '../../data/services/scheduled_notifications_service.dart';
import '../../providers/auth_provider.dart';
import '../../providers/profile_provider.dart';
import '../../providers/scheduled_checkin_provider.dart';
import '../../providers/session_provider.dart';

/// Minimum delta for Scheduled Check-in: at least 5 minutes in the
/// future. Less than that is "just hit Live Timer".
const Duration _kScheduledMinLead = Duration(minutes: 5);

/// Maximum delta for Scheduled Check-in: 7 days. Anything further
/// out is "recurring", which is out of scope for v1.
const Duration _kScheduledMaxLead = Duration(days: 7);

class SafetyTimerSetupScreen extends ConsumerStatefulWidget {
  const SafetyTimerSetupScreen({super.key});

  @override
  ConsumerState<SafetyTimerSetupScreen> createState() =>
      _SafetyTimerSetupScreenState();
}

class _SafetyTimerSetupScreenState
    extends ConsumerState<SafetyTimerSetupScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tab;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheduledEnabled = ref.watch(scheduledCheckInEnabledProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          AppStrings.safetyTimer,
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
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(44),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.08),
                ),
                child: TabBar(
                  controller: _tab,
                  labelColor: AppColors.primary,
                  unselectedLabelColor: AppColors.textSecondary,
                  indicator: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  indicatorSize: TabBarIndicatorSize.tab,
                  labelStyle: const TextStyle(
                    fontFamily: 'Poppins',
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                  unselectedLabelStyle: const TextStyle(
                    fontFamily: 'Poppins',
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                  tabs: const [
                    Tab(text: AppStrings.safetyTimerLiveTab),
                    Tab(text: AppStrings.safetyTimerScheduledTab),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: TabBarView(
        controller: _tab,
        children: [
          _LiveTimerTab(scheduledEnabled: scheduledEnabled),
          _ScheduledCheckInTab(enabled: scheduledEnabled),
        ],
      ),
    );
  }
}

// ── Live Timer unit enum ─────────────────────────────────────────────────
// Used by [_LiveTimerTabState._pickCustom] so the user can dial any
// value from 1 second up to 24 hours, in seconds / minutes / hours.
// `multiplier` is seconds-per-unit; `min`/`max` clamp the numeric
// input to a sane range (matches the max preset of 8 hours, plus
// 1-day of seconds for "instant" timers).
enum _LiveTimerUnit {
  seconds(label: 'seconds', min: 1, max: 86400, multiplier: 1),
  minutes(label: 'minutes', min: 1, max: 480, multiplier: 60),
  hours(label: 'hours', min: 1, max: 24, multiplier: 3600);

  const _LiveTimerUnit({
    required this.label,
    required this.min,
    required this.max,
    required this.multiplier,
  });

  final String label;
  final int min;
  final int max;
  final int multiplier;
}

// ── Live Timer tab ───────────────────────────────────────────────────────
// Duration picker (presets 5/15/30/60/120 + custom dialog 1-480 min),
// contact picker, optional note. On submit: startSafetyTimer →
// navigate to active screen.
class _LiveTimerTab extends ConsumerStatefulWidget {
  const _LiveTimerTab({required this.scheduledEnabled});
  final bool scheduledEnabled;
  @override
  ConsumerState<_LiveTimerTab> createState() => _LiveTimerTabState();
}

class _LiveTimerTabState extends ConsumerState<_LiveTimerTab> {
  // Preset durations. The dialog ([_pickCustom]) lets the user dial
  // any duration from 5 seconds up to 8 hours.
  static const List<({String label, Duration duration})> _presets = [
    (label: AppStrings.safetyTimerPreset5, duration: Duration(minutes: 5)),
    (label: AppStrings.safetyTimerPreset15, duration: Duration(minutes: 15)),
    (label: AppStrings.safetyTimerPreset30, duration: Duration(minutes: 30)),
    (label: AppStrings.safetyTimerPreset60, duration: Duration(minutes: 60)),
    (label: AppStrings.safetyTimerPreset2h, duration: Duration(minutes: 120)),
  ];

  Duration _eta = const Duration(minutes: 15);
  ContactModel? _selectedContact;
  final TextEditingController _noteCtrl = TextEditingController();
  bool _starting = false;

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final contact = _selectedContact;
    if (contact == null || _starting) return;
    setState(() => _starting = true);
    try {
      final actions = ref.read(sessionActionsProvider);
      final note = _noteCtrl.text.trim();
      final session = await actions.startSafetyTimer(
        contact: contact,
        duration: _eta,
        note: note.isEmpty ? null : note,
      );

      // Fire-and-forget the contact push so the screen doesn't
      // block on the OneSignal round-trip before navigating.
      unawaitedFire(
        NotificationService().notifyWalkStarted(
          targetUid: contact.uid,
          ownerName: session.ownerName,
          sessionId: session.sessionId,
          note: note.isEmpty ? null : note,
        ),
      );

      if (!mounted) return;
      Navigator.of(context).pushReplacementNamed(
        AppRoutes.safetyTimerActive,
        arguments: {'sessionId': session.sessionId},
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not start timer: $e'),
          backgroundColor: AppColors.sos,
        ),
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(currentUidProvider);
    final contactsAsync = uid.isEmpty
        ? const AsyncValue<List<ContactModel>>.data(<ContactModel>[])
        : ref.watch(userContactsProvider(uid));

    return contactsAsync.when(
      loading: () => const Center(
        child: CircularProgressIndicator(
          color: AppColors.primary,
          strokeWidth: 2.5,
        ),
      ),
      error: (_, _) => Center(
        child: Text(
          AppStrings.error,
          style: const TextStyle(fontFamily: 'Poppins'),
        ),
      ),
      data: (contacts) {
        final real = contacts
            .where((c) =>
                !c.uid.startsWith('qr_contact_') &&
                !c.uid.startsWith('nfc_') &&
                !c.uid.contains('/') &&
                c.uid.isNotEmpty)
            .toList();
        if (real.isEmpty) return _noContacts();
        return _form(real);
      },
    );
  }

  Widget _form(List<ContactModel> contacts) {
    final canStart = _selectedContact != null && !_starting;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _intro(),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.safetyTimerPickContact),
          const SizedBox(height: 10),
          _contactList(contacts),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.safetyTimerPickDuration),
          const SizedBox(height: 10),
          _durationPicker(),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.safetyTimerNote),
          const SizedBox(height: 8),
          _noteInput(),
          const SizedBox(height: 32),
          _startButton(canStart: canStart),
        ],
      ),
    );
  }

  Widget _intro() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.primary.withValues(alpha: 0.18),
          ),
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.timer_outlined,
              color: AppColors.primary,
              size: 22,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                AppStrings.safetyTimerSub,
                style: TextStyle(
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

  Widget _contactList(List<ContactModel> contacts) {
    return Container(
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
      child: Column(
        children: [
          for (int i = 0; i < contacts.length; i++) ...[
            if (i > 0) _divider(),
            _contactRow(contacts[i]),
          ],
        ],
      ),
    );
  }

  Widget _divider() => Divider(
        height: 1,
        thickness: 1,
        color: AppColors.border,
        indent: 56,
      );

  Widget _contactRow(ContactModel c) {
    final selected = _selectedContact?.uid == c.uid;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _selectedContact = c);
      },
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor:
                  AppColors.primary.withValues(alpha: 0.12),
              child: Text(
                c.name.isEmpty ? '?' : c.name[0].toUpperCase(),
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.name,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (c.phoneNumber.isNotEmpty)
                    Text(
                      c.phoneNumber,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.grey.shade500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected ? AppColors.primary : Colors.grey.shade300,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  Widget _durationPicker() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final p in _presets) ...[
                _chip(
                  label: p.label,
                  selected: _eta == p.duration,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _eta = p.duration);
                  },
                ),
                const SizedBox(width: 8),
              ],
              _chip(
                label: AppStrings.safetyTimerPresetCustom,
                selected: !_presets.any((p) => p.duration == _eta),
                onTap: _pickCustom,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _etaSummary,
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 11,
            color: Colors.grey.shade500,
          ),
        ),
      ],
    );
  }

  String get _etaSummary {
    final t = _eta.inSeconds;
    if (t < 60) return 'Timer fires in $t second${t == 1 ? '' : 's'}.';
    if (t < 3600) {
      final m = t ~/ 60;
      final s = t % 60;
      if (s == 0) return 'Timer fires in $m minute${m == 1 ? '' : 's'}.';
      return 'Timer fires in $m min $s s.';
    }
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    if (m == 0) return 'Timer fires in $h hour${h == 1 ? '' : 's'}.';
    return 'Timer fires in ${h}h ${m}m.';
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
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.primary
              : AppColors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(50),
          border: Border.all(
            color: selected
                ? AppColors.primary
                : AppColors.primary.withValues(alpha: 0.25),
            width: 1,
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

  Future<void> _pickCustom() async {
    // Default the dialog to whatever the user currently has. If
    // that's a preset (whole minutes) show it as minutes; if it's
    // a sub-minute value, show it as seconds.
    var unit = _LiveTimerUnit.minutes;
    var initialValue = _eta.inMinutes.toString();
    if (_eta.inSeconds < 60) {
      unit = _LiveTimerUnit.seconds;
      initialValue = _eta.inSeconds.toString();
    }
    final controller = TextEditingController(text: initialValue);
    String? errorText;

    final picked = await showDialog<Duration>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final preview = _etaSummaryForPreview(
            int.tryParse(controller.text) ?? 0,
            unit,
          );
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: const Text(
              AppStrings.safetyTimerPresetCustom,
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
                  controller: controller,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 16,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Duration',
                    hintText:
                        '${unit.min} – ${unit.max} ${unit.label}',
                    errorText: errorText,
                    helperText: preview,
                  ),
                  onChanged: (_) => setLocal(() => errorText = null),
                ),
                const SizedBox(height: 16),
                SegmentedButton<_LiveTimerUnit>(
                  segments: const [
                    ButtonSegment(
                      value: _LiveTimerUnit.seconds,
                      label: Text('Sec'),
                    ),
                    ButtonSegment(
                      value: _LiveTimerUnit.minutes,
                      label: Text('Min'),
                    ),
                    ButtonSegment(
                      value: _LiveTimerUnit.hours,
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
                  AppStrings.cancel,
                  style: TextStyle(fontFamily: 'Poppins'),
                ),
              ),
              ElevatedButton(
                onPressed: () {
                  final v = int.tryParse(controller.text.trim());
                  if (v == null || v < unit.min) {
                    setLocal(() => errorText =
                        'Minimum is ${unit.min} ${unit.label}');
                    return;
                  }
                  if (v > unit.max) {
                    setLocal(() => errorText =
                        'Maximum is ${unit.max} ${unit.label}');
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
                  AppStrings.save,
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
    if (picked != null) {
      HapticFeedback.selectionClick();
      setState(() => _eta = picked);
    }
  }

  /// Live preview of "what this will be" shown under the input while
  /// the user types. Returns `null` for invalid input.
  String _etaSummaryForPreview(int n, _LiveTimerUnit unit) {
    if (n <= 0) return '';
    final d = Duration(seconds: n * unit.multiplier);
    final t = d.inSeconds;
    if (t < 60) return '= $t second${t == 1 ? '' : 's'}';
    if (t < 3600) {
      final m = t ~/ 60;
      final s = t % 60;
      if (s == 0) return '= $m minute${m == 1 ? '' : 's'}';
      return '= $m min $s s';
    }
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    if (m == 0) return '= $h hour${h == 1 ? '' : 's'}';
    return '= ${h}h ${m}m';
  }

  Widget _noteInput() => TextField(
        controller: _noteCtrl,
        maxLength: 80,
        style: const TextStyle(fontFamily: 'Poppins', fontSize: 13),
        decoration: InputDecoration(
          hintText: AppStrings.safetyTimerNoteHint,
          hintStyle: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 12,
            color: Colors.grey.shade400,
          ),
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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

  Widget _startButton({required bool canStart}) => SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: canStart
              ? () {
                  HapticFeedback.mediumImpact();
                  _start();
                }
              : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            disabledBackgroundColor: Colors.grey.shade300,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: _starting
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  AppStrings.safetyTimerStart,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
        ),
      );

  Widget _noContacts() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.person_off_outlined,
                color: Colors.grey.shade400,
                size: 56,
              ),
              const SizedBox(height: 16),
              const Text(
                AppStrings.safetyTimerNoContacts,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 18),
              ElevatedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text(
                  AppStrings.back,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

// ── Scheduled Check-in tab ──────────────────────────────────────────────
// Future-time + grace-window picker + same contact picker. On submit
// creates a session and schedules a local notification; pops back
// to Home with a "Check-in set for X" toast.
class _ScheduledCheckInTab extends ConsumerStatefulWidget {
  const _ScheduledCheckInTab({required this.enabled});
  final bool enabled;
  @override
  ConsumerState<_ScheduledCheckInTab> createState() =>
      _ScheduledCheckInTabState();
}

class _ScheduledCheckInTabState extends ConsumerState<_ScheduledCheckInTab> {
  DateTime? _scheduledFor;
  int _graceSeconds = 30;
  ContactModel? _selectedContact;
  final TextEditingController _noteCtrl = TextEditingController();
  bool _scheduling = false;

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _schedule() async {
    final contact = _selectedContact;
    final at = _scheduledFor;
    if (contact == null || at == null || _scheduling) return;
    setState(() => _scheduling = true);
    try {
      final actions = ref.read(sessionActionsProvider);
      final note = _noteCtrl.text.trim();
      final session = await actions.startScheduledCheckIn(
        contact: contact,
        scheduledFor: at,
        graceSeconds: _graceSeconds,
        note: note.isEmpty ? null : note,
      );

      // Schedule the local notification. Fire-and-forget so the
      // screen doesn't block on the plugin channel call.
      await ScheduledNotificationsService().scheduleCheckIn(
        sessionId: session.sessionId,
        fireAt: at,
        ownerName: session.ownerName,
      );

      if (!mounted) return;
      safePop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${AppStrings.scheduledConfirmToastPrefix}'
            '${_formatClock(at)}',
          ),
          backgroundColor: AppColors.success,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not schedule: $e'),
          backgroundColor: AppColors.sos,
        ),
      );
    } finally {
      if (mounted) setState(() => _scheduling = false);
    }
  }

  String _formatClock(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return _disabled();

    final uid = ref.watch(currentUidProvider);
    final contactsAsync = uid.isEmpty
        ? const AsyncValue<List<ContactModel>>.data(<ContactModel>[])
        : ref.watch(userContactsProvider(uid));

    return contactsAsync.when(
      loading: () => const Center(
        child: CircularProgressIndicator(
          color: AppColors.primary,
          strokeWidth: 2.5,
        ),
      ),
      error: (_, _) => Center(
        child: Text(
          AppStrings.error,
          style: const TextStyle(fontFamily: 'Poppins'),
        ),
      ),
      data: (contacts) {
        final real = contacts
            .where((c) =>
                !c.uid.startsWith('qr_contact_') &&
                !c.uid.startsWith('nfc_') &&
                !c.uid.contains('/') &&
                c.uid.isNotEmpty)
            .toList();
        if (real.isEmpty) return _noContacts();
        return _form(real);
      },
    );
  }

  Widget _form(List<ContactModel> contacts) {
    final canSchedule = _selectedContact != null &&
        _scheduledFor != null &&
        !_scheduling;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _intro(),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.scheduledAt),
          const SizedBox(height: 10),
          _timeChips(),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.scheduledGrace),
          const SizedBox(height: 10),
          _graceChips(),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.safetyTimerPickContact),
          const SizedBox(height: 10),
          _contactList(contacts),
          const SizedBox(height: 20),
          _sectionLabel(AppStrings.safetyTimerNote),
          const SizedBox(height: 8),
          _noteInput(),
          const SizedBox(height: 32),
          _scheduleButton(canSchedule: canSchedule),
        ],
      ),
    );
  }

  Widget _intro() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.primary.withValues(alpha: 0.18),
          ),
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.alarm_rounded, color: AppColors.primary, size: 22),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Pick a future time. We\'ll send a local notification even if your phone is locked.',
                style: TextStyle(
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

  Widget _timeChips() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _presetChip(
          label: AppStrings.scheduledPreset1h,
          selected: _isPresetMatch(_scheduledFor, _inOneHour()),
          onTap: () => setState(() => _scheduledFor = _inOneHour()),
        ),
        _presetChip(
          label: AppStrings.scheduledPreset9am,
          selected: _isPresetMatch(_scheduledFor, _tomorrow9am()),
          onTap: () => setState(() => _scheduledFor = _tomorrow9am()),
        ),
        _presetChip(
          label: AppStrings.scheduledPresetCustom,
          selected: _scheduledFor != null &&
              !_isPresetMatch(_scheduledFor, _inOneHour()) &&
              !_isPresetMatch(_scheduledFor, _tomorrow9am()),
          onTap: _pickCustomTime,
        ),
      ],
    );
  }

  DateTime _inOneHour() {
    final now = DateTime.now();
    final t = now.add(const Duration(hours: 1));
    return DateTime(t.year, t.month, t.day, t.hour, t.minute);
  }

  DateTime _tomorrow9am() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9, 0);
    return tomorrow;
  }

  bool _isPresetMatch(DateTime? a, DateTime b) {
    if (a == null) return false;
    return a.year == b.year &&
        a.month == b.month &&
        a.day == b.day &&
        a.hour == b.hour &&
        a.minute == b.minute;
  }

  Future<void> _pickCustomTime() async {
    final now = DateTime.now();
    final initial = _scheduledFor ?? _inOneHour();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now,
      lastDate: now.add(_kScheduledMaxLead),
    );
    if (pickedDate == null) return;
    if (!mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (pickedTime == null) return;
    final picked = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
    if (picked.isBefore(now.add(_kScheduledMinLead))) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.scheduledTooSoon)),
      );
      return;
    }
    if (picked.isAfter(now.add(_kScheduledMaxLead))) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.scheduledTooFar)),
      );
      return;
    }
    setState(() => _scheduledFor = picked);
  }

  Widget _graceChips() {
    Widget chip(int seconds, String label) => _presetChip(
          label: label,
          selected: _graceSeconds == seconds,
          onTap: () => setState(() => _graceSeconds = seconds),
        );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        chip(15, AppStrings.scheduledGrace15),
        chip(30, AppStrings.scheduledGrace30),
        chip(60, AppStrings.scheduledGrace60),
      ],
    );
  }

  Widget _presetChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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

  Widget _contactList(List<ContactModel> contacts) {
    return Container(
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
      child: Column(
        children: [
          for (int i = 0; i < contacts.length; i++) ...[
            if (i > 0) _divider(),
            _contactRow(contacts[i]),
          ],
        ],
      ),
    );
  }

  Widget _divider() => Divider(
        height: 1,
        thickness: 1,
        color: AppColors.border,
        indent: 56,
      );

  Widget _contactRow(ContactModel c) {
    final selected = _selectedContact?.uid == c.uid;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _selectedContact = c);
      },
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor:
                  AppColors.primary.withValues(alpha: 0.12),
              child: Text(
                c.name.isEmpty ? '?' : c.name[0].toUpperCase(),
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.name,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (c.phoneNumber.isNotEmpty)
                    Text(
                      c.phoneNumber,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.grey.shade500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected ? AppColors.primary : Colors.grey.shade300,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  Widget _noteInput() => TextField(
        controller: _noteCtrl,
        maxLength: 80,
        style: const TextStyle(fontFamily: 'Poppins', fontSize: 13),
        decoration: InputDecoration(
          hintText: AppStrings.safetyTimerNoteHint,
          hintStyle: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 12,
            color: Colors.grey.shade400,
          ),
          filled: true,
          fillColor: Colors.white,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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

  Widget _scheduleButton({required bool canSchedule}) => SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: canSchedule
              ? () {
                  HapticFeedback.mediumImpact();
                  _schedule();
                }
              : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            disabledBackgroundColor: Colors.grey.shade300,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: _scheduling
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  AppStrings.safetyTimerSchedule,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
        ),
      );

  Widget _disabled() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline_rounded,
                color: Colors.grey.shade400,
                size: 56,
              ),
              const SizedBox(height: 16),
              const Text(
                AppStrings.scheduledDisabledHint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _noContacts() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.person_off_outlined,
                color: Colors.grey.shade400,
                size: 56,
              ),
              const SizedBox(height: 16),
              const Text(
                AppStrings.safetyTimerNoContacts,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      );
}

// ── Local helper ────────────────────────────────────────────────────────
// Local "fire-and-forget" so the OneSignal push doesn't pile up on
// the async event loop from the UI isolate.
void unawaitedFire(Future<bool> future) {
  future.then((_) {}, onError: (Object e, StackTrace st) {
    debugPrint('[SafetyTimerSetup] push failed: $e');
  });
}

/// `scheduledCheckInEnabledProvider` now lives in
/// `lib/providers/scheduled_checkin_provider.dart` (Riverpod 3.x
/// dropped `StateProvider` in favour of `NotifierProvider`).
