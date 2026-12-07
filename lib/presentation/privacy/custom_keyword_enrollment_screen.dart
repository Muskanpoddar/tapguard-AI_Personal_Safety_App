// lib/presentation/privacy/custom_keyword_enrollment_screen.dart
//
// Voice enrollment for the free-form "custom" voice keyword.
//
// The user lands here from Privacy & Permissions after typing
// their safety word in the Custom Voice Keyword card. The screen
// guides them through recording 3 samples of themselves saying
// the word (1 second each at 16 kHz mono PCM, normalised to
// [-1, 1]). The samples are returned to the caller, which
// forwards them to [RiskDetectionService.enrollCustomKeyword] for
// template storage in Hive.
//
// Why we record rather than synthesize: arbitrary user-typed
// words (e.g. "abracadabra", "pineapple", "redblue") don't have
// hand-crafted spectral recipes in `tools/build_models_minimal.py`,
// so we can't synthesise training data for them. Recording the
// user's own voice gives us a guaranteed match for that user.
//
// UX flow:
//   1. Prompt: "Tap the mic and say '<word>' clearly."
//   2. Press-and-hold style record button — record one 1 s sample
//      at a time.
//   3. After 3 samples, the "Done" button enables. Tapping it
//      returns the 3 Float32Lists to the caller via Navigator.pop.
//   4. The caller forwards them to the recogniser for storage.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../../core/constants/app_colors.dart';

class CustomKeywordEnrollmentScreen extends StatefulWidget {
  /// The word the user typed in Privacy & Permissions. Shown in
  /// the prompt so the user remembers what to say.
  final String word;
  const CustomKeywordEnrollmentScreen({super.key, required this.word});

  @override
  State<CustomKeywordEnrollmentScreen> createState() =>
      _CustomKeywordEnrollmentScreenState();
}

