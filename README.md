# TapGuard

A Flutter personal-safety app with a real-time on-device AI risk engine. Users pair with trusted contacts over NFC or QR, share their location, and the app continuously evaluates their risk level — flagging falls, late-night deviations, audio distress, and route anomalies — with an SOS pipeline that still reaches contacts when the phone has no data.

**Status (Dec 2026):** `flutter analyze` clean · **311 tests passing** · `flutter build apk` green · Android primary, iOS build present.

---

## Feature tour

| Capability | Where it lives | How it behaves |
|---|---|---|
| **AI risk engine** | `lib/data/services/risk_detection_service.dart` | Multi-modal TFLite + heuristic + per-user baseline, evaluated every 2 s |
| **SOS dispatch** | `lib/data/services/sos/` | SMS + OneSignal push + Firestore notification per trusted contact, with an offline outbox |
| **Live session** | `lib/presentation/session/live_session_screen.dart` | Paired phone sees the other party's live location + a 2-minute check-in that auto-SOSes if unconfirmed |
| **Safety timer / scheduled check-in** | `lib/presentation/safety_timer/` | Live timer and a future check-in scheduled as a local notification (survives the app being closed) |
| **Emergency Help** | `lib/presentation/emergency_services/` | Country quick-dial helplines (9 presets) + live nearest police / hospital / pharmacy via OpenStreetMap Overpass |
| **Walk With Me** | session `kind='walk'` | Timer + "I arrived safely"; auto-SOS on expiry |
| **Fall detection** | `lib/data/services/risk/fall_detector.dart` | Impact (≥25 m/s²) followed by 3 s of stillness ⇒ confirmed ⇒ 30 s "I'm safe" countdown |
| **Shake to SOS** | `RiskDetectionService._onShakeDetected` | Accelerometer shake detection fires SOS directly |
| **Discreet trigger** | `lib/data/services/discreet_trigger_service.dart` | Volume-down ×5 within 3 s fires SOS (Android) |
| **Voice trigger + custom keyword** | `audio_collector.dart`, `custom_keyword_recognizer.dart` | On-device keyword spotter; the user can enrol **any** word plus their own voice for it |
| **Fake call** | `lib/presentation/fake_call/` | Full-screen incoming-call UI — a plausible way out of an uncomfortable situation |
| **Geofence** | `lib/presentation/geofence/` | Per-place arrival/departure alerts |
| **Contacts** | `lib/presentation/contacts/` | QR/NFC pairing, priority tiers (Emergency / P1 / P2 / P3), live last-seen, re-share location without re-pairing |

### Safety triggers

The three "discreet" ways to raise an alarm are grouped together in **Settings → Safety triggers** (and mirrored in **Privacy & Permissions**). Each one persists to SharedPreferences and takes effect immediately — no restart.

| Trigger | Mechanism | Scope |
|---|---|---|
| **Shake detection** | `ShakeDetector` on the accelerometer; one SOS per 5-minute latch window | Android + iOS |
| **Discreet trigger** | `MainActivity.dispatchKeyEvent` → `MethodChannel('tapguard/volume_keys')` → 5 volume-down presses in 3 s | **Android only**, and only while the app is in the foreground |
| **Fall detection** | `FallDetector` bound to the motion-window stream; impact + stillness ⇒ confirmed | Android + iOS |

> **Foreground-only is a platform limit, not an oversight.** `dispatchKeyEvent` only reaches us while the Activity has focus, so the volume combo cannot fire from the lock screen or another app. Intercepting volume keys in the background needs an AccessibilityService, which Play Store policy restricts. The in-app copy states this honestly.

---

## The AI risk engine

The engine evaluates risk using a **multi-modal TFLite model + hand-tuned heuristic + on-device personalisation** architecture.

### Signal flow

```
Raw sensors ──► Feature extractors ──► TFLite model ──► Personalization ──► Decision engine ──► RiskResult
  Accel/gyro       Motion features        risk [0,1]      User baseline        0.5·model + 0.3·anom
  GPS              Location features                        (Hive-persisted)      + 0.15·keyword
  Mic (16kHz)      Audio features                                               + 0.10·hard-rules
  Battery/Net/Time Context features
  Shake phone      Hard rules
```

### RiskResult shape (consumed by the rest of the app)

```dart
enum RiskLevel { low, medium, high }
class RiskResult {
  final RiskLevel level;
  final double score;                   // 0..1
  final Map<String, dynamic> factors;   // breakdown for the UI
  final DateTime evaluatedAt;
  final double modelScore;              // from TFLite
  final double anomalyScore;            // from the personal baseline
  final double keywordScore;            // from the audio keyword
  final double rulesScore;              // from hard rules
}
```

