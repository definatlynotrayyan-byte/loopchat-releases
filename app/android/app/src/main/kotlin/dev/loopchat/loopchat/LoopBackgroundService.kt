package dev.loopchat.loopchat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.security.KeyStore
import java.security.SecureRandom
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// This credential can receive generic hints only. It cannot fetch, decrypt,
// acknowledge or send a message. No private messaging key enters this service.
object BackgroundCredential {
    private const val alias = "LoopChatBackgroundHintKey"
    @Synchronized fun token(context: Context, account: String): String {
        require(account.matches(Regex("[a-f0-9]{64}")))
        val prefs = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!keys.containsAlias(alias)) {
            KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
                init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            }.generateKey()
        }
        val key = keys.getKey(alias, null) as SecretKey
        val saved = prefs.getString("background_credential", null)
        if (saved != null && prefs.getString("background_account", "") == account) {
            try {
                val bytes = Base64.decode(saved, Base64.NO_WRAP)
                require(bytes.size >= 29)
                val decrypt = Cipher.getInstance("AES/GCM/NoPadding")
                decrypt.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
                decrypt.updateAAD(account.toByteArray(Charsets.UTF_8))
                val token = String(decrypt.doFinal(bytes.copyOfRange(12, bytes.size)), Charsets.UTF_8)
                require(token.matches(Regex("[A-Za-z0-9_-]{43}")))
                return token
            } catch (_: Exception) { /* Replace an unreadable, account-bound hint credential. */ }
        }
        val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val token = Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        cipher.updateAAD(account.toByteArray(Charsets.UTF_8))
        val encrypted = Base64.encodeToString(cipher.iv + cipher.doFinal(token.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP)
        check(prefs.edit().putString("background_account", account).putString("background_credential", encrypted)
            .remove("background_seen").commit())
        return token
    }
}

object LoopAlerts {
    fun show(context: Context, account: String, chat: String, actor: String? = null, callUntil: Long? = null, eventUntil: Long? = null) {
        if (callUntil != null) { LoopCallAlerts.show(context, account, chat, actor, callUntil); return }
        val prefs = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        if (eventUntil != null && (eventUntil <= System.currentTimeMillis() || eventUntil > System.currentTimeMillis()+601000)) return
        if (!prefs.getBoolean("enabled", false) || prefs.getString("account", "") != account ||
            prefs.getBoolean("do_not_disturb", false) || (actor != null && (actor.isNotEmpty() && !actor.matches(Regex("[a-f0-9]{64}")) || prefs.getStringSet("blocked", emptySet())!!.contains(actor))) || prefs.getStringSet("muted", emptySet())!!.contains(chat) ||
            !account.matches(Regex("[a-f0-9]{64}")) || !chat.matches(Regex("[a-f0-9]{64}|[A-Za-z0-9_-]{24}")) ||
            !NotificationManagerCompat.from(context).areNotificationsEnabled()) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val sound = prefs.getBoolean("sound", true)
        val channelId = LoopAlertChannels.ensure(context, false, sound)
        val id = chat.hashCode() and 0x7fffffff
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("loopchat_push_account", account); putExtra("loopchat_push_chat", chat)
        }
        val click = PendingIntent.getActivity(context, id, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.loopchat_notification).setContentTitle("LoopChat")
            .setContentText(if (callUntil != null) "Incoming call. Open LoopChat to answer." else if (eventUntil != null) "An event you're interested in starts soon. Open LoopChat for details." else "New messages. Open LoopChat to read them.")
            .setContentIntent(click).setAutoCancel(true).setPriority(NotificationCompat.PRIORITY_HIGH)
            .setSilent(!sound).setOnlyAlertOnce(false)
            .apply { if (Build.VERSION.SDK_INT < 26 && sound) setSound(android.net.Uri.parse("android.resource://${context.packageName}/${R.raw.loopchat_mention}")) }
            .setTimeoutAfter(if (eventUntil != null) eventUntil-System.currentTimeMillis() else 0)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build()
        val boundedNotification = if (callUntil != null) NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.loopchat_notification).setContentTitle("LoopChat call")
            .setContentText("Incoming call. Open LoopChat to answer.").setContentIntent(click).setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH).setSilent(!sound).setTimeoutAfter(callUntil-System.currentTimeMillis())
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build() else notification
        try { manager.notify(id, boundedNotification) } catch (_: SecurityException) { }
    }
}

