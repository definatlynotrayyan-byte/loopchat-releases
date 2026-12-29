package dev.loopchat.loopchat

import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper

/** App-owned sounds; no dependence on an empty system default notification URI. */
object LoopAlertAudio {
    private val handler = Handler(Looper.getMainLooper())
    private var ringtone: MediaPlayer? = null
    private var ringingChat: String? = null
    private var ringingUntil = 0L
    private val dings = mutableSetOf<MediaPlayer>()

    private fun allowed(context: Context): Boolean {
        val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val notifications = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        return p.getBoolean("enabled", false) && p.getBoolean("sound", true) &&
            !p.getBoolean("do_not_disturb", false) && audio.ringerMode == AudioManager.RINGER_MODE_NORMAL &&
            notifications.currentInterruptionFilter == NotificationManager.INTERRUPTION_FILTER_ALL
    }
    private fun player(context: Context, resource: Int, usage: Int): MediaPlayer? {
        val attributes = AudioAttributes.Builder().setUsage(usage)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        return MediaPlayer.create(context.applicationContext, resource, attributes, 0)
    }
    fun message(context: Context) {
        if (!allowed(context) || ringtone != null) return
        val sound = player(context, R.raw.loopchat_mention, AudioAttributes.USAGE_NOTIFICATION) ?: return
        dings.add(sound)
        fun release() { if (dings.remove(sound)) sound.release() }
        sound.setOnCompletionListener { release() }
        sound.setOnErrorListener { _, _, _ -> release(); true }
        try { sound.start() } catch (error: Exception) { release(); throw error }
    }
    fun ring(context: Context, chat: String, until: Long) {
        if (ringingChat == chat && ringingUntil == until && ringtone != null) return
        stop()
        if (!allowed(context) || until <= System.currentTimeMillis()) return
        val sound = player(context, R.raw.loopchat_ring, AudioAttributes.USAGE_NOTIFICATION_RINGTONE) ?: return
        ringtone = sound; ringingChat = chat; ringingUntil = until
        sound.isLooping = true
        sound.setOnErrorListener { _, _, _ -> stop(chat, until); true }
        try { sound.start() } catch (error: Exception) { stop(chat, until); throw error }
        handler.postDelayed({ stop(chat, until) }, (until - System.currentTimeMillis()).coerceIn(1, 60000))
    }
    fun stop(chat: String? = null, until: Long = Long.MAX_VALUE) {
        if (chat != null && (ringingChat != chat || ringingUntil > until)) return
        val sound = ringtone
        ringtone = null; ringingChat = null; ringingUntil = 0
        sound?.release()
    }
}
