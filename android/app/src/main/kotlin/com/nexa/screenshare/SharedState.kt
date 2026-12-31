package com.nexa.screenshare

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/**
 * Holds the current EventChannel sink and posts every event on the main
 * thread, which is the only thread an EventChannel sink may be used from.
 * Events emitted while Dart is not listening are dropped.
 */
object EventBus {

    @Volatile
    private var sink: EventChannel.EventSink? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    fun setSink(eventSink: EventChannel.EventSink?) {
        sink = eventSink
    }

    fun emit(event: Map<String, Any>) {
        val current = sink ?: return
        if (Looper.myLooper() == Looper.getMainLooper()) {
            current.success(event)
        } else {
            mainHandler.post { sink?.success(event) }
        }
    }

    fun error(message: String) {
        emit(mapOf("kind" to "error", "message" to message))
    }

    fun captureStopped(reason: String) {
        emit(mapOf("kind" to "captureStopped", "reason" to reason))
    }
}

/**
 * Capture parameters shared between the method channel handler and the
 * foreground service. Values are clamped to the contract ranges.
 */
object CaptureSettings {

    @Volatile
    var quality: Int = 80
        private set

    @Volatile
    var fps: Int = 30
        private set

    /** 1.0 = original resolution, smaller values scale the frame down. */
    @Volatile
    var scale: Double = 1.0
        private set

    @Volatile
    var audio: Boolean = false
        private set

    fun update(quality: Int?, fps: Int?, scale: Double?, audio: Boolean?) {
        if (quality != null) this.quality = quality.coerceIn(1, 100)
        if (fps != null) this.fps = fps.coerceIn(1, 60)
        if (scale != null) this.scale = scale.coerceIn(0.1, 1.0)
        if (audio != null) this.audio = audio
    }
}
