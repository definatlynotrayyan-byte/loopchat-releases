package dev.loopchat.loopchat

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.graphics.Color
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.lang.ref.WeakReference
import org.json.JSONObject

/** Lock-screen surface contains no account history and never starts capture. */
class LoopIncomingCallActivity : Activity() {
    private var chat = ""
    private var until = 0L
    private var account = ""
    companion object {
        private var active = WeakReference<LoopIncomingCallActivity>(null)
        fun close(chat: String, until: Long) {
            active.get()?.let { if (it.chat == chat && it.until <= until) it.finish() }
        }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        chat = intent.getStringExtra("chat") ?: ""
        account = intent.getStringExtra("account") ?: ""
        until = intent.getLongExtra("until", 0)
        val p = getSharedPreferences("loopchat_push", Context.MODE_PRIVATE)
        val row = runCatching { JSONObject(p.getString("call_active_$chat", "") ?: "") }.getOrNull()
        if (row == null || row.optLong("until") != until || row.optString("account") != account ||
            p.getString("account", "") != account || until <= System.currentTimeMillis() ||
            until > System.currentTimeMillis() + 61000 || !p.getBoolean("enabled", false) ||
            p.getBoolean("do_not_disturb", false) || !p.getBoolean("incoming_calls", true) ||
            p.getStringSet("muted", emptySet())!!.contains(chat) ||
            p.getStringSet("blocked", emptySet())!!.contains(row.optString("actor"))) { finish(); return }
        active.get()?.finish(); active = WeakReference(this)
        if (Build.VERSION.SDK_INT >= 27) { setShowWhenLocked(true); setTurnScreenOn(true) }
        else window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            setPadding(32, 32, 32, 32); setBackgroundColor(Color.rgb(25, 28, 32))
        }
        layout.addView(TextView(this).apply {
            text = "Incoming LoopChat call"; textSize = 26f; setTextColor(Color.WHITE); gravity = Gravity.CENTER
        })
        layout.addView(TextView(this).apply {
            text = "Open LoopChat to answer. Your microphone stays off until you choose to join."
            setTextColor(Color.LTGRAY); gravity = Gravity.CENTER; setPadding(0, 24, 0, 32)
        })
        for ((label, action) in listOf("Answer" to "answer", "Decline" to "decline")) {
            layout.addView(Button(this).apply { text = label; setOnClickListener { open(action) } })
        }
        setContentView(layout)
        layout.postDelayed({ finish() }, (until - System.currentTimeMillis()).coerceIn(1, 60000))
    }
    private fun open(action: String) {
        LoopCallAlerts.cancel(this, chat, until, closeUi = false)
        fun launch() {
            startActivity(Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("loopchat_push_account", account); putExtra("loopchat_push_chat", chat)
                putExtra("loopchat_call_until", until); putExtra("loopchat_call_action", action)
            })
            finish()
        }
        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        if (Build.VERSION.SDK_INT >= 26 && keyguard.isKeyguardLocked) {
            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() { launch() }
            })
        } else launch()
    }
}
