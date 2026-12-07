// lib/presentation/privacy/privacy_permissions_screen.dart
//
// Full Privacy & Permissions Screen
// ────────────────────────────────
// Features:
//   - Granular permission toggles:
//       • Shake Detection on/off
//       • Background Tracking on/off
//       • NFC Visibility on/off
//       • Voice Trigger on/off (Phase 7 — gates mic + YAMNet +
//         enables the direct-fire SOS bypass on a high-confidence
//         keyword hit)
//   - Auto session timeout picker
//   - Location accuracy level picker
//   - Privacy policy link
//   - Data is saved to SharedPreferences via RiskDetectionService
//
// All toggles are local-only (SharedPreferences) — not sent to Firestore
// to keep privacy truly local.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../../core/navigation/safe_nav.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../data/services/risk_detection_service.dart';
import 'custom_keyword_enrollment_screen.dart';

class PrivacyPermissionsScreen extends StatefulWidget {
  const PrivacyPermissionsScreen({super.key});

  @override
  State<PrivacyPermissionsScreen> createState() => _PrivacyPermissionsScreenState();
}

class _PrivacyPermissionsScreenState extends State<PrivacyPermissionsScreen> {
  final _risk = RiskDetectionService();

  bool _shakeDetection  = true;
  bool _backgroundTrack = false;
  bool _nfcVisibility   = true;
  // Phase 7 — voice-trigger opt-in. Drives the mic + YAMNet gate
  // and the direct-fire SOS bypass in RiskDetectionService.
  bool _voiceTrigger    = false;
  // Tier 1.2 — discreet triggers. Opt-in gate for the volume-down
  // 5-press combo; mirrors the shake-to-SOS consent pattern.
  bool _discreetTriggers = false;
  // Tier 2 — Fall Detection opt-in. Drives the motion-collector →
  // fall-detector pipeline. Default off so consent is explicit.
  bool _fallDetection = false;
  // Tier 1 — Scheduled Check-in (Safety Timer) opt-in. Default
  // on so the feature is visible; user can disable to skip the
  // OS-level alarm-scheduling permission prompts.
  bool _scheduledCheckIn = true;
  // Custom keyword — the user's typed 5th voice-trigger word.
  // Free-form (any non-empty string) — the user can pick whatever
  // safety word fits their phrasing. Persisted in
  // SharedPreferences; the in-memory controller text is the
  // authoritative UI value.
  final TextEditingController _customKeywordController =
      TextEditingController();
  // True if the user has enrolled their voice for the current
  // custom keyword. Drives the "Enrolled" check-mark badge in the
  // card and the "Re-enroll" button label.
  bool _customKeywordEnrolled = false;
  int  _autoTimeoutMins = 120;
  int  _locationAccuracy = 1; // 0=low, 1=high

  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  @override
  void dispose() {
    _customKeywordController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final prefs = await _risk.loadPreferences();
    if (!mounted) return;
    setState(() {
      _shakeDetection   = prefs['shakeDetection']   as bool;
      _autoTimeoutMins  = prefs['autoTimeout']      as int;
      _locationAccuracy = prefs['locationAccuracy'] as int;
      _voiceTrigger     = prefs['voiceTriggerEnabled'] == true;
      // Two toggles that previously never round-tripped through
      // SharedPreferences. They now load on first build and stay
      // sticky across cold starts.
      _nfcVisibility    = prefs['nfcVisibility'] == true;
      _backgroundTrack  = prefs['backgroundTracking'] == true;
      // Tier 1.2 — discreet triggers load. Default off so consent
      // is explicit; the risk service also hydrates its own
      // _discreetTriggersEnabled flag in loadPreferences().
      _discreetTriggers = prefs['discreetTriggersEnabled'] == true;
      // Tier 2 — fall detection opt-in (default off).
      _fallDetection = prefs['fallDetectionEnabled'] == true;
      // Tier 1 — Scheduled Check-in (default on).
      _scheduledCheckIn = prefs['scheduledCheckInEnabled'] != false;
      // Custom keyword load — defaults to 'save' if absent or invalid.
      final custom = prefs['customKeyword'] as String? ?? 'save';
      _customKeywordController.text = custom;
      // Enrollment flag — async-checked so the UI flips once the
      // recogniser's Hive box answers. Safe to leave false until
      // the check returns; the user just sees the button label
      // transition from "Enroll" to "Re-enroll".
      unawaited(_refreshEnrollmentFlag(custom));
      _loading = false;
    });
  }

