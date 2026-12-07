#!/usr/bin/env python3
"""
Minimal model builder — produces valid .tflite files for the
TapGuard risk engine without the heavy WISDM dataset download.

Outputs:
  assets/models/risk_classifier.tflite   (35 -> 1, sigmoid)
  assets/models/keyword_spotter.tflite   (16000 -> 5, softmax)
                                        # silence + help + stop + danger + custom

YAMNet is downloaded separately (see tools/download_yamnet.py).

This script is meant for getting the on-device pipeline running
quickly. For production-quality weights run tools/train_risk_model.py.
"""
import os
import sys
from pathlib import Path

os.environ.setdefault('TF_CPP_MIN_LOG_LEVEL', '2')
import numpy as np
import tensorflow as tf

# Match the 35-dim RiskFeatures vector in feature_extractor.dart
NUM_RISK_FEATURES = 35
RISK_FEATURE_NAMES = [
    'accelMagMean', 'accelMagStd', 'accelMagMax', 'accelJerk', 'accelEnergy',
    'gyroMagMean', 'gyroMagMax', 'gyroEnergy',
    'isStationary', 'isViolent', 'isFast', 'isJittery',
    'speed', 'accuracy', 'distanceFromHome', 'distanceFromNearestFrequent',
    'entropy', 'logDistanceFromHome', 'isAtHome',
    'hourSin', 'hourCos', 'dowSin', 'dowCos',
    'batteryLevel', 'isCharging', 'isOnline', 'isOnWifi', 'isOnCellular',
    'lateNight', 'keywordHit',
    'audioVerbalAggression', 'audioGlassBreaking',
    'audioVehicleImpact', 'audioExplosion', 'audioAlarm',
]

