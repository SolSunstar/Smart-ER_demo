package com.example.smart_er_demo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** Bounded, user-started demo monitor. No ride commands, BLE or external POSTs. */
class CommuteNotificationService : Service() {
    companion object {
        private const val MONITOR_CHANNEL = "smart_er_monitor_v1"
        private const val ALERT_CHANNEL = "smart_er_alerts_v1"
        private const val MONITOR_ID = 8765
        private const val ALERT_ID = 1

        // Called by the activity on entry, including entry via a notification.
        fun clearTripAlerts(manager: NotificationManager) {
            if (Build.VERSION.SDK_INT >= 23) {
                // Clear only our tagged trip alerts; leave the foreground service alive.
                for (alert in manager.activeNotifications) {
                    if (alert.id == ALERT_ID && alert.tag?.substringBefore(':')?.let { it in setOf("D-001", "R-001", "R-002") } == true) {
                        manager.cancel(alert.tag, alert.id)
                    }
                }
            }
        }
        private const val ACTION_STOP = "smart_er.STOP_MONITOR"
        private const val SESSION_MS = 30L * 60 * 1000
        private const val TAG = "SmartERMonitor"
    }

    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadScheduledExecutor()
    private var job: ScheduledFuture<*>? = null
    private var generation = 0L // main-thread only
    private var wakeLock: PowerManager.WakeLock? = null
    private val expire = Runnable { stopSelf() }
    private val manager by lazy { getSystemService(NOTIFICATION_SERVICE) as NotificationManager }
    private val prefs by lazy { getSharedPreferences("smart_er_notification_history", MODE_PRIVATE) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(MONITOR_CHANNEL, "Commute monitoring", NotificationManager.IMPORTANCE_LOW))
            manager.createNotificationChannel(NotificationChannel(ALERT_CHANNEL, "Commute alerts", NotificationManager.IMPORTANCE_HIGH))
        }
    }

    private fun builder(channel: String): Notification.Builder = if (Build.VERSION.SDK_INT >= 26)
        Notification.Builder(this, channel) else Notification.Builder(this)

    private fun openApp(): PendingIntent = PendingIntent.getActivity(this, 1,
        Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun monitorNotification(participant: String): Notification {
        val stop = PendingIntent.getService(this, 2, Intent(this, CommuteNotificationService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val role = when (participant) { "D-001" -> "Driver"; "R-002" -> "Taylor"; else -> "Jordan" }
        return builder(MONITOR_CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("Smart-ER commute monitoring")
            .setContentText("$role • Monitoring for up to 30 minutes")
            .setContentIntent(openApp()).setOngoing(true).setOnlyAlertOnce(true)
            .setPriority(Notification.PRIORITY_LOW)
            .addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, "Stop Monitoring", stop).build()).build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        val url = intent?.getStringExtra("url") ?: ""
        val participant = intent?.getStringExtra("participant") ?: ""
        if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0 ||
            !DemoRelayAddress.valid(url) || participant !in setOf("D-001", "R-001", "R-002")) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            startForeground(MONITOR_ID, monitorNotification(participant))
        } catch (error: Exception) {
            Log.e(TAG, "Cannot start foreground monitor", error)
            stopSelf()
            return START_NOT_STICKY
        }
        // Restarting from the bell re-arms the bounded session, never starts a second poller.
        val current = ++generation
        job?.cancel(true)
        main.removeCallbacks(expire)
        main.postDelayed(expire, SESSION_MS)
        releaseWakeLock()
        try {
            wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "SmartER:DemoNotificationMonitor")
                .also { it.acquire(SESSION_MS) }
        } catch (error: Exception) {
            Log.w(TAG, "Wake lock unavailable; screen-off polling may be delayed", error)
        }
        job = executor.scheduleWithFixedDelay({
            try {
                val data = fetch(url, participant)
                main.post {
                    if (generation == current) deliver(url, participant, data)
                }
            } catch (error: Exception) {
                Log.d(TAG, "Relay notification poll failed: ${error.javaClass.simpleName}; will retry")
            }
        }, 0, 2, TimeUnit.SECONDS)
        return START_NOT_STICKY
    }

    // Fetch the role-specific notification view even when Flutter is not open.
    // The relay URL is validated as a private demo endpoint before monitoring.
    private fun fetch(url: String, participant: String): JSONObject {
        val connection = URL("${url.trimEnd('/')}/notifications").openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 3000
            connection.readTimeout = 3000
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("X-Demo-Participant", participant)
            connection.setRequestProperty("Accept", "application/json")
            if (connection.responseCode != 200) error("Relay HTTP ${connection.responseCode}")
            return connection.inputStream.bufferedReader(Charsets.UTF_8).use { JSONObject(it.readText()) }
        } finally {
            connection.disconnect()
        }
    }

    // Match the relay protocol and suppress stale or duplicate trip alerts.
    // These notifications are advisory; BLE eligibility comes from trip state.
    private fun deliver(url: String, participant: String, data: JSONObject) {
        // Persist delivered IDs across app reopens and monitor restarts. New trip = new namespace.
        try {
            if (data.optString("relayProtocol") != "phase7-demo-v1") {
                clearTripAlerts(manager)
                Log.w(TAG, "Outdated relay; suppressing trip alerts until updated")
                return
            }
            val trip = data.getString("tripToken")
            val alerts = data.getJSONArray("alerts")
            val key = "$url|$participant"
            val history = prefs.getString("$key:trip", null)
            val seen = if (history == trip) prefs.getStringSet("$key:seen", emptySet())!!.toMutableSet() else mutableSetOf()
            if (history != trip) prefs.edit().putString("$key:trip", trip).remove("$key:seen").apply()
            if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) return
            if (Build.VERSION.SDK_INT >= 26 && manager.getNotificationChannel(ALERT_CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return
            for (index in 0 until alerts.length()) {
                val alert = alerts.getJSONObject(index)
                val id = alert.getString("id")
                if (id in seen) continue
                val title = alert.getString("title")
                val body = alert.getString("body")
                val notification = builder(ALERT_CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info)
                    .setContentTitle(title).setContentText(body).setStyle(Notification.BigTextStyle().bigText(body))
                    .setContentIntent(openApp()).setAutoCancel(true).setOnlyAlertOnce(true)
                    .setVisibility(Notification.VISIBILITY_PRIVATE).setPriority(Notification.PRIORITY_HIGH)
                    .setDefaults(Notification.DEFAULT_ALL).build()
                // Stable tag also protects against replacement/replay after a process crash.
                manager.notify("$participant:$trip:$id", ALERT_ID, notification)
                seen.add(id)
                prefs.edit().putStringSet("$key:seen", HashSet(seen)).apply()
                Log.d(TAG, "Delivered ${alert.optString("kind")} for $participant")
            }
        } catch (error: Exception) {
            Log.w(TAG, "Unable to process relay alerts", error)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    // Android 15+ dataSync time limit; end promptly if the OS calls this.
    override fun onTimeout(startId: Int, fgsType: Int) { stopSelf() }

    override fun onDestroy() {
        generation++
        main.removeCallbacksAndMessages(null)
        job?.cancel(true)
        executor.shutdownNow()
        releaseWakeLock()
        if (Build.VERSION.SDK_INT >= 24) stopForeground(STOP_FOREGROUND_REMOVE) else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        super.onDestroy()
    }
}