The Safety Status screen, SOS auto-trigger, and home tile all consume this single shape. The engine is fully decoupled from its consumers.

### Build phases

| Phase | What it adds |
|---|---|
| 1 — Foundation | Multi-modal collectors + heuristic + Hive. Works day 1 with no model. |
| 2 — TFLite integration | Real ML inference. A/B logging compares model vs heuristic. |
| 3 — Personalisation | Learns the user's frequent places + per-hour motion profile. On-device, persistent. |
| 4 — Custom fine-tuning | YAMNet audio events + user-feedback examples (I'm safe / SOS). |
| 5 — UI transparency | "Why this score?" card, status chip, Risk Insights screen. |
| 6 — Hardening | Battery profiling, model health monitor with automatic rollback. |
| 7 — Live session UX | QR-paired phones land on a combined map + 2-min check-in screen; auto-SOS fires if there's no check-in. |
| 8 — Re-shareable contacts | Contact tiles are tappable → live last-seen, share location, rename, priority, re-pair, remove. |
| 9 — Contacts tab | Dedicated `ContactsScreen` with search, filter chips, manual add, and a Pair FAB. |

### Tier 1 / Tier 2 — closing the Play-Store gap

| Tier | Feature | Notes |
|---|---|---|
| 1.A | **Emergency Help** | `helplines.dart` (IN/NP/US/GB/CA/AU/IE/NZ/EU), `emergency_services_service.dart` (Overpass queries across 5 mirrors, 10-min cache, haversine distance), country override persisted. Tap a CALL button → **SOS screen**; long-press → **dial that number only**. |
| 1.1 | **Walk With Me** | `SessionModel.kind='walk'`, auto-SOS on expiry, "I arrived safely". |
| 1.2 | **Discreet triggers** | 5 volume-down presses in 3 s. Android `MainActivity.kt` forwards `KEYCODE_VOLUME_DOWN` through `tapguard/volume_keys`. |
| 1.3 | **Fake call** | Singleton timer + full-screen incoming-call UI with ring pulses and vibration. |
| 1 — | **Offline SOS** | `sos_outbox.dart` (Hive) + `sos_outbox_retry_worker.dart` (in-process) + Android `ConnectivityChangeReceiver` (drains the queue the moment data returns). Closes the "no internet = nobody notified" hole. |
| 1 — | **Scheduled check-in** | `scheduled_notifications_service.dart` schedules an exact local alarm so the check-in fires even if the app is closed. |
| 2.6 | **Fall detection** | `fall_detector.dart` — pure state machine: impact @ `accelMagMax ≥ 25 m/s²`, then 3 still windows within 8 s ⇒ confirmed; 30 s cooldown. Confirmed events push the existing safety-timer countdown in `isFallAlert` mode. |
| 2 — | **Custom voice keyword** | Free-form typed word + 3-sample voice enrolment + cosine-similarity matcher. **No curated word list** — the user picks the phrase that fits their situation. |

---

## Repo layout

```
lib/
├── core/
│   ├── constants/          app_colors, app_strings, app_text_styles
│   ├── navigation/         safe_nav.dart (defensive pop / back button)
│   ├── routes/             app_routes.dart (every route + slide transition)
│   ├── theme/              app_theme.dart
│   └── utils/              contact_extensions, helpers, validators
├── data/
│   ├── constants/          helplines.dart (8 country presets)
│   ├── models/             User, Contact, Session, …
│   ├── services/
│   │   ├── risk/           the AI risk engine
│   │   │   ├── motion_collector.dart      accel + gyro @ 50 Hz → 1 s windows
│   │   │   ├── audio_collector.dart        mic → keyword spotter + YAMNet
│   │   │   ├── yamnet_worker.dart          YAMNet on a worker isolate
│   │   │   ├── custom_keyword_recognizer.dart  enrolment + cosine match
│   │   │   ├── location_collector.dart
│   │   │   ├── context_collector.dart      battery / network / time
│   │   │   ├── feature_extractor.dart      → 30-float vector
│   │   │   ├── risk_model.dart             TFLite wrapper + A/B vs heuristic
│   │   │   ├── user_baseline.dart          Hive-backed personalisation
│   │   │   ├── baseline_store.dart         Hive + in-memory impls
│   │   │   ├── training_data_store.dart    user-feedback examples
│   │   │   ├── fall_detector.dart          impact + stillness state machine
│   │   │   ├── battery_profiler.dart       sensor uptime tracking
│   │   │   ├── model_health_monitor.dart   drift detection + rollback
│   │   │   └── decision_engine.dart        combines all signals
│   │   ├── sos/
│   │   │   ├── offline_sos_dispatcher.dart  connectivity-aware fan-out
│   │   │   ├── sos_outbox.dart             Hive queue for failed dispatches
│   │   │   └── sos_outbox_retry_worker.dart in-process retry + 30 s tick
│   │   ├── risk_detection_service.dart     the engine's public surface
│   │   ├── discreet_trigger_service.dart   volume-down combo
│   │   ├── emergency_services_service.dart Overpass + country resolution
│   │   ├── fake_call_service.dart          fake incoming call
│   │   ├── scheduled_notifications_service.dart  exact alarms
│   │   ├── connectivity_service.dart       connectivity_plus wrapper
│   │   ├── deep_link_service.dart          app_links → in-app routes
│   │   ├── notification_service.dart        OneSignal push
│   │   ├── session_service.dart            location-sharing sessions
│   │   ├── sos_service.dart                SOS entry point
│   │   └── …
│   └── repositories/       auth, contact, location, session
├── providers/              Riverpod state holders
└── presentation/           all UI screens (20 folders)

android/app/src/main/kotlin/com/example/tapguard/
├── MainActivity.kt              volume-key forwarding + deep-link + drain-outbox
└── ConnectivityChangeReceiver.kt wakes the app when data returns

functions/index.js           Cloud Functions: timer-ended → contact alert, push fan-out

tools/                       Python training pipeline
├── train_risk_model.py         full pipeline (WISDM + UP-FALL + speech_commands)
├── build_models_minimal.py     fast synthetic-data trainer (no dataset downloads)
└── build_stub_model.py         placeholder models for a fresh clone

assets/models/
├── risk_classifier.tflite   35 → 1 sigmoid   (float32, 13.8 KB)
├── keyword_spotter.tflite   → [1,5] softmax   (float32, 15.4 KB)
└── yamnet.tflite            15600 → 521 audio events (4.1 MB, MediaPipe build)

test/                        311 tests across 38 files
├── risk/                    19 files — every risk module
├── sos/                     outbox + retry worker
├── emergency_services/      helpline resolution + Overpass parsing
├── safety_timer/            scheduled check-in
├── fake_call/  contacts/  session/
├── widget/                  widget behaviour
└── integration/             end-to-end pipeline
```

---

## How to run

### 1. Dependencies

```bash
flutter pub get
```

### 2. Runtime secrets

Every secret lives in `.env`, which is **gitignored**. Copy the template and fill it in:

```bash
cp .env.example .env
```

It holds the Maileroo SMTP credentials (email OTP), the OneSignal app id, and the Firebase API key / app id. `flutter_dotenv` loads it at boot inside a try/catch, so a missing `.env` degrades gracefully instead of black-screening the app. See [docs/SECURITY.md](docs/SECURITY.md) for the rotation + history-scrub runbook.

The Firebase Android config (`android/app/google-services.json`) and the Admin SDK key (`functions/service-account.json`) are also gitignored — drop your copies in locally.

### 3. Models

```bash
pip install -r tools/requirements.txt

# Fast path — synthetic data, no dataset downloads (~1 min)
python tools/build_models_minimal.py

# Or the full pipeline (WISDM + UP-FALL + speech_commands)
python tools/train_risk_model.py --output-dir assets/models
```

Without this step the app runs on the heuristic fallback — still useful, just less accurate.

> **Do not int8-quantise a model that contains `Conv1D` layers.** At runtime Flutter expands them to `Conv2D`; combined with mixed precision that path ANR-kills on Android. Keep the keyword spotter in float32.

### 4. Cloud Functions (optional)

```bash
cd functions && npm install
# needs functions/service-account.json
firebase deploy --only functions
```

### 5. Run

```bash
flutter run                       # debug on a connected device
flutter build apk --release      # release APK
```

**Android permissions requested at runtime:** location, microphone, notifications, camera (QR), NFC. `SEND_SMS` and the alarm permissions are declared in the manifest.

### 16 KB page-size support

Android 15+ devices can run with 16 KB memory pages, and Google Play requires 16 KB support for apps targeting API 35+. The build handles it:

- `packaging { jniLibs { useLegacyPackaging = false } }` — native libs are stored uncompressed and zip-aligned to a 16 KB boundary.
- The unused TFLite **GPU delegate** (`libtensorflowlite_gpu_jni.so`) is excluded from the APK — it is never loaded (we only use the CPU delegate) and its `GNU_RELRO` segment ends mid-page, which SIGSEGVs on a 16 KB device.
- `androidx.datastore` is forced to **1.2.1**, the first release whose `libdatastore_shared_counter.so` has a 16 KB-aligned `GNU_RELRO` segment. 1.1.7 (the version Firebase pulls in) does not.

Verify a build with:

```bash
# APK zip alignment — expect "Verification successful"
$ANDROID_HOME/build-tools/36.1.0/zipalign -c -P 16 -v 4 build/app/outputs/flutter-apk/app-debug.apk
```

> The "Android app compatibility — this app isn't 16 KB-compatible" dialog that some devices show on launch is a **debug-build-only** warning from the platform's `PageSizeMismatchDialog`, and its RELRO check is known to report correctly-aligned libraries as failures ([issue 564679026](https://issuetracker.google.com/issues/564679026)). A release build does not show it.

---

## Testing

```bash
flutter analyze     # 0 issues
flutter test        # 311 tests pass
flutter test test/risk/    # the risk engine only
flutter test test/sos/     # the offline outbox only
```

The suite covers the collectors, the decision engine, the fall detector, the keyword recogniser, the outbox backoff table, the widget tree, and the SOS dispatch wiring. Firebase is mocked at the plugin boundary, so the tests need no network.

---

## Privacy & security

- All sensor data stays on the device. The personal baseline lives in Hive (`user_baseline_v1`); training examples live in Hive (`risk_training_v1`) and can be wiped from the Risk Insights screen.
- The mic runs the small keyword spotter; YAMNet only loads when voice triggers are enabled, and raw audio is never stored or transmitted.
- SOS SMS go through the system SMS provider (via the `telephony` plugin), not through an app server.
- OneSignal handles push notifications to contacts (with consent).
- Every toggle in Settings and Privacy & Permissions is a **local SharedPreferences** value — it is never sent to Firestore.
- Runtime secrets live in `.env`; no credential file is tracked in git. `docs/SECURITY.md` covers rotation.

---

## Battery budget

Target: ≤5% / hour with all sensors active.

| Sensor | Typical drain | Owner |
|---|---|---|
| Motion (accel + gyro @ 50 Hz) | 2.5% / hr | `MotionCollector` |
| GPS @ 1 Hz | 1.5% / hr | `LocationCollector` |
| Mic (keyword spotter only) | 2.0% / hr | `AudioCollector` |
| Battery / network poll | 0.1% / hr | `ContextCollector` |

The `BatteryProfiler` tracks actual uptime per sensor and exposes a snapshot for telemetry.

**Note:** the shake detector holds its own accelerometer subscription for as long as the toggle is on, and fall detection keeps the motion collector alive on its own. Both are opt-out via Settings → Safety triggers.

---

## Rollback plan

The `ModelHealthMonitor` watches the TFLite model output for:

- **NaN / infinity** → instant rollback
- **Stuck output** (same value for 30 evaluations) → rollback
- **Divergence from heuristic** (>0.45 difference for 10 consecutive evaluations) → rollback
- **Training imbalance** (>10:1 positive/negative ratio) → rollback

On any of these, the decision engine falls back to the heuristic for the rest of the session. The user sees the status chip flip from `AI MODEL` to `HEURISTIC` + `[rolled-back]`, and a `RiskInsights` log entry records the reason.

---

## Known limitations

- **The volume combo is Android-only and foreground-only.** See [Safety triggers](#safety-triggers).
- **A trigger fires once per 5-minute latch window.** Cancelling the SOS or confirming "I'm safe" releases it immediately.
- **YAMNet runs on a worker isolate** and dispatches to the UI every 3rd tick — this was the fix for the app freeze users reported on earlier builds.
- **Emergency Help place lookup needs network** (Overpass API) and caches for 10 minutes; the helpline list is always available offline.
- **iOS lacks the volume-key trigger** and the background-SOS path; the rest of the feature set is cross-platform.

---

## Where to extend

- **New risk scenarios** → add to `synthesize_risk_training_set()` in `tools/train_risk_model.py` and regenerate the models.
- **New sensors** → create `XxxCollector` in `lib/data/services/risk/`, extend `FeatureExtractor`, add fields to `RiskFeatures`.
- **New model architectures** → swap the `RiskModel` body. The `DecisionEngine` only sees `RiskInference`.
- **New SOS channels** → add a branch to `OfflineSosDispatcher`; the outbox + retry worker already handle the failure case.
- **Cloud sync of training examples** → `TrainingDataStore` has a clean Hive interface; export as CSV/JSON.

---

## License

Apache-2.0
