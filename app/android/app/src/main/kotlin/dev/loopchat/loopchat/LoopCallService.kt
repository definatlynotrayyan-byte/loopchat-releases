package dev.loopchat.loopchat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.MethodChannel

class LoopCallService : Service() {
    companion object {
        @Volatile var active = false
        var events: MethodChannel? = null
        var ready: ((Boolean) -> Unit)? = null
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "leave") { events?.invokeMethod("hangup", null); stopSelf(); return START_NOT_STICKY }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel("loopchat_calls", "Active calls", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 201, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val leave = PendingIntent.getService(this, 202, Intent(this, LoopCallService::class.java).setAction("leave"), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(this, "loopchat_calls")
            .setSmallIcon(R.drawable.loopchat_notification).setContentTitle("LoopChat call")
            .setContentText("Call active · tap to return").setContentIntent(open).setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).addAction(0, "Leave call", leave).build()
        try {
            var types = 0
            if (Build.VERSION.SDK_INT >= 29) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            if (Build.VERSION.SDK_INT >= 30 && intent?.getBooleanExtra("microphone", false) == true) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            if (Build.VERSION.SDK_INT >= 30 && intent?.getBooleanExtra("camera", false) == true) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            if (Build.VERSION.SDK_INT >= 29 && intent?.getBooleanExtra("screen", false) == true) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            if (Build.VERSION.SDK_INT >= 29) startForeground(4026, notification, types) else startForeground(4026, notification)
            active = true; ready?.invoke(true); ready = null
        } catch (_: Exception) { ready?.invoke(false); ready = null; stopSelf() }
        return START_NOT_STICKY
    }
    override fun onDestroy() {
        active = false; ready?.invoke(false); ready = null
        events?.invokeMethod("hangup", null)
        super.onDestroy()
        if (!LoopPushService.foreground && !LoopBackgroundService.enabled(this)) {
            LoopBackgroundService.foregroundChannel = null
            LoopEngine.release()
        }
    }
}
