package dev.loopchat.loopchat

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

class LoopCallBridge(private val activity: MainActivity, private val channel: MethodChannel) {
    val permissionCode = 0x4c14
    private var pending: MethodChannel.Result? = null
    private var options: Map<String, Boolean> = emptyMap()
    init {
        LoopCallService.events = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "stop" -> { activity.stopService(Intent(activity, LoopCallService::class.java)); result.success(null) }
                "prepare" -> {
                    if (pending != null) { result.error("busy", "A call permission request is already open.", null); return@setMethodCallHandler }
                    options = mapOf("microphone" to (call.argument<Boolean>("microphone") == true), "camera" to (call.argument<Boolean>("camera") == true), "screen" to (call.argument<Boolean>("screen") == true))
                    val permissions = mutableListOf<String>()
                    if (options["microphone"] == true) permissions.add(Manifest.permission.RECORD_AUDIO)
                    if (options["camera"] == true) permissions.add(Manifest.permission.CAMERA)
                    val missing = permissions.filter { ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED }
                    pending = result
                    if (Build.VERSION.SDK_INT >= 23 && missing.isNotEmpty()) activity.requestPermissions(missing.toTypedArray(), permissionCode)
                    else finish()
                }
                else -> result.notImplemented()
            }
        }
    }
    fun permissionsResult(grants: IntArray) {
        if (grants.isEmpty() || grants.any { it != PackageManager.PERMISSION_GRANTED }) {
            pending?.error("permission", "Microphone or camera permission was denied.", null); pending = null
        } else finish()
    }
    private fun finish() {
        val result = pending ?: return
        pending = null
        try {
            val intent = Intent(activity, LoopCallService::class.java)
            for ((key, value) in options) intent.putExtra(key, value)
            // Bind the completion to startForeground succeeding, rather than
            // reporting success when Android has only queued the service.
            LoopCallService.ready = { okay ->
                activity.runOnUiThread { if (okay) result.success(null) else result.error("call", "Android could not keep this call active.", null) }
            }
            ContextCompat.startForegroundService(activity, intent)
        } catch (_: Exception) {
            LoopCallService.ready = null
            result.error("call", "Open LoopChat to start microphone, camera or screen sharing.", null)
        }
    }
    fun close() { pending?.error("closed", "Call permission request was interrupted.", null); pending = null }
}
