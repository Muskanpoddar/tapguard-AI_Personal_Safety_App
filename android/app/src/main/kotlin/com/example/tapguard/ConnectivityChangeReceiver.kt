package com.example.tapguard

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.Log

/**
 * Listens for `CONNECTIVITY_ACTION` and, when we regain a network
 * with internet capability, wakes MainActivity with an intent
 * extra that tells the Dart side to drain the SOS outbox.
 *
 * Why a BroadcastReceiver rather than WorkManager:
 *   - Zero new native dependencies; ~30 lines of Kotlin.
 *   - Adequate for "user toggled airplane mode off while our
 *     app is in the background". WorkManager / foreground
 *     service is the v2 upgrade if Android delays delivery too
 *     much for real-world use.
 *
 * Trade-off:
 *   - On Android 8+ the OS may delay delivery to receivers in
 *     apps the user hasn't opened recently. For the cold-start
 *     case the user has to relaunch the app -- the in-process
 *     timer in `SosOutboxRetryWorker.initialize()` then drains
 *     immediately on startup.
 *   - We do not start a service or post a notification. The
 *     foreground-service permission was deliberately omitted
 *     to keep Play-Store review friction flat.
 */
class ConnectivityChangeReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ConnectivityManager.CONNECTIVITY_ACTION) return
        val pending = goAsync()
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager ?: return
            val network = cm.activeNetwork ?: return
            val caps = cm.getNetworkCapabilities(network) ?: return
            val online = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))
            if (!online) {
                Log.d(TAG, "no internet capability, ignoring connectivity change")
                return
            }
            Log.d(TAG, "internet available -> waking MainActivity to drain outbox")
            val launch = Intent(context, MainActivity::class.java).apply {
                // NEW_TASK so we can start from a non-Activity context (the receiver).
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                // Reuse the existing task if MainActivity is already in the
                // back stack -- don't pile up duplicate entries.
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(EXTRA_DRAIN_OUTBOX, true)
            }
            context.startActivity(launch)
        } finally {
            pending.finish()
        }
    }

    companion object {
        const val TAG = "ConnectivityReceiver"
        const val EXTRA_DRAIN_OUTBOX = "tapguard_drain_outbox"
    }
}
