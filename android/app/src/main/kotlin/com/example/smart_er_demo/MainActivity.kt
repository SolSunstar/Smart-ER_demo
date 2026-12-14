package com.example.smart_er_demo

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private data class Request(val url: String, val participant: String, val result: MethodChannel.Result)
    private var pending: Request? = null
    private var channel: MethodChannel? = null
    private var homeChannel: MethodChannel? = null

    override fun onResume() {
        super.onResume()
        clearTripAlerts()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A notification can bring an already-running singleTop activity forward.
        clearTripAlerts()
    }

    private fun clearTripAlerts() {
        CommuteNotificationService.clearTripAlerts(
            getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val demoBuild = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val homeStore = if (demoBuild) HomeTokenStore(this) else null
        homeStore?.importPending()
        homeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smart_er/home_token")
        homeChannel?.setMethodCallHandler { call, result ->
            if (call.method == "read") {
                result.success(homeStore?.read(call.argument<String>("participant") ?: ""))
            } else {
                result.notImplemented()
            }
        }
        // Flutter uses this bridge to opt into Android background monitoring.
        // Permission and service startup are handled natively.
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smart_er/commute_notifications")
        channel?.setMethodCallHandler { call, result ->
            if (call.method != "start") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val url = call.argument<String>("url")?.trimEnd('/') ?: ""
            val participant = call.argument<String>("participant") ?: ""
            if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0 ||
                !DemoRelayAddress.valid(url) || participant !in setOf("D-001", "R-001", "R-002")) {
                result.error("INVALID_CONFIG", "Use a private LAN or USB demo relay in a debug build.", null)
                return@setMethodCallHandler
            }
            if (pending != null) {
                result.error("BUSY", "Finish the Android notification permission prompt first.", null)
                return@setMethodCallHandler
            }
            val request = Request(url, participant, result)
            if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                pending = request
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 871)
            } else {
                startMonitor(request)
            }
        }
    }

    private fun startMonitor(request: Request) {
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) {
            request.result.success("Notifications are disabled. Enable Smart-ER notifications in Android Settings, then try again.")
            return
        }
        try {
            val intent = Intent(this, CommuteNotificationService::class.java)
                .putExtra("url", request.url).putExtra("participant", request.participant)
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent) else startService(intent)
            request.result.success("Commute monitoring requested for 30 minutes. Look for the ongoing Smart-ER notification.")
        } catch (error: Exception) {
            request.result.error("START_FAILED", "Cannot start notification monitor: ${error.message}", null)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 871) return
        val request = pending ?: return
        pending = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) startMonitor(request)
        else request.result.success("Notification permission not granted. You can enable it in Android Settings and try again.")
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        homeChannel?.setMethodCallHandler(null)
        homeChannel = null
        channel?.setMethodCallHandler(null)
        channel = null
        pending?.result?.error("CLOSED", "Notification setup interrupted.", null)
        pending = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
