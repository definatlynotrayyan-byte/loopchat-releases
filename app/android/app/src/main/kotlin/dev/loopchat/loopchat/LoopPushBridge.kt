package dev.loopchat.loopchat
import android.content.Context
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging

// The same channel operates with an Activity or the retained application
// context. No passwords or identity keys are passed through this bridge.
object LoopPushBridge {
    fun install(context: Context, engine: FlutterEngine, launch: () -> Map<String, String>? = { null }): MethodChannel {
        return MethodChannel(engine.dartExecutor.binaryMessenger, "dev.loopchat/push").apply {
            setMethodCallHandler { call, result ->
                val prefs = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
                when (call.method) {
                    "configure" -> {
                        val enabled = call.argument<Boolean>("enabled") == true
                        val account = call.argument<String>("account") ?: ""
                        if (enabled && !account.matches(Regex("[a-f0-9]{64}"))) { result.error("push", "Invalid account", null); return@setMethodCallHandler }
                        val muted = call.argument<List<String>>("muted") ?: emptyList()
                        val blocked = call.argument<List<String>>("blocked") ?: emptyList()
                        if (muted.size > 500 || muted.any { !it.matches(Regex("[a-f0-9]{64}|[A-Za-z0-9_-]{24}")) } || blocked.size > 500 || blocked.any { !it.matches(Regex("[a-f0-9]{64}")) }) {
                            result.error("push", "Invalid notification preferences", null); return@setMethodCallHandler
                        }
                        prefs.edit().putBoolean("enabled", enabled).putString("account", if (enabled) account else "")
                            .putBoolean("do_not_disturb", call.argument<Boolean>("doNotDisturb") == true)
                            .putBoolean("sound", call.argument<Boolean>("sound") != false)
                            .putBoolean("incoming_calls", call.argument<Boolean>("incomingCalls") != false)
                            .putStringSet("muted", muted.toSet()).putStringSet("blocked", blocked.toSet()).apply()
                        LoopCallAlerts.applyPreferences(context)
                        if (enabled) {
                            LoopAlertChannels.ensure(context, false, prefs.getBoolean("sound", true))
                            LoopAlertChannels.ensure(context, true, prefs.getBoolean("sound", true))
                        }
                        if (!enabled) {
                            if (FirebaseApp.getApps(context).isNotEmpty()) FirebaseMessaging.getInstance().isAutoInitEnabled = false
                            prefs.edit().putBoolean("background_enabled", false).remove("background_url").apply()
                            context.stopService(Intent(context, LoopBackgroundService::class.java))
                            (context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).cancelAll()
                        }
                        result.success(null)
                    }
                    "ringCall" -> {
                        LoopCallAlerts.show(context, call.argument<String>("account") ?: "", call.argument<String>("chat") ?: "", call.argument<String>("actor"), call.argument<Number>("until")?.toLong() ?: 0L)
                        result.success(null)
                    }
                    "cancelCall" -> {
                        LoopCallAlerts.cancel(context, call.argument<String>("chat") ?: "", call.argument<Number>("until")?.toLong() ?: 0L)
                        result.success(null)
                    }
                    "messageSound" -> {
                        try { LoopAlertAudio.message(context); result.success(null) }
                        catch (_: Exception) { result.error("audio", "Could not play the LoopChat notification sound", null) }
                    }
                    "callStatus" -> {
                        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
                        val channel = LoopAlertChannels.ensure(context, true, prefs.getBoolean("sound", true))
                        result.success(mapOf(
                            "notificationsAllowed" to androidx.core.app.NotificationManagerCompat.from(context).areNotificationsEnabled(),
                            "channelAllowed" to (android.os.Build.VERSION.SDK_INT < 26 || manager.getNotificationChannel(channel)?.importance != android.app.NotificationManager.IMPORTANCE_NONE),
                            "headsUpAllowed" to (android.os.Build.VERSION.SDK_INT < 26 || (manager.getNotificationChannel(channel)?.importance ?: 0) >= android.app.NotificationManager.IMPORTANCE_HIGH),
                            "fullScreenAllowed" to (android.os.Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent()),
                            "backgroundEnabled" to prefs.getBoolean("background_enabled", false)))
                    }
                    "backgroundToken" -> {
                        try {
                            result.success(BackgroundCredential.token(context, call.argument<String>("account") ?: ""))
                        } catch (_: Exception) { result.error("background", "Could not protect background credential", null) }
                    }
                    "backgroundConfigure" -> {
                        try {
                            val account = call.argument<String>("account") ?: ""
                            val url = call.argument<String>("url") ?: ""
                            require(prefs.getBoolean("enabled", false) && prefs.getString("account", "") == account)
                            require(BuildConfig.RELAY_URL.isNotEmpty() && url == "${BuildConfig.RELAY_URL}/v2/directory/alerts/$account")
                            check(prefs.edit().putBoolean("background_enabled", true).putString("background_url", url).commit())
                            LoopBackgroundService.start(context)
                            result.success(null)
                        } catch (_: Exception) { result.error("background", "Could not start background listener; open LoopChat to retry", null) }
                    }
                    "token" -> {
                        if (!prefs.getBoolean("enabled", false)) {
                            result.error("push", "Notifications are disabled", null)
                        } else if (FirebaseApp.getApps(context).isEmpty()) {
                            result.error("push", "Closed-app notifications need publisher setup", null)
                        } else {
                            FirebaseMessaging.getInstance().isAutoInitEnabled = true
                            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                                if (task.isSuccessful) result.success(task.result)
                                else result.error("push", "Could not register Android notifications", null)
                            }
                        }
                    }
                    "launch" -> result.success(launch())
                    else -> result.notImplemented()
                }
            }
        }
    }
}
