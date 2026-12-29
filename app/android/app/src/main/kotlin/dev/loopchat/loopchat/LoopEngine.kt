package dev.loopchat.loopchat

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

// One engine means one vault writer. A visible, user-enabled messaging service
// retains the engine after the Activity closes and recreates it after reboot.
// This uses the ordinary protected account/session and mailbox validation.
object LoopEngine {
    private var current: FlutterEngine? = null
    fun cached(): FlutterEngine? = current
    fun remember(engine: FlutterEngine) { check(current == null || current === engine); current = engine }
    fun ensure(context: Context) {
        if (current != null) return
        val engine = FlutterEngine(context.applicationContext)
        current = engine
        LoopBackgroundService.foregroundChannel = LoopPushBridge.install(context.applicationContext, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }
    fun release() {
        val engine = current
        current = null
        engine?.destroy()
    }
}