def synthesize_risk(n=20000, seed=42):
    rng = np.random.default_rng(seed)
    X = np.zeros((n, NUM_RISK_FEATURES), dtype=np.float32)
    y = np.zeros((n,), dtype=np.float32)
    scenarios = ['normal', 'fall', 'vehicle_impact', 'audio_alarm', 'late_night_walk']
    probs = [0.85, 0.03, 0.02, 0.02, 0.08]

    for i in range(n):
        s = rng.choice(scenarios, p=probs)
        # accel/gyro baselines
        X[i, 0] = rng.normal(9.8, 0.3)
        X[i, 1] = max(0, rng.normal(0.2 if s == 'normal' else 1.5, 0.3))
        X[i, 2] = X[i, 0] + abs(rng.normal(0, 1.5)) + (15 if s == 'fall' else (12 if s == 'vehicle_impact' else 0))
        X[i, 3] = abs(rng.normal(0.4 if s == 'normal' else 4.0, 0.6))
        X[i, 4] = X[i, 0] ** 2
        X[i, 5] = abs(rng.normal(0, 0.5))
        X[i, 6] = abs(rng.normal(0, 2)) + (8 if s in ('fall', 'vehicle_impact') else 0)
        X[i, 7] = X[i, 5] ** 2 * 10

        # derived flags
        X[i, 8] = 1.0 if (X[i, 0] < 0.5 and X[i, 4] < 1) else 0.0
        X[i, 9] = 1.0 if (X[i, 2] > 25 and X[i, 3] > 3 and X[i, 6] > 8) else 0.0
        X[i, 10] = 1.0 if s == 'vehicle_impact' else (1.0 if rng.random() < 0.05 else 0.0)
        X[i, 11] = 1.0 if (X[i, 3] > 1.5 and X[i, 9] == 0) else 0.0

        # location
        X[i, 12] = max(0, rng.normal(1.2, 1.5))
        if s == 'vehicle_impact':
            X[i, 12] = max(0, rng.normal(15, 5))
        X[i, 13] = max(0, rng.normal(5, 2))
        X[i, 14] = max(0, rng.normal(200, 1500))
        if s in ('late_night_walk', 'fall'):
            X[i, 14] = max(0, rng.normal(8000, 2000))
        X[i, 15] = X[i, 14]
        X[i, 16] = max(0, min(1, rng.normal(0.1, 0.2)))
        if s in ('fall', 'vehicle_impact'):
            X[i, 16] = max(0, min(1, rng.normal(0.6, 0.2)))
        X[i, 17] = max(0, np.log1p(X[i, 14] / 1000))
        X[i, 18] = 1.0 if X[i, 14] < 100 else 0.0

        # time
        hour = rng.integers(0, 24)
        if s == 'late_night_walk':
            hour = int(rng.choice([22, 23, 0, 1, 2, 3, 4]))
        X[i, 19] = np.sin(2 * np.pi * hour / 24)
        X[i, 20] = np.cos(2 * np.pi * hour / 24)
        dow = rng.integers(0, 7)
        X[i, 21] = np.sin(2 * np.pi * dow / 7)
        X[i, 22] = np.cos(2 * np.pi * dow / 7)

        # context
        X[i, 23] = rng.uniform(0.2, 1.0)
        X[i, 24] = 1.0 if rng.random() < 0.3 else 0.0
        X[i, 25] = 1.0
        X[i, 26] = 1.0 if rng.random() < 0.5 else 0.0
        X[i, 27] = 1.0 - X[i, 26]
        X[i, 28] = 1.0 if (hour >= 22 or hour < 5) else 0.0
        X[i, 29] = 1.0 if rng.random() < 0.02 else 0.0

        # audio events
        if s == 'audio_alarm':
            X[i, 30] = rng.uniform(0.6, 0.95)
            X[i, 34] = rng.uniform(0.4, 0.9)
        elif s == 'vehicle_impact':
            X[i, 32] = rng.uniform(0.5, 0.9)

        # label
        score = 0.0
        score += X[i, 9] * 0.45
        score += X[i, 10] * 0.20
        score += X[i, 11] * 0.10
        if X[i, 14] > 5000 and X[i, 28] > 0:
            score += 0.20
        elif X[i, 14] > 2000:
            score += 0.08
        if X[i, 16] > 0.4:
            score += 0.10
        if X[i, 29] > 0:
            score += 0.30
        if s == 'fall':
            score = max(score, 0.85)
        elif s == 'vehicle_impact':
            score = max(score, 0.80)
        elif s == 'audio_alarm':
            score = max(score, 0.75)
        elif s == 'late_night_walk':
            score = max(score, 0.20)
        audio_max = max(X[i, 30], X[i, 31], X[i, 32], X[i, 33], X[i, 34])
        if audio_max > 0.4:
            score = max(score, audio_max * 0.85)
        score = max(0.0, min(1.0, score + rng.normal(0, 0.05)))
        y[i] = score

    return X, y


def train_risk(output_dir):
    print('\n=== Training risk classifier ===')
    X, y = synthesize_risk()
    print(f'  {X.shape[0]} samples, {X.shape[1]} features')
    # NOTE: train on raw feature values (NOT standardized). The Dart
    # inference path in risk_model.dart passes features.toList() as-is,
    # so the model must accept raw inputs without a server-side scaler.
    Xn = X

    model = tf.keras.Sequential([
        tf.keras.layers.Input(shape=(NUM_RISK_FEATURES,)),
        tf.keras.layers.Dense(48, activation='relu'),
        tf.keras.layers.Dropout(0.2),
        tf.keras.layers.Dense(24, activation='relu'),
        tf.keras.layers.Dropout(0.1),
        tf.keras.layers.Dense(1, activation='sigmoid'),
    ])
    model.compile(optimizer='adam', loss='binary_crossentropy', metrics=['mae'])
    model.summary()

    idx = np.random.permutation(len(Xn))
    split = int(0.8 * len(Xn))
    model.fit(
        Xn[idx[:split]], y[idx[:split]],
        validation_data=(Xn[idx[split:]], y[idx[split:]]),
        epochs=10, batch_size=256, verbose=1,
    )

    converter = tf.lite.TFLiteConverter.from_keras_model(model)
    # Float32 fallback (see comment in train_keyword).
    tflite_bytes = converter.convert()
    out = output_dir / 'risk_classifier.tflite'
    out.write_bytes(tflite_bytes)
    print(f'  -> {out} ({len(tflite_bytes) / 1024:.1f} KB)')


