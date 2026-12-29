package dev.loopchat.loopchat

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

// A generic wake-up hint contains no message text, names or cryptographic keys.
// Account binding prevents stale notifications after logout or account deletion.
class LoopPushService : FirebaseMessagingService() {
    companion object { @Volatile var foreground = false }
    override fun onNewToken(token: String) {
        val prefs = getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("enabled", false)) return
        Handler(Looper.getMainLooper()).post {
            val channel = LoopBackgroundService.foregroundChannel
            if (channel != null) {
                try { channel.invokeMethod("pushTokenChanged", null) } catch (_: Exception) { }
            } else if (LoopBackgroundService.enabled(this)) {
                try { LoopBackgroundService.start(this) } catch (_: Exception) { }
            }
        }
    }
    override fun onMessageReceived(message: RemoteMessage) {
        val prefs = getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val account = message.data["account"] ?: return
        val chat = message.data["chat"] ?: return
        if (!prefs.getBoolean("enabled", false) || account != prefs.getString("account", "") ||
            !account.matches(Regex("[a-f0-9]{64}")) || !chat.matches(Regex("[a-f0-9]{64}|[A-Za-z0-9_-]{24}"))) return
        // FCM is a hint, never a delivery/read receipt. Wake the single saved
        // session so it can authenticate, decrypt and durably save the inbox.
        Handler(Looper.getMainLooper()).post {
            val channel = LoopBackgroundService.foregroundChannel
            if (channel != null) {
                try { channel.invokeMethod(if (message.data["kind"] in listOf("call", "call-ended")) "callWaiting" else "mailWaiting", null) } catch (_: Exception) { }
            } else if (LoopBackgroundService.enabled(this)) {
                // Android can decline a background start (for example after
                // force-stop or priority downgrade). The alert still works.
                try { LoopBackgroundService.start(this) } catch (_: Exception) { }
            }
            if (message.data["kind"] == "call-ended") {
                LoopCallAlerts.cancel(this, chat, message.data["until"]?.toLongOrNull() ?: 0L)
                return@post
            }
            val callUntil = if (message.data["kind"] == "call") message.data["until"]?.toLongOrNull() else null
            if (message.data["kind"] == "call" && callUntil == null) return@post
            val eventUntil = if (message.data["kind"] == "event") message.data["until"]?.toLongOrNull() else null
            if (message.data["kind"] == "event" && eventUntil == null) return@post
            if (!foreground || eventUntil != null) LoopAlerts.show(this, account, chat, message.data["actor"], callUntil, eventUntil)
        }
    }
}