  Future<void> _savePrefs() async {
    await _risk.savePreferences(
      shakeDetectionEnabled: _shakeDetection,
      autoTimeoutMinutes:      _autoTimeoutMins,
      locationAccuracyLevel:  _locationAccuracy,
      voiceTriggerEnabled:    _voiceTrigger,
      nfcVisibility:          _nfcVisibility,
      backgroundTracking:     _backgroundTrack,
      discreetTriggersEnabled: _discreetTriggers,
      fallDetectionEnabled:   _fallDetection,
      scheduledCheckInEnabled: _scheduledCheckIn,
    );
  }

  /// Update [_customKeywordEnrolled] from the recogniser's
  /// Hive-backed `isEnrolled` check. Called once after
  /// loadPreferences() and after a successful enrollment so the
  /// card's "Re-enroll" / "Enroll" label + checkmark stay in sync.
  Future<void> _refreshEnrollmentFlag(String word) async {
    final isEnrolled = await _risk.isCustomKeywordEnrolled(word);
    if (!mounted) return;
    setState(() => _customKeywordEnrolled = isEnrolled);
  }

  /// Toggle the Voice Trigger opt-in. On enable we (a) ask for the
  /// OS mic permission, (b) persist the choice, (c) update the
  /// risk-detection service so its gate flips immediately, and (d)
  /// if a monitoring session is already running we open the mic
  /// right away. On disable we close the mic and stop audio scoring.
  Future<void> _onVoiceTriggerChanged(bool value) async {
    if (value) {
      final status = await Permission.microphone.request();
      if (!mounted) return;
      if (!status.isGranted) {
        if (status.isPermanentlyDenied) {
          _showPermDeniedDialog(AppStrings.voiceTrigger);
        }
        // Permission denied — leave the toggle off and persist the
        // previous (off) value so the UI stays consistent.
        return;
      }
      setState(() => _voiceTrigger = true);
      await _savePrefs();
      await _risk.setVoiceTriggerEnabled(true);
      // If the user is already on a screen that started risk
      // monitoring (e.g. Safety Status), open the mic now so the
      // "LISTENING" indicator isn't lying. startMonitoring() handles
      // the cold-start path on its own.
      if (_risk.isMonitoring) {
        await _risk.startAudioIfPermitted();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${AppStrings.voiceTrigger} enabled — listening for distress keywords',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: AppColors.success,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } else {
      setState(() => _voiceTrigger = false);
      await _savePrefs();
      await _risk.setVoiceTriggerEnabled(false);
      await _risk.stopAudio();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${AppStrings.voiceTrigger} disabled',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: AppColors.textSecondary,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }
  }

  Future<void> _requestPerm(Permission permission, String label) async {
    final status = await permission.request();
    if (!mounted) return;
    if (status.isGranted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label granted', style: const TextStyle(fontFamily: 'Poppins')),
          backgroundColor: AppColors.success,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    } else if (status.isPermanentlyDenied) {
      _showPermDeniedDialog(label);
    }
  }

  void _showPermDeniedDialog(String label) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('$label Permission', style: const TextStyle(fontFamily: 'Poppins', fontWeight: FontWeight.w700)),
        content: Text('Please enable $label permission in Settings.', style: const TextStyle(fontFamily: 'Poppins', fontSize: 14)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(fontFamily: 'Poppins')),
          ),
          ElevatedButton(
            onPressed: () { Navigator.pop(context); openAppSettings(); },
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            child: const Text('Open Settings', style: TextStyle(fontFamily: 'Poppins', color: Colors.white)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F3F8),
      appBar: _buildAppBar(),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary, strokeWidth: 3))
          : _buildBody(),
    );
  }

  AppBar _buildAppBar() => AppBar(
    backgroundColor: const Color(0xFFF4F3F8),
    elevation: 0,
    leading: GestureDetector(
      onTap: () => safePop(context),
      child: Container(
        margin: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha:0.06), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: const Icon(Icons.arrow_back_ios_new_rounded, size: 16, color: Color(0xFF1A1A2E)),
      ),
    ),
    title: const Text('Privacy & Permissions', style: TextStyle(fontFamily: 'Poppins', fontSize: 17, fontWeight: FontWeight.w700, color: Color(0xFF1A1A2E))),
    centerTitle: true,
  );

  Widget _buildBody() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeaderCard(),
          const SizedBox(height: 16),
          _buildSectionTitle('CORE SAFETY FEATURES'),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.vibration_rounded,
            title: 'Shake Detection',
            subtitle: 'Automatically triggers SOS when violent shake detected',
            value: _shakeDetection,
            onChanged: (v) { setState(() => _shakeDetection = v); _savePrefs(); },
          ),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.location_on_rounded,
            title: 'Location Sharing',
            subtitle: 'Required for NFC pairing and live session tracking',
            value: true,
            onChanged: (v) { if (!v) _requestPerm(Permission.locationWhenInUse, 'Location'); },
          ),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.nfc_rounded,
            title: 'NFC Visibility',
            subtitle: 'Required to pair with wearables and smart jewellery',
            value: _nfcVisibility,
            onChanged: (v) { setState(() => _nfcVisibility = v); _savePrefs(); },
          ),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.mic_rounded,
            title: AppStrings.voiceTrigger,
            subtitle: AppStrings.voiceTriggerBody,
            value: _voiceTrigger,
            onChanged: _onVoiceTriggerChanged,
          ),
          // "Test voice trigger" buttons — let the user verify
          // the model → debounce → SOS dispatch pipeline without
          // having to actually speak. Each button injects a
          // synthesised softmax into the AudioCollector that
          // matches one of the four trained keywords. The 2-of-3
          // debounce gate fills deterministically so a single tap
          // produces the same downstream behaviour as saying the
          // word out loud three times.
          const SizedBox(height: 4),
          _buildTestVoiceTriggerCard(),
          const SizedBox(height: 8),
          // Custom voice keyword — the 5th trigger word. Defaults
          // to help/danger/stop; the user picks one extra word
          // from a curated list of 5 options. Re-wires the audio
          // collector's label set so the live keyword scores
          // widget and SOS bypass both follow the choice.
          _buildCustomKeywordCard(),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.volume_down_rounded,
            // Tier 1.2 — Discreet additional triggers. Press
            // volume-down 5 times within 3 s to fire SOS even when
            // the app is locked or backgrounded (Android only —
            // iOS requires private API hooks for this). Snackbar
            // confirms the toggle so the user understands they're
            // arming a 5-press shortcut.
            title: AppStrings.discreetTriggers,
            subtitle: AppStrings.discreetTriggersBody,
            value: _discreetTriggers,
            onChanged: (v) async {
              setState(() => _discreetTriggers = v);
              await _risk.setDiscreetTriggersEnabled(v);
              await _savePrefs();
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    v
                        ? 'Discreet triggers on — press volume-down 5× in 3s to fire SOS'
                        : 'Discreet triggers off',
                    style: const TextStyle(fontFamily: 'Poppins'),
                  ),
                  backgroundColor:
                      v ? AppColors.success : AppColors.textSecondary,
                  behavior: SnackBarBehavior.floating,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          // Tier 2 — Fall Detection. Uses the motion-collector
          // pipeline already running when monitoring is on; the
          // detector compares impact magnitude against 3-second
          // stillness and pushes the existing safety-timer countdown
          // on a confirmed fall. Reuses the Walk-Active UI for the
          // 30-second "I'm safe" prompt so we don't duplicate UX.
          _buildToggleCard(
            icon: Icons.health_and_safety_rounded,
            title: 'Fall Detection',
            subtitle: 'Detects a possible fall (impact + stillness) and gives you 30 seconds to confirm you are OK',
            value: _fallDetection,
            onChanged: (v) async {
              setState(() => _fallDetection = v);
              await _risk.setFallDetectionEnabled(v);
              await _savePrefs();
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    v
                        ? 'Fall Detection on — we will alert contacts automatically if a fall is confirmed'
                        : 'Fall Detection off',
                    style: const TextStyle(fontFamily: 'Poppins'),
                  ),
                  behavior: SnackBarBehavior.floating,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          // Tier 1 — Scheduled Check-in (Safety Timer). Gates the
          // Scheduled Check-in tab on the Safety Timer setup
          // screen.
          _buildToggleCard(
            icon: Icons.alarm_rounded,
            title: 'Scheduled Check-in',
            subtitle: 'Schedule a future check-in. We\'ll send a local notification at that time even if the app is closed.',
            value: _scheduledCheckIn,
            onChanged: (v) async {
              setState(() => _scheduledCheckIn = v);
              await _risk.setScheduledCheckInEnabled(v);
              await _savePrefs();
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    v
                        ? 'Scheduled Check-in on'
                        : 'Scheduled Check-in off — the Scheduled tab on Safety Timer is hidden',
                    style: const TextStyle(fontFamily: 'Poppins'),
                  ),
                  behavior: SnackBarBehavior.floating,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              );
            },
          ),

          const SizedBox(height: 20),
          // Tier 1 — Offline SOS fallback. Always on; no toggle.
          // Copy explains to the user what happens when their
          // device is in airplane mode or has cellular signal
          // but no data. Pinned above the APP PREFERENCES section
          // so it sits with the other always-on safety features
          // (discreet triggers, fall detection).
          _buildInfoCard(
            icon: Icons.cloud_off_rounded,
            title: AppStrings.offlineSosPrivacyTitle,
            body: AppStrings.offlineSosPrivacyBody,
          ),

          const SizedBox(height: 20),
          _buildSectionTitle('APP PREFERENCES'),
          const SizedBox(height: 8),
          _buildTimeoutCard(),
          const SizedBox(height: 8),
          _buildAccuracyCard(),
          const SizedBox(height: 8),
          _buildToggleCard(
            icon: Icons.sync_rounded,
            title: 'Background Tracking',
            subtitle: 'Keep updating location even when app is in background',
            value: _backgroundTrack,
            // Was previously `setState` only — the toggle flicked
            // in-memory but never persisted and never affected
            // behaviour on the next launch.
            onChanged: (v) {
              setState(() => _backgroundTrack = v);
              _savePrefs();
            },
          ),

          const SizedBox(height: 20),
          _buildDataPolicyNote(),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildHeaderCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha:0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.primary.withValues(alpha:0.2)),
      ),
      child: Row(
        children: [
          Container(
            width: 48, height: 48,
            decoration: BoxDecoration(color: AppColors.primary.withValues(alpha:0.12), borderRadius: BorderRadius.circular(14)),
            child: const Icon(Icons.shield_rounded, color: AppColors.primary, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Your Safety, Your Privacy', style: TextStyle(fontFamily: 'Poppins', fontSize: 15, fontWeight: FontWeight.w700, color: Color(0xFF1A1A2E))),
                const SizedBox(height: 2),
                Text(
                  'TapGuard only accesses data needed to protect you in an emergency. We never sell your personal information.',
                  style: TextStyle(fontFamily: 'Poppins', fontSize: 12, color: Colors.grey.shade600, height: 1.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: TextStyle(fontFamily: 'Poppins', fontSize: 11, fontWeight: FontWeight.w700, color: Colors.grey.shade500, letterSpacing: 1.0),
      ),
    );
  }

  /// Non-interactive info card for always-on features (Offline
  /// SOS fallback, etc.). Mirrors the visual rhythm of
  /// [_buildToggleCard] minus the switch.
  Widget _buildInfoCard({
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: AppColors.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 11,
                    color: Colors.grey.shade500,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha:0.04), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Row(
        children: [
          Container(
            width: 44, height: 44,
            decoration: BoxDecoration(color: AppColors.primary.withValues(alpha:0.10), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: AppColors.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontFamily: 'Poppins', fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF1A1A2E))),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontFamily: 'Poppins', fontSize: 11, color: Colors.grey.shade500, height: 1.4)),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: AppColors.primary,
          ),
        ],
      ),
    );
  }

  Widget _buildTimeoutCard() {
    final options = [
      ('30 min', 30),
      ('1 hour', 60),
      ('2 hours', 120),
      ('4 hours', 240),
    ];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha:0.04), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(color: AppColors.warning.withValues(alpha:0.10), borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.timer_rounded, color: AppColors.warning, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Auto Session Timeout', style: TextStyle(fontFamily: 'Poppins', fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF1A1A2E))),
                    const SizedBox(height: 2),
                    Text('Sessions auto-expire after this duration', style: TextStyle(fontFamily: 'Poppins', fontSize: 11, color: Colors.grey.shade500)),
                  ],
                ),
              ),
              Text(
                _autoTimeoutMins < 60
                    ? '$_autoTimeoutMins min'
                    : '${(_autoTimeoutMins / 60).toStringAsFixed(0)} hour${_autoTimeoutMins >= 120 ? "s" : ""}',
                style: const TextStyle(fontFamily: 'Poppins', fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.warning),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: options.map((o) {
              final selected = _autoTimeoutMins == o.$2;
              return GestureDetector(
                onTap: () { setState(() => _autoTimeoutMins = o.$2); _savePrefs(); HapticFeedback.lightImpact(); },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: selected ? AppColors.warning.withValues(alpha:0.12) : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(50),
                    border: Border.all(color: selected ? AppColors.warning : Colors.transparent),
                  ),
                  child: Text(
                    o.$1,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: selected ? AppColors.warning : Colors.grey.shade600,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildAccuracyCard() {
    const options = [
      ('Low', 0),
      ('High', 1),
    ];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha:0.04), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(color: AppColors.info.withValues(alpha:0.10), borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.gps_fixed_rounded, color: AppColors.info, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Location Accuracy', style: TextStyle(fontFamily: 'Poppins', fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF1A1A2E))),
                    const SizedBox(height: 2),
                    Text('Higher accuracy uses more battery', style: TextStyle(fontFamily: 'Poppins', fontSize: 11, color: Colors.grey.shade500)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: options.map((o) {
              final selected = _locationAccuracy == o.$2;
              return GestureDetector(
                onTap: () { setState(() => _locationAccuracy = o.$2); _savePrefs(); HapticFeedback.lightImpact(); },
                child: Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  decoration: BoxDecoration(
                    color: selected ? AppColors.info.withValues(alpha:0.12) : Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(50),
                    border: Border.all(color: selected ? AppColors.info : Colors.transparent),
                  ),
                  child: Text(
                    o.$1,
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected ? AppColors.info : Colors.grey.shade600,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  /// Test card with three "trigger X" buttons. Lets the user
  /// verify the full voice-trigger pipeline end-to-end (model →
  /// debounce → KeywordHit → SOS dispatch) without speaking.
  /// Only shown when voice trigger is enabled — otherwise the
  /// dispatcher would silently swallow the injected hit.
  Widget _buildTestVoiceTriggerCard() {
    final enabled = _voiceTrigger;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: enabled
            ? AppColors.primary.withValues(alpha: 0.04)
            : Colors.grey.shade100,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: enabled
              ? AppColors.primary.withValues(alpha: 0.18)
              : Colors.grey.shade300,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.science_outlined,
                size: 16,
                color: enabled
                    ? AppColors.primary
                    : Colors.grey.shade500,
              ),
              const SizedBox(width: 6),
              Text(
                'Test voice trigger',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: enabled
                      ? AppColors.primary
                      : Colors.grey.shade600,
                  letterSpacing: 0.4,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            enabled
                ? 'Simulate saying a distress keyword. Each button fills the 2-of-3 debounce window so the SOS pipeline fires just like a real spoken keyword.'
                : 'Enable Voice Trigger above to use this test panel.',
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: 11,
              color: Colors.grey.shade600,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _testButton(
                label: 'help',
                color: const Color(0xFFEF4444),
                enabled: enabled,
                onTap: () => _fireTestKeyword('help'),
              ),
              const SizedBox(width: 8),
              _testButton(
                label: 'stop',
                color: const Color(0xFFF59E0B),
                enabled: enabled,
                onTap: () => _fireTestKeyword('stop'),
              ),
              const SizedBox(width: 8),
              _testButton(
                label: 'danger',
                color: const Color(0xFF7C3AED),
                enabled: enabled,
                onTap: () => _fireTestKeyword('danger'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _testButton({
    required String label,
    required Color color,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: enabled ? color.withValues(alpha: 0.12) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: enabled
                  ? color.withValues(alpha: 0.55)
                  : Colors.grey.shade300,
              width: 1.2,
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: enabled ? color : Colors.grey.shade500,
                letterSpacing: 0.3,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Inject the test keyword into the audio pipeline. Wires a
  /// snackbar confirmation so the user sees immediate feedback
  /// that the test fired (the actual SOS dispatch is async and
  /// happens on the Safety Status screen).
  void _fireTestKeyword(String keyword) {
    try {
      _risk.debugTriggerTestKeyword(keyword);
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Test "$keyword" fired — SOS pipeline dispatched',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: const Color(0xFFEF4444),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Test failed: $e',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: Colors.black87,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }
  }

  /// Custom voice keyword card — a free-form TextField where the
  /// user types any word they want (their own safety word, just
  /// like `help` / `danger` / `stop`). After typing, they tap
  /// "Enroll" to record themselves saying it 3 times — the audio
  /// detector uses those samples as a template at runtime so it
  /// recognises the word even though the bundled keyword spotter
  /// model was trained on a fixed vocabulary.
  Widget _buildCustomKeywordCard() {
    final enabled = _voiceTrigger;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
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
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.info.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.record_voice_over_rounded,
                  color: AppColors.info,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Custom voice keyword',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1A1A2E),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      AppStrings.customKeywordBody,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 11,
                        color: Colors.grey.shade500,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Free-form input. The previous build exposed a curated
          // dropdown (save / run / fire / police / ambulance) but
          // the user asked (Sept 2026) to be able to type any
          // word — they want a personal safety word, not a menu.
          TextField(
            controller: _customKeywordController,
            enabled: enabled,
            style: const TextStyle(
              fontFamily: 'Poppins',
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Color(0xFF1A1A2E),
            ),
            decoration: InputDecoration(
              hintText: 'e.g. abracadabra',
              hintStyle: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 13,
                color: Colors.grey.shade400,
              ),
              filled: true,
              fillColor: enabled
                  ? AppColors.info.withValues(alpha: 0.06)
                  : Colors.grey.shade100,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: enabled
                      ? AppColors.info.withValues(alpha: 0.30)
                      : Colors.grey.shade300,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: enabled
                      ? AppColors.info.withValues(alpha: 0.30)
                      : Colors.grey.shade300,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: AppColors.info.withValues(alpha: 0.70),
                  width: 1.5,
                ),
              ),
              suffixIcon: _customKeywordEnrolled
                  ? Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Icon(
                        Icons.check_circle_rounded,
                        color: AppColors.success,
                        size: 22,
                      ),
                    )
                  : null,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
            ),
            textInputAction: TextInputAction.done,
            onChanged: enabled ? _onCustomKeywordTextChanged : null,
          ),
          const SizedBox(height: 8),
          // Enroll button. Disabled when the user hasn't typed a
          // word or when voice trigger is off. After enrollment
          // the button text flips to "Re-enroll" so the user can
          // refresh their templates if their voice changes (cold,
          // hoarse, etc.).
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: enabled &&
                          _customKeywordController.text.trim().isNotEmpty
                      ? () => _openEnrollmentScreen()
                      : null,
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    decoration: BoxDecoration(
                      color: enabled &&
                              _customKeywordController.text.trim().isNotEmpty
                          ? AppColors.info
                          : Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.mic_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _customKeywordEnrolled
                              ? 'Re-enroll voice'
                              : 'Enroll your voice',
                          style: const TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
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

  /// Persist the user's typed word and re-wire the live audio
  /// pipeline. The RiskDetectionService method handles prefs +
  /// audio collector updates in one call. Also resets the
  /// enrolled flag because the user typed a new label — any
  /// existing voice templates are for a different word.
  Future<void> _onCustomKeywordTextChanged(String word) async {
    final cleaned = word.trim();
    if (cleaned.isEmpty) return;
    try {
      await _risk.setCustomKeyword(cleaned);
      if (!mounted) return;
      setState(() {
        // Reset the enrolled flag — the user typed a new word, so
        // any previous voice templates are for a different label.
        _customKeywordEnrolled = false;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Custom keyword change failed: $e',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: Colors.black87,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }
  }

  /// Open the enrollment screen so the user can record 3 samples
  /// of themselves saying their custom word. The screen returns
  /// the captured samples (or null if the user cancelled).
  Future<void> _openEnrollmentScreen() async {
    final samples = await Navigator.of(context).push<List<Float32List>>(
      MaterialPageRoute(
        builder: (_) => CustomKeywordEnrollmentScreen(
          word: _customKeywordController.text.trim(),
        ),
      ),
    );
    if (samples == null || samples.isEmpty) return;
    try {
      await _risk.enrollCustomKeyword(
        _customKeywordController.text.trim(),
        samples,
      );
      if (!mounted) return;
      setState(() => _customKeywordEnrolled = true);
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.customKeywordSaved(
              _customKeywordController.text.trim(),
            ),
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: AppColors.success,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Enrollment failed: $e',
            style: const TextStyle(fontFamily: 'Poppins'),
          ),
          backgroundColor: Colors.black87,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }
  }

  Widget _buildDataPolicyNote() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha:0.04), blurRadius: 10, offset: const Offset(0, 2))],
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.lock_rounded, size: 18, color: AppColors.success),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'All data is end-to-end encrypted. We never sell your personal information to third parties.',
                  style: TextStyle(fontFamily: 'Poppins', fontSize: 12, color: Colors.grey.shade600, height: 1.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GestureDetector(
            onTap: () { /* TODO: open privacy policy URL */ },
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha:0.06),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Center(
                child: Text(
                  'View Privacy Policy',
                  style: TextStyle(fontFamily: 'Poppins', fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.primary),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