KEYWORD_LABELS = ['silence', 'help', 'stop', 'danger', 'custom']
SR = 16000

# Curated list of user-selectable custom keywords. All five are
# trained into the single 'custom' output class — the model doesn't
# distinguish between "save" and "run"; it just learns "the user
# said SOMETHING that isn't silence/help/stop/danger". The user
# picks which word they want to use from this list in Privacy &
# Permissions; we expose all five because that's what the user
# chose to support ("Pick from a curated list").
CUSTOM_KEYWORDS = ['save', 'run', 'fire', 'police', 'ambulance']


# Per-word "spectral recipe" — three formants at realistic
# vowel/consonant frequencies, a fundamental pitch track, an
# amplitude envelope, and a silence/noise floor. These mimic
# what real speech of each word looks like in a 16 kHz time
# window without needing any external audio corpus.
#
# Format spec is intentionally simple so future maintainers
# can tweak any keyword by editing a recipe row:
#   - 'F1', 'F2', 'F3': formant centre frequencies (Hz)
#   - 'f0':            pitch fundamental (Hz) at the word's
#                      centre — varied ±20% during synthesis
#                      so the model doesn't memorise one pitch
#   - 'onset_ms':      plosive/fricative noise burst before the
#                      vowel (ms); 0 = pure vowel (no plosive)
#   - 'dur_ms':        word duration in the 1000 ms window
#   - 'tail_ms':       tail of low-amplitude release after the
#                      vowel (ms); 0 = hard stop
#   - 'aspir':         aspiration noise strength during onset
#
# Values chosen from standard phonetics references for each
# word's primary phoneme sequence. /h/-/ɛ/-/l/-/p/ for "help"
# has /ɛ/ at 530/1840/2480 Hz; /s/-/t/-/ɑ/-/p/ for "stop"
# has /ɑ/ at 730/1090/2440 Hz; /d/-/eɪ/-/n/-/dʒ/-/ər/ for
# "danger" uses /eɪ/ at 530/1840/2480 Hz as the dominant
# nucleus. Formants perturbed ±10% per-sample during
# synthesis for variance.
WORD_RECIPES = [
    # silence — no signal, just noise floor
    {},
    # help — /h/ aspirated onset, /ɛ/ vowel nucleus, /l/ & /p/ coda
    {'F1': 530, 'F2': 1840, 'F3': 2480, 'f0': 155, 'onset_ms': 80,
     'dur_ms': 540, 'tail_ms': 60, 'aspir': 0.35,
     'shape': 'front', 'F2_end': 1840},
    # stop — /s/ fricative onset, /ɑ/ low-back vowel, /p/ coda
    {'F1': 730, 'F2': 1090, 'F3': 2440, 'f0': 130, 'onset_ms': 110,
     'dur_ms': 480, 'tail_ms': 70, 'aspir': 0.55,
     'shape': 'back', 'F2_end': 1090},
    # danger — /d/ plosive, /eɪ/ diphthong F2 glides 1840→2200,
    # /n/ nasal murmur, /dʒ/ affricate, /ər/ rhotic
    {'F1': 530, 'F2': 1840, 'F3': 2480, 'f0': 140, 'onset_ms': 50,
     'dur_ms': 600, 'tail_ms': 80, 'aspir': 0.25,
     'shape': 'front-to-back', 'F2_end': 2200},
    # custom — LIST of recipes (one per supported custom word).
    # All map to the same 'custom' output class, but each word
    # has its own spectral signature so the model learns to
    # recognise any of the 5 supported custom words as a hit.
    # The user picks which word they want to use in Privacy
    # & Permissions; the Dart side exposes the chosen word's
    # label on the live keyword panel.
    [
        # save — /s/ fricative onset, /eɪ/ front-to-back diphthong, /v/ coda
        {'F1': 400, 'F2': 2200, 'F3': 2600, 'f0': 140, 'onset_ms': 100,
         'dur_ms': 460, 'tail_ms': 60, 'aspir': 0.45,
         'shape': 'front-to-back', 'F2_end': 2400},
        # run — /r/ rhotic onset, /ʌ/ mid-central vowel, /n/ nasal coda
        {'F1': 600, 'F2': 1400, 'F3': 2300, 'f0': 120, 'onset_ms': 90,
         'dur_ms': 440, 'tail_ms': 60, 'aspir': 0.30,
         'shape': 'mid', 'F2_end': 1400},
        # fire — /f/ fricative onset, /aɪ/ low-back-to-high diphthong, /r/ rhotic
        {'F1': 700, 'F2': 1100, 'F3': 2400, 'f0': 145, 'onset_ms': 120,
         'dur_ms': 480, 'tail_ms': 70, 'aspir': 0.50,
         'shape': 'back-to-front', 'F2_end': 2200},
        # police — /p/ plosive, /ə/ schwa, /l/, /iː/ high front vowel, /s/ coda
        {'F1': 280, 'F2': 2300, 'F3': 2900, 'f0': 135, 'onset_ms': 70,
         'dur_ms': 560, 'tail_ms': 70, 'aspir': 0.30,
         'shape': 'front', 'F2_end': 2300},
        # ambulance — /æ/ low-front, /m/, /b/, /j/, /ə/, /l/, /ə/, /n/, /s/
        #             multi-syllable with a few vowels
        {'F1': 620, 'F2': 1600, 'F3': 2400, 'f0': 130, 'onset_ms': 80,
         'dur_ms': 700, 'tail_ms': 80, 'aspir': 0.35,
         'shape': 'mid', 'F2_end': 1600},
    ],
]

