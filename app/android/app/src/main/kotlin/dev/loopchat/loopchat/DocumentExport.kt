package dev.loopchat.loopchat

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.OutputStream
import java.util.concurrent.Executors

/** Only writes to a destination the user explicitly selected. No APK install. */
class DocumentExport(private val activity: Activity) {
    private val executor = Executors.newSingleThreadExecutor()
    private var selection: MethodChannel.Result? = null
    private var output: OutputStream? = null
    val requestCode = 0x4c04
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "choose") {
            val name = call.argument<String>("name") ?: ""
            if (selection != null || name.length !in 1..128 || name.contains(Regex("[<>:\"/\\\\|?*\\p{Cntrl}]"))) {
                result.error("save", "Invalid file selection", null); return
            }
            selection = result
            activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, name), requestCode)
            return
        }
        if (call.method !in listOf("begin", "chunk", "finish")) { result.notImplemented(); return }
        executor.execute {
            try {
                when (call.method) {
                    "begin" -> {
                        check(output == null)
                        val uri = Uri.parse(call.argument<String>("uri") ?: "")
                        require(uri.scheme == "content")
                        output = activity.contentResolver.openOutputStream(uri, "wt") ?: error("File destination is unavailable")
                    }
                    "chunk" -> {
                        val bytes = call.argument<ByteArray>("bytes") ?: error("Invalid file data")
                        require(bytes.size <= 65536)
                        (output ?: error("No selected output")).write(bytes)
                    }
                    "finish" -> { output?.flush(); output?.close(); output = null }
                }
                activity.runOnUiThread { result.success(null) }
            } catch (_: Exception) {
                try { output?.close() } catch (_: Exception) {}
                output = null
                activity.runOnUiThread { result.error("save", "File could not be saved. Check storage space and retry.", null) }
            }
        }
    }
    fun onResult(code: Int, data: Intent?) {
        val pending = selection; selection = null
        pending?.success(if (code == Activity.RESULT_OK) data?.data?.toString() else null)
    }
    fun close() {
        selection?.error("save", "File selection was interrupted", null); selection = null
        executor.execute { try { output?.close() } catch (_: Exception) {} ; output = null }
        executor.shutdown()
    }
}