class _CustomKeywordEnrollmentScreenState
    extends State<CustomKeywordEnrollmentScreen> {
  /// Number of samples we capture. Matches
  /// [CustomKeywordRecognizer.enrollmentSampleCount].
  static const int _targetSamples = 3;

  /// 16 kHz mono — same as the live AudioCollector so the templates
  /// are dimensionally compatible with the runtime matcher.
  static const int _sampleRate = 16000;

  /// Capture exactly one second per sample.
  static const Duration _recordDuration = Duration(seconds: 1);

  final AudioRecorder _recorder = AudioRecorder();
  final List<Float32List> _samples = [];
  StreamSubscription<Uint8List>? _streamSub;
  final List<int> _currentBuffer = [];
  bool _isRecording = false;

  bool get _canFinish => _samples.length >= _targetSamples;

  @override
  void dispose() {
    _streamSub?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  /// Record one 1-second sample. Uses `startStream` so we can
  /// slice exactly one window from the live PCM stream — the
  /// alternative (`start`/`stop` with a file path) is heavier and
  /// needs a temp file per sample.
  Future<void> _recordOne() async {
    if (_isRecording) return;
    final granted = await _recorder.hasPermission();
    if (!granted) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Microphone permission is required for enrollment.',
          ),
        ),
      );
      return;
    }
    setState(() {
      _isRecording = true;
      _currentBuffer.clear();
    });
    HapticFeedback.mediumImpact();
    final completer = Completer<Float32List>();
    try {
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: _sampleRate,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
        ),
      );
      _streamSub = stream.listen((bytes) {
        for (int i = 0; i + 1 < bytes.length; i += 2) {
          _currentBuffer.add(bytes[i] | (bytes[i + 1] << 8));
        }
      }, onError: (Object e) {
        if (!completer.isCompleted) completer.completeError(e);
      });
      // Capture for exactly 1 s then stop. A real user recording
      // could span more than 1 s, but trimming to one window
      // keeps the template compatible with the runtime matcher
      // (which expects 16 000 samples).
      await Future<void>.delayed(_recordDuration);
      try {
        if (await _recorder.isRecording()) {
          await _recorder.stop();
        }
      } catch (_) {/* best-effort */}
      await _streamSub?.cancel();
      _streamSub = null;
      final captured = Float32List(_currentBuffer.length);
      for (int i = 0; i < _currentBuffer.length; i++) {
        captured[i] = _currentBuffer[i] / 32768.0;
      }
      if (!completer.isCompleted) completer.complete(captured);
    } catch (e) {
      if (!completer.isCompleted) completer.completeError(e);
    }
    setState(() => _isRecording = false);
    try {
      final captured = await completer.future;
      if (captured.isEmpty) return;
      setState(() => _samples.add(captured));
      HapticFeedback.lightImpact();
    } catch (_) {
      // Swallow — the UI doesn't gain anything from showing
      // a per-sample error; the next attempt will retry.
    }
  }

  /// Discard the most recently captured sample. Useful if the
  /// user coughed, paused, or spoke the wrong word.
  void _undoLast() {
    if (_samples.isEmpty || _isRecording) return;
    setState(() => _samples.removeLast());
  }

  void _finish() {
    if (!_canFinish) return;
    Navigator.of(context).pop(List<Float32List>.from(_samples));
  }

  @override
  Widget build(BuildContext context) {
    final word = widget.word;
    return Scaffold(
      backgroundColor: const Color(0xFFF4F3F8),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF4F3F8),
        elevation: 0,
        leading: GestureDetector(
          onTap: () => Navigator.of(context).pop(),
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
            child: const Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 16,
              color: Color(0xFF1A1A2E),
            ),
          ),
        ),
        title: const Text(
          'Enroll voice keyword',
          style: TextStyle(
            fontFamily: 'Poppins',
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: Color(0xFF1A1A2E),
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _wordCard(word),
              const SizedBox(height: 16),
              _samplesCard(),
              const SizedBox(height: 16),
              _recordControls(),
              const Spacer(),
              _actionRow(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _wordCard(String word) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.20),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.record_voice_over_rounded,
              color: AppColors.primary,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Say this word clearly',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                    letterSpacing: 0.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '"$word"',
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Tap the mic and say the word out loud. '
                  'We need 3 clear samples so audio detection '
                  'can recognise you saying it.',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 11,
                    color: Color(0xFF1A1A2E),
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

  Widget _samplesCard() {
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
              const Text(
                'Samples recorded',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              const Spacer(),
              Text(
                '${_samples.length} / $_targetSamples',
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.info,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (int i = 0; i < _targetSamples; i++) ...[
                Expanded(child: _sampleSlot(i)),
                if (i < _targetSamples - 1) const SizedBox(width: 8),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _sampleSlot(int index) {
    final filled = index < _samples.length;
    return Container(
      height: 56,
      decoration: BoxDecoration(
        color: filled
            ? AppColors.success.withValues(alpha: 0.10)
            : Colors.grey.shade100,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: filled
              ? AppColors.success.withValues(alpha: 0.40)
              : Colors.grey.shade300,
        ),
      ),
      child: Center(
        child: Icon(
          filled
              ? Icons.check_rounded
              : (index == _samples.length && _isRecording
                  ? Icons.fiber_manual_record_rounded
                  : Icons.mic_none_rounded),
          color: filled
              ? AppColors.success
              : (index == _samples.length && _isRecording
                  ? AppColors.sos
                  : Colors.grey.shade500),
          size: 22,
        ),
      ),
    );
  }

  Widget _recordControls() {
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: _isRecording ||
                    _samples.length >= _targetSamples
                ? null
                : _recordOne,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                color: _isRecording || _samples.length >= _targetSamples
                    ? Colors.grey.shade300
                    : AppColors.sos,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _isRecording
                        ? Icons.fiber_manual_record_rounded
                        : Icons.mic_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _isRecording
                        ? 'Recording…'
                        : (_samples.length >= _targetSamples
                            ? 'All 3 captured'
                            : 'Record sample ${_samples.length + 1}'),
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: _samples.isEmpty || _isRecording ? null : _undoLast,
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: _samples.isEmpty || _isRecording
                  ? Colors.grey.shade100
                  : Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _samples.isEmpty || _isRecording
                    ? Colors.grey.shade300
                    : Colors.grey.shade400,
              ),
            ),
            child: Icon(
              Icons.undo_rounded,
              color: _samples.isEmpty || _isRecording
                  ? Colors.grey.shade500
                  : Colors.grey.shade700,
              size: 20,
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionRow() {
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: const Center(
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: GestureDetector(
            onTap: _canFinish ? _finish : null,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                color: _canFinish ? AppColors.success : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Center(
                child: Text(
                  'Save',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
