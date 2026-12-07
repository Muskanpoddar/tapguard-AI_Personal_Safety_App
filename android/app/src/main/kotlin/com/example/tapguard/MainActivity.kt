package com.example.tapguard

import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /// MethodChannel matches `tapguard/volume_keys` in
    /// `lib/data/services/discreet_trigger_service.dart`. We use a
    /// private instance so we don't fight the app_links plugin for
    /// a shared channel.
    private var volumeChannel: MethodChannel? = null

    /// Channel for `tapguard/connectivity` -- `ConnectivityChangeReceiver`
    /// wakes this Activity when the device regains internet, and we
    /// forward a `drain_outbox` call into the Dart side so the
    /// outbox retry worker can drain without waiting for the next
    /// 30 s tick.
    private var connectivityChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    /// Forward any deep-link `Intent`s the OS routes to us (cold-start
    /// + warm/hot launches) into the `app_links` plugin. Without this
    /// override, the second-and-onward deep-links fire but the
    /// plugin never sees the URI because FlutterActivity is already
    /// running and doesn't replay the intent.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // The app_links plugin attaches its own IntentForwarder at
        // startup; invoking it here routes the new URI back into
        // the Dart side. The plugin listens for `setIntent` + our
        // forwarder call.
        intent.let { setIntent(it) }
        handleConnectivityDrainIntent(intent)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // Cold-start path: the receiver may have started us with the
        // drain extra before `configureFlutterEngine` ran.
        handleConnectivityDrainIntent(intent)
    }

    /// If the launching intent carries the `tapguard_drain_outbox`
    /// extra, schedule a `drain_outbox` invoke on the channel after
    /// a short delay. The delay gives Dart time to attach its
    /// handler in `main.dart` -- `setMethodCallHandler` runs during
    /// `runApp`, which happens after `configureFlutterEngine`.
    private fun handleConnectivityDrainIntent(intent: Intent?) {
        val wantsDrain = intent?.getBooleanExtra(
            ConnectivityChangeReceiver.EXTRA_DRAIN_OUTBOX, false,
        ) ?: false
        if (!wantsDrain) return
        // Clear the extra so a config-change recreate doesn't
        // re-fire the drain.
        intent.removeExtra(ConnectivityChangeReceiver.EXTRA_DRAIN_OUTBOX)
        mainHandler.postDelayed({
            try {
                connectivityChannel?.invokeMethod("drain_outbox", null)
            } catch (e: IllegalStateException) {
                // Channel not attached yet -- the in-process 30 s
                // timer will catch up. Safe to ignore.
            }
        }, 300L)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Tier 1.2 — Discreet triggers register a channel for
        // `tapguard/volume_keys`. Dart attaches a handler when the
        // user opts in to discreet triggers in Privacy settings.
        // Detaching is just `setMethodCallHandler(null)` from Dart.
        volumeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tapguard/volume_keys",
        )
        connectivityChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tapguard/connectivity",
        )
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        volumeChannel = null
        connectivityChannel = null
        super.onDestroy()
    }

    // ── Volume-button handling ───────────────────────────────────────────

    /// Resolve the volume-key MethodChannel from the live engine.
    /// If the channel has been nulled (Activity recreate) or never
    /// created (race during boot), the `?.` short-circuit used to
    /// silently drop the event. We now log loudly so the user can
    /// diagnose via `adb logcat -s TapguardVolume`.
    private fun dispatchVolume(method: String) {
        val channel = volumeChannel
        if (channel == null) {
            android.util.Log.w(
                "TapguardVolume",
                "Dropping $method -- volumeChannel is null " +
                    "(engine not configured yet?)",
            )
            return
        }
        try {
            channel.invokeMethod(method, null)
            android.util.Log.d(
                "TapguardVolume",
                "dispatched $method",
            )
        } catch (e: IllegalStateException) {
            android.util.Log.w(
                "TapguardVolume",
                "Dropping $method -- channel detached: $e",
            )
        } catch (e: Exception) {
            android.util.Log.w(
                "TapguardVolume",
                "Dropping $method -- $e",
            )
        }
    }

    /// Forward `dispatchKeyEvent` volume keys into Dart. Subclass
    /// override runs BEFORE FlutterActivity's own dispatch, so the
    /// volume event reaches us regardless of the engine's hardware
    /// keyboard routing. `super.dispatchKeyEvent(event)` is still
    /// called so the OS volume UI still adjusts.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        when (event.keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN -> {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    dispatchVolume("onVolumeDown")
                }
                return super.dispatchKeyEvent(event)
            }
            KeyEvent.KEYCODE_VOLUME_UP -> {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    dispatchVolume("onVolumeUp")
                }
                return super.dispatchKeyEvent(event)
            }
        }
        return super.dispatchKeyEvent(event)
    }

    /// `onKeyDown` is the legacy entry point that some Android
    /// versions and OEMs route volume keys through (Samsung One UI
    /// in particular has historically bypassed `dispatchKeyEvent`
    /// for "trusted" volume keys). Override both for belt-and-braces
    /// coverage -- returning super's result means "let the default
    /// handler also run" so the OS volume UI still works.
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        return when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN -> {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    dispatchVolume("onVolumeDown")
                }
                super.onKeyDown(keyCode, event)
            }
            KeyEvent.KEYCODE_VOLUME_UP -> {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    dispatchVolume("onVolumeUp")
                }
                super.onKeyDown(keyCode, event)
            }
            else -> super.onKeyDown(keyCode, event)
        }
    }
}
