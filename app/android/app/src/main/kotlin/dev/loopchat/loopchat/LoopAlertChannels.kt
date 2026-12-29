package dev.loopchat.loopchat

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build

/** Migrate default tones to bundled audio while retaining user channel mutes. */
object LoopAlertChannels {
    fun ensure(context: Context, call: Boolean, sound: Boolean): String {
        val id = if (call) {
            if (sound) "loopchat_ringing_v02612" else "loopchat_ringing_quiet_v02612"
        } else {
            if (sound) "loopchat_messages_v02612" else "loopchat_messages_quiet_v02612"
        }
        if (Build.VERSION.SDK_INT < 26) return id
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(id) != null) return id
        val oldId = if (call) {
            if (sound) "loopchat_ringing_v0269" else "loopchat_ringing_quiet_v0269"
        } else {
            if (sound) "loopchat_messages_v020" else "loopchat_messages_quiet_v020"
        }
        val old = manager.getNotificationChannel(oldId)
        val bundled = Uri.parse("android.resource://${context.packageName}/${if (call) R.raw.loopchat_ring else R.raw.loopchat_mention}")
        val previous = old?.sound
        val uri = if (!sound || old != null && previous == null) null else if (previous != null &&
            previous != RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE) &&
            previous != RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)) previous else bundled
        manager.createNotificationChannel(NotificationChannel(id,
            if (call) "Incoming calls" else "Messages", old?.importance ?: NotificationManager.IMPORTANCE_HIGH).apply {
            setSound(uri, AudioAttributes.Builder()
                .setUsage(if (call) AudioAttributes.USAGE_NOTIFICATION_RINGTONE else AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            enableVibration(sound && (old?.shouldVibrate() ?: true))
            lockscreenVisibility = old?.lockscreenVisibility ?: Notification.VISIBILITY_PRIVATE
        })
        return id
    }
}
