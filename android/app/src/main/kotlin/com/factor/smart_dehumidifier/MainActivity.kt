package com.factor.smart_dehumidifier

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The ESP32 hotspot has no internet, so Android keeps mobile data as the
 * default network and app traffic to 192.168.4.1 would go nowhere.
 * "bindWifi" routes this app's traffic through the Wi-Fi network instead.
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smartdehum/network")
            .setMethodCallHandler { call, result ->
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                when (call.method) {
                    "bindWifi" -> {
                        @Suppress("DEPRECATION")
                        val wifi = cm.allNetworks.firstOrNull { n ->
                            cm.getNetworkCapabilities(n)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                        }
                        if (wifi != null) {
                            result.success(cm.bindProcessToNetwork(wifi))
                        } else {
                            cm.bindProcessToNetwork(null)
                            result.success(false)
                        }
                    }
                    "unbind" -> {
                        cm.bindProcessToNetwork(null)
                        result.success(true)
                    }
                    // Route this app's traffic through a network that really has internet.
                    // On the ESP hotspot ("Stay connected"), Android makes the Wi-Fi the default
                    // network although it has no internet; then mobile data must be chosen explicitly.
                    "bindInternet" -> bindInternet(cm, result)
                    "askNotifyPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7)
                        }
                        result.success(true)
                    }
                    "notify" -> {
                        showNotification(
                            call.argument<Int>("id") ?: 1,
                            call.argument<String>("title") ?: "Smart Dehumidifier",
                            call.argument<String>("text") ?: "")
                        result.success(true)
                    }
                    "cancelNotify" -> {
                        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                            .cancel(call.argument<Int>("id") ?: 1)
                        result.success(true)
                    }
                    "saveToDownloads" -> {
                        val name = call.argument<String>("name") ?: "export.xlsx"
                        val bytes = call.argument<ByteArray>("bytes")
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        if (bytes == null) {
                            result.error("NO_DATA", "No file data", null)
                        } else if (Build.VERSION.SDK_INT < 29) {
                            result.error("OLD_ANDROID", "Saving to Downloads needs Android 10 or newer — use Share", null)
                        } else {
                            try {
                                val folder = Environment.DIRECTORY_DOWNLOADS + "/SmartDehumidifier"
                                val values = ContentValues().apply {
                                    put(MediaStore.Downloads.DISPLAY_NAME, name)
                                    put(MediaStore.Downloads.MIME_TYPE, mime)
                                    put(MediaStore.Downloads.RELATIVE_PATH, folder)
                                    put(MediaStore.Downloads.IS_PENDING, 1)
                                }
                                val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                                    ?: throw IllegalStateException("Could not create the file")
                                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                                    ?: throw IllegalStateException("Could not open the file")
                                values.clear()
                                values.put(MediaStore.Downloads.IS_PENDING, 0)
                                contentResolver.update(uri, values, null, null)
                                result.success("Download/SmartDehumidifier/$name")
                            } catch (e: Exception) {
                                result.error("SAVE_FAILED", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun showNotification(id: Int, title: String, text: String) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = "alerts"
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(channel) == null) {
            nm.createNotificationChannel(
                NotificationChannel(channel, "Dehumidifier alerts", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "ESP 1 link lost, SD card almost full, data waiting for the cloud"
                })
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        @Suppress("DEPRECATION")
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
        b.setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setAutoCancel(true)
        nm.notify(id, b.build())
    }

    private var cellCallback: ConnectivityManager.NetworkCallback? = null

    private fun bindInternet(cm: ConnectivityManager, result: MethodChannel.Result) {
        fun caps(n: Network) = cm.getNetworkCapabilities(n)
        @Suppress("DEPRECATION")
        val nets = cm.allNetworks.toList()
        val working = { n: Network ->
            caps(n)?.let { it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                it.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) } == true
        }
        val pick = nets.firstOrNull { working(it) && caps(it)?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true }
            ?: nets.firstOrNull { working(it) }
        if (pick != null) {
            result.success(cm.bindProcessToNetwork(pick))
            return
        }
        if (Build.VERSION.SDK_INT < 26) {
            cm.bindProcessToNetwork(null)
            result.success(false)
            return
        }
        // No validated network yet: ask Android to bring mobile data up (it may be idle while on Wi-Fi).
        cellCallback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        var answered = false
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (answered) return
                answered = true
                val ok = cm.bindProcessToNetwork(network)
                runOnUiThread { result.success(ok) }
            }
            override fun onUnavailable() {
                if (answered) return
                answered = true
                cm.bindProcessToNetwork(null)
                runOnUiThread { result.success(false) }
            }
        }
        cellCallback = cb
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        try {
            cm.requestNetwork(req, cb, 12000)
        } catch (e: Exception) {
            answered = true
            result.success(false)
        }
    }
}