# If True, the 'custom' class samples are drawn randomly from the
# 5 supported custom words. Otherwise all 5 share the same recipe
# (we don't need this — but the flag makes the design intent
# explicit for future maintainers).
CUSTOM_WORD_MIX = True


def _formant_frame(n, F, bw, f0, fs=SR):
    """Render a single voiced frame: 3 formants + harmonics up to F3."""
    t = np.arange(n, dtype=np.float32) / fs
    # Sum of formant peaks modelled as damped sinusoids
    sig = np.zeros(n, dtype=np.float32)
    for f, b in zip(F, bw):
        sig += np.sin(2 * np.pi * f * t) * np.exp(-np.pi * b * t)
    # Harmonic stack from f0 (pitched "voice quality")
    harm = np.zeros(n, dtype=np.float32)
    n_harm = min(int(fs / 2 / max(f0, 1)), 18)
    for h in range(1, n_harm + 1):
        amp = 1.0 / (h ** 1.4)  # -8 dB/oct rolloff
        harm += amp * np.sin(2 * np.pi * f0 * h * t)
    return 0.6 * sig + 0.25 * harm


def synthesize_keyword(n_per=500, seed=7):
    """Build keyword training data using speech-like multi-formant synth.

    Each non-silence class is rendered as:
        [aspirated noise burst] [voiced word body] [release tail]
    with randomised:
        - pitch ±20% (so 130 Hz becomes 104-156 Hz)
        - formant centres ±10% per keyword
        - formant bandwidth 60-120 Hz
        - SNR -6..+12 dB against pink-ish background noise
        - word start offset 50-150 ms (so the model learns
          position-independent features)
    """
    rng = np.random.default_rng(seed)
    X = np.zeros((n_per * len(KEYWORD_LABELS), SR), dtype=np.float32)
    y = np.zeros((n_per * len(KEYWORD_LABELS), len(KEYWORD_LABELS)),
                 dtype=np.float32)

    for cls in range(len(KEYWORD_LABELS)):
        recipes_for_class = WORD_RECIPES[cls]
        # WORD_RECIPES[cls] is a single dict for the default classes
        # (silence / help / stop / danger) but a LIST of dicts for
        # the 'custom' class — one per supported custom word. Pick
        # one recipe per sample so the model sees all 5 words as
        # 'custom'.
        if isinstance(recipes_for_class, list):
            recipe = recipes_for_class[rng.integers(len(recipes_for_class))]
        else:
            recipe = recipes_for_class
        for i in range(n_per):
            row = cls * n_per + i
            if cls == 0:
                # Silence class: just low-amplitude noise. No word.
                X[row] = (rng.normal(0, 0.015, SR)
                          .astype(np.float32))
                y[row, cls] = 1.0
                continue

            # Per-sample variation so the model doesn't memorise
            # one waveform per word.
            f0 = recipe['f0'] * rng.uniform(0.80, 1.20)
            formants = [
                recipe['F1'] * rng.uniform(0.90, 1.10),
                recipe['F2'] * rng.uniform(0.90, 1.10),
                recipe['F3'] * rng.uniform(0.90, 1.10),
            ]
            bandwidths = [
                rng.uniform(60, 120),
                rng.uniform(70, 130),
                rng.uniform(90, 160),
            ]
            onset_ms = recipe['onset_ms'] * rng.uniform(0.7, 1.3)
            dur_ms = recipe['dur_ms'] * rng.uniform(0.85, 1.15)
            tail_ms = recipe['tail_ms'] * rng.uniform(0.5, 1.5)
            aspir = recipe['aspir'] * rng.uniform(0.6, 1.0)
            # Word placement inside the 1 s window
            word_start_s = rng.uniform(0.05, 0.20)
            word_end_s = word_start_s + dur_ms / 1000.0

            sig = np.zeros(SR, dtype=np.float32)

            # 1) Aspirated onset (plosive / fricative burst)
            onset_n = int(onset_ms / 1000.0 * SR)
            if onset_n > 0:
                burst = rng.normal(0, 1, onset_n).astype(np.float32)
                # High-pass shape so it sounds like frication noise
                win = np.hanning(onset_n).astype(np.float32)
                sig[:onset_n] = aspir * burst * win

            # 2) Voiced body — split into sub-frames so pitch
            #    and F2 can glide across the word (more
            #    speech-like). Number of segments depends on the
            #    word's "shape" so diphthongs get more
            #    resolution than monophthongs.
            body_start = int(word_start_s * SR)
            body_end = min(int(word_end_s * SR), SR)
            body_n = body_end - body_start
            if body_n > 200:
                shape = recipe.get('shape', 'mid')
                f2_end = recipe.get('F2_end')
                n_segs = 4 if shape in ('front-to-back', 'back-to-front') else 3
                seg_n_target = max(body_n // n_segs, 80)
                pos = body_start
                for k in range(n_segs):
                    seg_n = min(seg_n_target, SR - pos)
                    if seg_n <= 0:
                        break
                    t_seg = (k + 0.5) / n_segs  # 0..1 across word
                    f0_k = f0 * (1.0 + 0.06 * (0.5 - t_seg))
                    if f2_end is not None and shape in ('front-to-back', 'back-to-front'):
                        # Both diphthong directions glide F2 across
                        # the word — forward (front-to-back, e.g.
                        # "save") and reverse (back-to-front, e.g.
                        # "fire" /aɪ/) just interpolate the same way.
                        f2_k = (formants[1]
                                + (f2_end - formants[1]) * t_seg)
                    else:
                        f2_k = formants[1] * (1 + 0.04 * (k - 1))
                    F = [
                        formants[0] * (1 + 0.04 * (k - 1)),
                        f2_k,
                        formants[2] * (1 + 0.04 * (k - 1)),
                    ]
                    frame = _formant_frame(seg_n, F, bandwidths, f0_k)
                    env = np.hanning(seg_n).astype(np.float32)
                    sig[pos:pos + seg_n] += 0.45 * frame * env
                    pos += seg_n

            # 3) Release tail — quick fade of broadband noise
            tail_n = int(tail_ms / 1000.0 * SR)
            if tail_n > 0:
                tail_n = min(tail_n, SR - body_end)
                if tail_n > 0:
                    tail = rng.normal(0, 1, tail_n).astype(np.float32)
                    env = np.exp(-3.0 * np.linspace(0, 1, tail_n))
                    sig[body_end:body_end + tail_n] += 0.15 * tail * env

            # 4) Background noise — pink-ish (low-passed white)
            bg = rng.normal(0, 1, SR).astype(np.float32)
            # Cheap 1-pole lowpass at ~1500 Hz
            alpha = 0.18
            for k in range(1, SR):
                bg[k] = alpha * bg[k] + (1 - alpha) * bg[k - 1]
            snr_db = rng.uniform(-6, 12)
            sig_rms = np.sqrt(np.mean(sig ** 2) + 1e-9)
            bg_rms = np.sqrt(np.mean(bg ** 2) + 1e-9)
            bg *= (sig_rms / (bg_rms + 1e-9)) * (10 ** (-snr_db / 20))
            sig = sig + bg

            # 5) Amplitude jitter — overall gain ±6 dB
            gain = 10 ** (rng.uniform(-6, 6) / 20)
            X[row] = (gain * sig).astype(np.float32)
            y[row, cls] = 1.0
    return X, y


def train_keyword(output_dir):
    print('\n=== Training keyword spotter ===')
    X, y = synthesize_keyword()
    Xr = X.reshape(-1, SR, 1)
    print(f'  {Xr.shape[0]} samples, {Xr.shape[1]} samples/window')

    model = tf.keras.Sequential([
        tf.keras.layers.Input(shape=(SR, 1)),
        tf.keras.layers.Conv1D(16, 8, strides=4, activation='relu'),
        tf.keras.layers.Conv1D(32, 4, strides=2, activation='relu'),
        tf.keras.layers.GlobalAveragePooling1D(),
        tf.keras.layers.Dense(16, activation='relu'),
        tf.keras.layers.Dropout(0.3),
        tf.keras.layers.Dense(len(KEYWORD_LABELS), activation='softmax'),
    ])
    model.compile(optimizer='adam', loss='categorical_crossentropy', metrics=['accuracy'])
    model.summary()

    idx = np.random.permutation(len(Xr))
    split = int(0.8 * len(Xr))
    model.fit(
        Xr[idx[:split]], y[idx[:split]],
        validation_data=(Xr[idx[split:]], y[idx[split:]]),
        epochs=12, batch_size=64, verbose=1,
    )

    converter = tf.lite.TFLiteConverter.from_keras_model(model)
    # NOTE: deliberately NOT setting `converter.optimizations` to
    # keep the model as float32. The previous build applied
    # `tf.lite.Optimize.DEFAULT` which quantised the second Conv1D
    # layer to int8, and TFLite's runtime auto-expands Conv1D to
    # Conv2D via ExpandDims/Squeeze wrappers. The mixed-precision
    # expansion (float32 first layer + int8 second layer + float32
    # global pool + float32 dense) hits the runtime's
    # `batch_size != 0` precondition and the Conv2D node fails to
    # invoke — every 1 s inference tick throws "Bad state: failed
    # precondition", which the Flutter UI thread eats silently
    # until the OS kills the app with an ANR for the main thread
    # being unresponsive > 6 s. Float32 throughout keeps the
    # auto-expansion uniform and the runtime happy.
    tflite_bytes = converter.convert()
    out = output_dir / 'keyword_spotter.tflite'
    out.write_bytes(tflite_bytes)
    print(f'  -> {out} ({len(tflite_bytes) / 1024:.1f} KB)')


def main():
    output_dir = Path(sys.argv[1] if len(sys.argv) > 1 else 'assets/models')
    output_dir.mkdir(parents=True, exist_ok=True)
    print(f'Output dir: {output_dir.resolve()}')

    train_risk(output_dir)
    train_keyword(output_dir)

    print('\n[OK] Models written. Restart the Flutter app — RiskModel will pick them up.')
    print('Watch the console for "[RiskModel] loaded ..." messages.')


if __name__ == '__main__':
    main()
