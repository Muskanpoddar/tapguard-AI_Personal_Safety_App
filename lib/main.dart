// lib/main.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'firebase_options.dart';
import 'app.dart';
import 'core/routes/app_routes.dart';
import 'data/services/connectivity_service.dart';
import 'data/services/deep_link_service.dart';
import 'data/services/notification_service.dart';
import 'data/services/risk/baseline_store.dart';
import 'data/services/risk/risk_training_example.dart';
import 'data/services/risk_detection_service.dart';
import 'data/services/scheduled_notifications_service.dart';
import 'data/services/sos/offline_sos_dispatcher.dart';
import 'data/services/sos/sos_outbox.dart';
import 'data/services/sos/sos_outbox_retry_worker.dart';

/// Top-level navigator key so the deep-link listener (which lives
/// outside any widget tree) can push routes into the running app
/// without needing a BuildContext. Wired into `MaterialApp.navigatorKey`.
final GlobalKey<NavigatorState> rootNavigatorKey =
    GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Load runtime secrets from .env BEFORE anything that needs them
  // (Firebase options, SMTP service, OneSignal). The file is
  // gitignored — see .gitignore and docs/SECURITY.md. Wrapped in
  // try-catch: a missing .env on a fresh clone would otherwise
  // throw `FileSystemException` and leave the app stuck on a black
  // screen. We log and continue so the app at least boots with
  // empty env values; downstream services surface a clear error
  // when they hit a missing key (e.g. NotificationService).
  try {
    await dotenv.load(fileName: '.env');
  } catch (e) {
    debugPrint('main: dotenv.load failed (continuing with empty env): $e');
  }

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  // Initialize Hive + register all adapters up-front. The baseline
  // store wraps its own `ensureInitialized` for adapters it owns, but
  // the risk training adapter (typeId 10) lives elsewhere so we
  // register it here. Doing it in main avoids a crash on the "View
  // Risk Insights" screen — the TrainingDataStore opens its box
  // there, and Hive needs a path on disk + adapter registered before
  // any box can be opened.
  await HiveBaselineStore.ensureInitialized();
  if (!Hive.isAdapterRegistered(10)) {
    Hive.registerAdapter(RiskTrainingExampleAdapter());
  }

  // Initialize ConnectivityService before runApp so the first frame
  // publishes a real online / cellular-only / offline state instead
  // of the `unknown` default. The risk model and (later) the offline
  // SOS dispatcher both read from this service; without eager init
  // they'd race against the first stream emission and could publish
  // a stale "online" snapshot while the device is in airplane mode.
  await ConnectivityService().initialize();

  // Open the SOS outbox + bootstrap the dispatcher / retry worker.
  // Order matters: outbox first (Hive adapter registration + box
  // open), then the dispatcher (initializes connectivity + reads
  // the outbox on demand), then the retry worker (starts the 30 s
  // timer + subscribes to connectivity transitions + drains on
  // startup to cover process-death recovery).
  await SosOutbox.ensureInitialized();
  // NOTE: OfflineSosDispatcher().initialize() is intentionally NOT
  // called here — its constructor (offline_sos_dispatcher.dart:113)
  // touches FirebaseFirestore.instance / FirebaseAuth.instance, and
  // Firebase.initializeApp() hasn't run yet at this point in boot.
  // We defer the eager instance+initialize() until *after* the
  // Firebase.initializeApp() block below.
  await SosOutboxRetryWorker().initialize();

  // Initialize the local-notification plugin for Scheduled
  // Check-in (Safety Timer). The tap handler deep-links into the
  // active screen with the sessionId so the user lands on the
  // "Are you OK?" prompt when the alarm fires. Wrapped in
  // try-catch: a missing permission on a debug build would
  // otherwise throw and leave the app stuck before runApp.
  try {
    await ScheduledNotificationsService().initialize(
      onTap: (sessionId) {
        rootNavigatorKey.currentState?.pushNamed(
          AppRoutes.safetyTimerActive,
          arguments: {'sessionId': sessionId},
        );
      },
    );
  } catch (e) {
    debugPrint('main: ScheduledNotificationsService.initialize failed: $e');
  }

  // Android-only: `ConnectivityChangeReceiver` (registered in
  // AndroidManifest.xml) wakes MainActivity when the OS reports a
  // connectivity change. MainActivity forwards a `drain_outbox`
  // call on this channel; the retry worker drains inline. The
  // receiver's intent extra guarantees we only respond to
  // genuine taps from our own receiver (not stray channel calls).
  // ignore: discarded_futures
  const MethodChannel('tapguard/connectivity')
      .setMethodCallHandler((call) async {
    if (call.method == 'drain_outbox') {
      await SosOutboxRetryWorker.instance.drainOnce();
    }
  });

  // Initialize Firebase
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // Now that Firebase is initialized, construct + initialize the offline
  // SOS dispatcher. Its constructor pulls FirebaseFirestore.instance and
  // FirebaseAuth.instance via lazy getters, so it must be constructed
  // after `Firebase.initializeApp()` (see offline_sos_dispatcher.dart).
  await OfflineSosDispatcher().initialize();

  // Wrap oneSignal init in try-catch: a missing/expired app id or
  // a plugin-channel mismatch on a debug build would otherwise
  // black-screen the app at boot.
  try {
    await NotificationService().initialize();
  } catch (e) {
    debugPrint('main: NotificationService.initialize failed: $e');
  }

  // Ensure we have an auth user BEFORE the user reaches the home screen.
  // Anonymous sign-in is cheap (~500 ms on warm cache, slower on cold
  // first-launch only) — doing it here instead of inside
  // `createSessionForContact` keeps session-start under the ANR budget.
  // OTP screens can upgrade later via FirebaseAuth.linkWithCredential
  // without re-creating the auth state.
  if (FirebaseAuth.instance.currentUser == null) {
    unawaited(_ensureSignedIn());
  }

  // Initialize push notifications + FCM token saving is wrapped in
  // try-catch above (kept here only to preserve the original
  // ordering — Firebase, then OneSignal, then deep-link wiring).

  // Start the deep-link listener BEFORE runApp so the cold-start
  // initial link is captured and re-emitted on the service's
  // broadcast stream. The actual route push happens after the
  // MaterialApp is mounted (see app.dart). Wrapped in unawaited()
  // — this returns within microseconds because `app_links` is
  // just attaching to a platform channel and reading the cold-
  // start URI.
  unawaited(DeepLinkService().initialize());

  // Construct the risk service at boot. Its constructor attaches the
  // platform-channel handler for the volume-down combo, and
  // `loadPreferences()` hydrates the persisted trigger opt-ins
  // (shake / discreet / fall) plus starts the shake accelerometer
  // subscription. Without this the combo only started working after
  // the user happened to open a screen that touches the service.
  unawaited(RiskDetectionService().loadPreferences());

  // ScheduledCheckInEnabledController hydrates from
  // RiskDetectionService in its build() so no override is needed
  // here.
  runApp(const ProviderScope(child: TapGuardApp()));
}

Future<void> _ensureSignedIn() async {
  try {
    await FirebaseAuth.instance.signInAnonymously();
  } catch (e) {
    debugPrint('Anonymous sign-in failed: $e');
  }
}