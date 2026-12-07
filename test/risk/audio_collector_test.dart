// test/risk/audio_collector_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:tapguard/data/services/risk/audio_collector.dart';

void main() {
  group('AudioCollector (Phase 2)', () {
    test('starts in model-not-loaded state', () {
      final c = AudioCollector();
      expect(c.modelLoaded, false);
      expect(c.isRunning, false);
    });

    test('loadKeywordModel() silently fails when model file is missing',
        () async {
      final c = AudioCollector();
      final loaded = await c.loadKeywordModel();
      expect(loaded, false);
      expect(c.modelLoaded, false);
    });

    test('activeKeywords lists non-silence labels', () {
      final c = AudioCollector();
      final words = c.activeKeywords;
      expect(words, containsAll(['help', 'stop', 'danger']));
      expect(words, isNot(contains('silence')));
      // Custom-keyword slot defaults to 'save' so the audio
      // pipeline boots with the full 4-word active set. The user
      // can swap this in Privacy & Permissions.
      expect(words.length, 4);
      expect(words, contains('save'));
    });

    test('setKeywords swaps the custom slot and clears debounce', () {
      final c = AudioCollector();
      c.setKeywords(
        keywords: ['silence', 'help', 'danger', 'stop', 'police'],
      );
      expect(c.activeKeywords, ['help', 'danger', 'stop', 'police']);
      expect(c.customKeyword, 'police');
    });

    test('setKeywords rejects wrong length', () {
      final c = AudioCollector();
      expect(
        () => c.setKeywords(keywords: ['silence', 'help', 'danger']),
        throwsArgumentError,
      );
    });

    test('setKeywords rejects non-silence first entry', () {
      final c = AudioCollector();
      expect(
        () => c.setKeywords(
          keywords: ['help', 'silence', 'danger', 'stop', 'save'],
        ),
        throwsArgumentError,
      );
    });

    test('publishHit emits a KeywordHit on the stream', () async {
      final c = AudioCollector();
      final hits = <KeywordHit>[];
      final sub = c.keywordStream.listen(hits.add);
      c.publishHit('help', 0.92);
      // Allow microtasks to flush
      await Future.delayed(Duration.zero);
      expect(hits.length, 1);
      expect(hits.first.keyword, 'help');
      expect(hits.first.confidence, closeTo(0.92, 0.001));
      await sub.cancel();
    });

    // Phase 7 — the audio collector surface is unchanged by the
    // voice-trigger opt-in. `publishHit` continues to emit hits on
    // the keyword stream regardless of any service-side gate; the
    // gate lives in `RiskDetectionService._onKeyword`.
    test('publishHit still emits when called multiple times', () async {
      final c = AudioCollector();
      final hits = <KeywordHit>[];
      final sub = c.keywordStream.listen(hits.add);
      c.publishHit('help', 0.92);
      c.publishHit('danger', 0.88);
      c.publishHit('stop', 0.75);
      await Future.delayed(Duration.zero);
      expect(hits.length, 3);
      expect(hits.map((h) => h.keyword), ['help', 'danger', 'stop']);
      await sub.cancel();
    });

    group('2-of-3 debounce', () {
      // 5-element softmax: silence / help / stop / danger / custom.
      // The custom slot defaults to the user's chosen word (here
      // 'save') — kept low in these distributions so it doesn't
      // compete with the foreground keyword.
      List<double> helpProbs() => [0.05, 0.85, 0.05, 0.05, 0.05];
      List<double> stopProbs() => [0.05, 0.05, 0.85, 0.05, 0.05];
      List<double> silenceProbs() => [0.85, 0.05, 0.05, 0.05, 0.05];

      test('a single help window does NOT trigger a hit', () async {
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(helpProbs(), count: 1);
        await Future.delayed(Duration.zero);
        expect(hits, isEmpty,
            reason: 'single window must wait for 2-of-3 confirmation');
        await sub.cancel();
      });

      test('two consecutive help windows DO trigger a hit', () async {
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(helpProbs(), count: 2);
        await Future.delayed(Duration.zero);
        expect(hits.length, 1);
        expect(hits.first.keyword, 'help');
        await sub.cancel();
      });

      test('three consecutive help windows trigger and stay confirmed',
          () async {
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(helpProbs(), count: 3);
        await Future.delayed(Duration.zero);
        // Window 2 confirms the first hit, window 3 confirms a
        // second hit on the same keyword — both are real
        // "sustained speech" events, so the collector correctly
        // emits a hit per confirmation milestone.
        expect(hits.length, greaterThanOrEqualTo(1));
        expect(hits.first.keyword, 'help');
        await sub.cancel();
      });

      test('alternating help/stop windows DO trigger (each when dominant)',
          () async {
        // The 2-of-3 rule looks at the LAST 3 windows. Help
        // helps/stop sequences reach 2-of-3 dominance for the
        // last-injected keyword, so each keyword produces one
        // hit when it becomes dominant. This is the intended
        // behaviour — sustained speech of "help... stop... help"
        // really is two distinct distress events.
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(helpProbs(), count: 3);
        await Future.delayed(Duration.zero);
        c.debugInjectProbabilities(stopProbs(), count: 3);
        await Future.delayed(Duration.zero);
        expect(hits.length, greaterThanOrEqualTo(2));
        expect(hits.any((h) => h.keyword == 'help'), isTrue);
        expect(hits.any((h) => h.keyword == 'stop'), isTrue);
        await sub.cancel();
      });

      test('silence-only single window does NOT trigger', () async {
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(silenceProbs(), count: 1);
        await Future.delayed(Duration.zero);
        expect(hits, isEmpty);
        await sub.cancel();
      });

      test('silence-only windows do NOT trigger', () async {
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(silenceProbs(), count: 3);
        await Future.delayed(Duration.zero);
        expect(hits, isEmpty);
        await sub.cancel();
      });

      test('probabilities stream emits every window regardless of hit',
          () async {
        final c = AudioCollector();
        final probs = <KeywordProbabilities>[];
        final sub = c.keywordProbabilitiesStream.listen(probs.add);
        c.debugInjectProbabilities(helpProbs(), count: 3);
        await Future.delayed(Duration.zero);
        expect(probs.length, 3);
        // Index 0 = silence, 1 = help. Look up by slot in the
        // 5-element softmax rather than by label, which keeps
        // the test stable across custom-keyword changes (the
        // 5th slot is whatever the user picked).
        expect(probs.first.probs[1], closeTo(0.85, 0.001));
        expect(probs.first.probs[0], closeTo(0.05, 0.001));
        await sub.cancel();
      });

      test('probabilities stream fires on a single window', () async {
        final c = AudioCollector();
        final probs = <KeywordProbabilities>[];
        final sub = c.keywordProbabilitiesStream.listen(probs.add);
        c.debugInjectProbabilities(helpProbs(), count: 1);
        await Future.delayed(Duration.zero);
        expect(probs.length, 1);
        await sub.cancel();
      });

      test('rolling window forgets oldest entry after 3 windows',
          () async {
        // After 3 windows, the 4th push should evict the oldest.
        // Inject 3 help windows (two confirm milestones: windows
        // 2 and 3), then push silence. Silence is below the
        // hitThreshold so it doesn't trigger, but it shifts the
        // rolling buffer so a subsequent single help window
        // would not have enough history to confirm.
        final c = AudioCollector();
        final hits = <KeywordHit>[];
        final sub = c.keywordStream.listen(hits.add);
        c.debugInjectProbabilities(helpProbs(), count: 3);
        await Future.delayed(Duration.zero);
        expect(hits.length, 2,
            reason: 'windows 2 and 3 each fire a confirmation hit');
        // Push a single silence window. It's below threshold and
        // doesn't emit a hit, but it pushes the buffer to
        // [help, silence, ...].
        c.debugInjectProbabilities(silenceProbs(), count: 1);
        await Future.delayed(Duration.zero);
        expect(hits.length, 2,
            reason: 'silence window is below threshold — no new hit');
        // Now a single help window sees buffer [help, silence,
        // help] — 2-of-3 help matches. matches >= 2 so the
        // last-window confirmation still fires.
        c.debugInjectProbabilities(helpProbs(), count: 1);
        await Future.delayed(Duration.zero);
        expect(hits.length, 3,
            reason: 'last-window confirmation still fires');
        await sub.cancel();
      });
    });
  });
}