// A visible, opt-in listener keeps a single TLS WebSocket alive without a
// Flutter UI. Android can still restrict it during Doze or after force-stop.
class LoopBackgroundService : Service() {
    companion object {
        @Volatile var foregroundChannel: MethodChannel? = null
        fun enabled(context: Context): Boolean {
            val p = context.getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
            return p.getBoolean("enabled", false) && p.getBoolean("background_enabled", false) &&
                p.getString("account", "") == p.getString("background_account", "") &&
                p.getString("account", "")!!.matches(Regex("[a-f0-9]{64}"))
        }
        fun start(context: Context) { ContextCompat.startForegroundService(context, Intent(context, LoopBackgroundService::class.java)) }
    }
    private val handler = Handler(Looper.getMainLooper())
    private val client = OkHttpClient.Builder().pingInterval(30, TimeUnit.SECONDS).connectTimeout(15, TimeUnit.SECONDS).build()
    private var socket: WebSocket? = null
    private var stopping = false
    private var retry = 1000L
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var lastNetwork: Network? = null
    private var currentAccount = ""
    private var currentUrl = ""
    private val reconnect = Runnable { connect() }

    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
            NotificationChannel("loopchat_listener_v1", "Background connection", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(this, "loopchat_listener_v1")
            .setSmallIcon(R.drawable.loopchat_notification).setContentTitle("LoopChat")
            .setContentText("Listening for messages. Disable in LoopChat Settings.")
            .setContentIntent(open).setOngoing(true).setSilent(true).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(0x4c01, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
        else startForeground(0x4c01, notification)
        val network = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) {
                if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) return
                handler.post {
                    if (!stopping && lastNetwork != n) {
                        lastNetwork = n; socket?.cancel(); socket = null; retry = 1000
                        handler.removeCallbacks(reconnect); connect()
                    }
                }
            }
            override fun onLost(n: Network) { handler.post { if (lastNetwork == n) lastNetwork = null } }
        }
        try { network.registerDefaultNetworkCallback(callback!!) } catch (_: Exception) { callback = null }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!enabled(this)) { stopSelf(); return START_NOT_STICKY }
        LoopEngine.ensure(this)
        val prefs = getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val account = prefs.getString("account", "")!!
        val url = prefs.getString("background_url", "")!!
        if (currentAccount != account || currentUrl != url) {
            socket?.cancel(); socket = null; currentAccount = account; currentUrl = url
        }
        connect()
        return START_STICKY
    }
    private fun connect() {
        if (stopping || socket != null) return
        if (!enabled(this)) { stopSelf(); return }
        handler.removeCallbacks(reconnect)
        val prefs = getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val account = prefs.getString("account", "")!!
        val url = prefs.getString("background_url", "")!!
        if (BuildConfig.RELAY_URL.isEmpty() || url != "${BuildConfig.RELAY_URL}/v2/directory/alerts/$account") { stopSelf(); return }
        val token = try { BackgroundCredential.token(this, account) } catch (_: Exception) { schedule(); return }
        val request = Request.Builder().url(url).header("Authorization", "Bearer $token").build()
        socket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(ws: WebSocket, response: Response) { handler.post { if (socket === ws) retry = 1000 } }
            override fun onMessage(ws: WebSocket, text: String) { handler.post {
                if (socket !== ws || stopping || !enabled(this@LoopBackgroundService) || text.length > 512) return@post
                try {
                    val data = JSONObject(text)
                    val chat = data.getString("chat"); val id = data.getString("id")
                    if (data.getString("account") != account || !chat.matches(Regex("[a-f0-9]{64}|[A-Za-z0-9_-]{24}")) ||
                        !id.matches(Regex("[A-Za-z0-9_-]{24}"))) return@post
                    val channel = foregroundChannel
                    val callHint = data.optString("kind") in listOf("call", "call-ended")
                    val callUntil = if (callHint) data.optLong("until", 0L) else null
                    if (data.optString("kind") == "call-ended") LoopCallAlerts.cancel(this@LoopBackgroundService, chat, callUntil ?: 0L)
                    // The paused Activity may retain a working Flutter engine.
                    // Sync there too. A destroyed engine catches up at launch;
                    // never create competing writers for the account vault.
                    if (channel != null) {
                        channel.invokeMethod(if (callHint) "callWaiting" else "mailWaiting", null)
                    }
                    if (data.optString("kind") == "call-ended") return@post
                    // An Activity's channel can remain attached after its UI
                    // pauses. That must not suppress the OS notification.
                    if (!LoopPushService.foreground) {
                        val previous = prefs.getString("background_seen", "")!!.split(',').filter { it.isNotEmpty() }
                        val eventUntil = if (data.optString("kind") == "event") data.optLong("until", 0L) else null
                        val seenId = if (callHint) "call:$id:$callUntil" else if (eventUntil != null) "$id:$eventUntil" else id
                        if (seenId !in previous) {
                            LoopAlerts.show(this@LoopBackgroundService, account, chat, data.optString("actor", ""), callUntil = callUntil, eventUntil = eventUntil)
                            prefs.edit().putString("background_seen", (previous + seenId).takeLast(64).joinToString(",")).apply()
                        }
                    }
                } catch (_: Exception) { }
            } }
            override fun onFailure(ws: WebSocket, error: Throwable, response: Response?) { lost(ws) }
            override fun onClosing(ws: WebSocket, code: Int, reason: String) { ws.close(code, null); lost(ws) }
            override fun onClosed(ws: WebSocket, code: Int, reason: String) { lost(ws) }
        })
    }
    private fun lost(ws: WebSocket) { handler.post { if (socket === ws) { socket = null; schedule() } } }
    private fun schedule() {
        if (stopping) return
        handler.removeCallbacks(reconnect); handler.postDelayed(reconnect, retry)
        retry = (retry * 2).coerceAtMost(30000)
    }
    override fun onDestroy() {
        stopping = true; handler.removeCallbacksAndMessages(null)
        socket?.cancel(); socket = null
        callback?.let { try { (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it) } catch (_: Exception) { } }
        client.dispatcher.executorService.shutdown(); client.connectionPool.evictAll()
        if (!LoopPushService.foreground && !LoopCallService.active) { foregroundChannel = null; LoopEngine.release() }
        super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null
}

class LoopBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action !in listOf(Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED) || !LoopBackgroundService.enabled(context)) return
        try { LoopBackgroundService.start(context) } catch (_: Exception) { /* App resume retries when the OS permits it. */ }
    }
}
