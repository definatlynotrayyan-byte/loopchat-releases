package dev.loopchat.loopchat

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import org.json.JSONObject

// Only generic, account-bound call hints enter this class. Answer/decline still
// needs the authenticated Flutter session; notification hints grant no access.
object LoopCallAlerts {
    private const val activePrefix = "call_active_"
    private const val dismissedPrefix = "call_dismissed_"
    private fun notificationId(chat: String) = ("call:$chat".hashCode() and 0x7fffffff)
    private fun validChat(chat: String) = chat.matches(Regex("[a-f0-9]{64}|[A-Za-z0-9_-]{24}"))

    fun show(context: Context, account: String, chat: String, actor: String?, until: Long) {
        val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        if (!account.matches(Regex("[a-f0-9]{64}")) || !validChat(chat) || until <= now || until > now + 61000 ||
            !p.getBoolean("enabled", false) || p.getString("account", "") != account ||
            p.getBoolean("do_not_disturb", false) || !p.getBoolean("incoming_calls", true) ||
            p.getStringSet("muted", emptySet())!!.contains(chat) ||
            (!actor.isNullOrEmpty() && (!actor.matches(Regex("[a-f0-9]{64}")) || p.getStringSet("blocked", emptySet())!!.contains(actor))) ||
            !NotificationManagerCompat.from(context).areNotificationsEnabled() ||
            p.getLong(dismissedPrefix + chat, 0) >= until) return
        val sound = p.getBoolean("sound", true)
        val old = p.getString(activePrefix + chat, null)?.let { runCatching { JSONObject(it) }.getOrNull() }
        val foreground = LoopPushService.foreground
        if (old?.optLong("until") == until && old.optBoolean("sound") == sound && old.optBoolean("foreground") == foreground) return
        // Expired tracking rows are bounded, and an old cancellation must never
        // stop a newer invitation for the same conversation.
        val edit = p.edit()
        for ((key, value) in p.all) {
            if (key.startsWith(dismissedPrefix) && value is Long && value < now - 60000) edit.remove(key)
            if (key.startsWith(activePrefix) && value is String &&
                runCatching { JSONObject(value).optLong("until") <= now }.getOrDefault(true)) edit.remove(key)
        }
        val channel = LoopAlertChannels.ensure(context, true, sound)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ringtone = android.net.Uri.parse("android.resource://${context.packageName}/${R.raw.loopchat_ring}")
        fun action(name: String, request: Int): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("loopchat_push_account", account); putExtra("loopchat_push_chat", chat)
                putExtra("loopchat_call_until", until); putExtra("loopchat_call_action", name)
                data = android.net.Uri.parse("loopchat://call/$chat/$until/$name")
            }
            return PendingIntent.getActivity(context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        val id = notificationId(chat)
        val open = action("open", id)
        val fullScreen = PendingIntent.getActivity(context, id xor 3,
            Intent(context, LoopIncomingCallActivity::class.java)
                .putExtra("account", account).putExtra("chat", chat).putExtra("until", until)
                .setData(android.net.Uri.parse("loopchat://ring/$chat/$until")),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val dismiss = PendingIntent.getBroadcast(context, id,
            Intent(context, LoopCallDismissReceiver::class.java).putExtra("chat", chat).putExtra("until", until),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val caller = Person.Builder().setName("LoopChat caller").setImportant(true).build()
        val notification = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.loopchat_notification)
            .setContentTitle("Incoming LoopChat call").setContentText("Tap to open the call.")
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(caller, action("decline", id xor 1), action("answer", id xor 2)))
            .setContentIntent(open).setDeleteIntent(dismiss).setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX).setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setAutoCancel(true).setSilent(!sound || foreground).setOnlyAlertOnce(false).setTimeoutAfter(until - now)
            .apply {
                if (Build.VERSION.SDK_INT < 26 && sound && !foreground) setSound(ringtone)
                if (!foreground && (Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent())) setFullScreenIntent(fullScreen, true)
            }
            .build().apply { if (sound && !foreground) flags = flags or Notification.FLAG_INSISTENT }
        try {
            // An unavailable audio output must never hide the call controls.
            runCatching {
                val channelAudible = Build.VERSION.SDK_INT < 26 || manager.getNotificationChannel(channel)?.let { it.importance != NotificationManager.IMPORTANCE_NONE && it.sound != null } == true
                if (sound && foreground && channelAudible) LoopAlertAudio.ring(context, chat, until)
                else LoopAlertAudio.stop(chat, until)
            }
            // Persist the account-bound hint before Android can open its UI.
            edit.putString(activePrefix + chat, JSONObject().put("account", account).put("actor", actor ?: "").put("until", until).put("sound", sound).put("foreground", foreground).toString()).apply()
            manager.notify(id, notification)
        } catch (_: SecurityException) { }
    }

    fun cancel(context: Context, chat: String, until: Long, closeUi: Boolean = true) {
        if (!validChat(chat) || until <= 0 || until > System.currentTimeMillis() + 61000) return
        val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        LoopAlertAudio.stop(chat, until)
        if (closeUi) LoopIncomingCallActivity.close(chat, until)
        val edit = p.edit().putLong(dismissedPrefix + chat, maxOf(until, p.getLong(dismissedPrefix + chat, 0)))
        val active = p.getString(activePrefix + chat, null)?.let { runCatching { JSONObject(it).optLong("until") }.getOrNull() }
        if (active == null || active <= until) {
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(notificationId(chat))
            edit.remove(activePrefix + chat)
        }
        edit.apply()
    }

    fun applyPreferences(context: Context) {
        val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        for ((key, value) in p.all) {
            if (!key.startsWith(activePrefix) || value !is String) continue
            val row = runCatching { JSONObject(value) }.getOrNull() ?: continue
            val chat = key.removePrefix(activePrefix)
            if (!p.getBoolean("enabled", false) || p.getBoolean("do_not_disturb", false) || !p.getBoolean("incoming_calls", true) ||
                row.optString("account") != p.getString("account", "") ||
                p.getStringSet("muted", emptySet())!!.contains(chat) || p.getStringSet("blocked", emptySet())!!.contains(row.optString("actor")) ||
                row.optLong("until") <= System.currentTimeMillis() || row.optBoolean("sound") != p.getBoolean("sound", true)) {
                cancel(context, chat, row.optLong("until"))
            }
        }
    }

    fun foregroundChanged(context: Context) {
        val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        for ((key, value) in p.all) {
            if (!key.startsWith(activePrefix) || value !is String) continue
            val row = runCatching { JSONObject(value) }.getOrNull() ?: continue
            show(context, row.optString("account"), key.removePrefix(activePrefix), row.optString("actor"), row.optLong("until"))
        }
    }
}

class LoopCallDismissReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        LoopCallAlerts.cancel(context, intent.getStringExtra("chat") ?: return, intent.getLongExtra("until", 0))
    }
}
