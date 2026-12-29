package dev.loopchat.loopchat

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

object ExpressionFrames {
    private val busy = AtomicBoolean(false)
    fun handle(activity: MainActivity, call: MethodCall, result: MethodChannel.Result) {
        if (!busy.compareAndSet(false, true)) { result.error("expression", "A video is already processing", null); return }
        Thread {
            val retriever = MediaMetadataRetriever()
            try {
                val path = call.argument<String>("path") ?: throw IllegalArgumentException("Missing video")
                val start = call.argument<Int>("startMs") ?: -1
                val end = call.argument<Int>("endMs") ?: -1
                val count = call.argument<Int>("count") ?: 0
                val size = call.argument<Int>("size") ?: 0
                val file = File(path).canonicalFile
                require(file.isFile && file.length() in 1..64L * 1024 * 1024 && start >= 0 &&
                    end > start && end - start <= 8000 && count in 1..48 && size == 256)
                retriever.setDataSource(file.path)
                val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong() ?: 0
                val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toInt() ?: 0
                val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toInt() ?: 0
                require(duration in 1..300000 && end <= duration + 50 && width > 0 && height > 0)
                // Older Android cannot request a bounded decoder frame.
                require(Build.VERSION.SDK_INT >= 27 || width.toLong() * height <= 1280L * 720)
                val frames = ArrayList<ByteArray>()
                for (i in 0 until count) {
                    val time = (start + (end - start).toLong() * i / count) * 1000
                    val scale = 256.0 / maxOf(width, height)
                    val frame = if (Build.VERSION.SDK_INT >= 27) retriever.getScaledFrameAtTime(time,
                        MediaMetadataRetriever.OPTION_CLOSEST, maxOf(1, (width * scale).toInt()), maxOf(1, (height * scale).toInt()))
                        else retriever.getFrameAtTime(time, MediaMetadataRetriever.OPTION_CLOSEST)
                    requireNotNull(frame)
                    val frameScale = 256.0 / maxOf(frame.width, frame.height)
                    val bounded = Bitmap.createScaledBitmap(frame, maxOf(1, (frame.width * frameScale).toInt()),
                        maxOf(1, (frame.height * frameScale).toInt()), true)
                    val output = ByteArrayOutputStream()
                    try { bounded.compress(Bitmap.CompressFormat.PNG, 100, output); require(output.size() <= 1024 * 1024); frames.add(output.toByteArray()) }
                    finally { if (bounded !== frame) bounded.recycle(); frame.recycle(); output.close() }
                }
                activity.runOnUiThread { result.success(mapOf("frames" to frames)) }
            } catch (_: Exception) { activity.runOnUiThread { result.error("expression", "Could not extract this video within the preview budget", null) } }
            finally { try { retriever.release() } finally { busy.set(false) } }
        }.start()
    }
}
