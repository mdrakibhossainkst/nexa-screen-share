package com.nexa.screenshare

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Point
import android.graphics.drawable.Icon
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.Display
import android.view.WindowManager
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Foreground service (mediaProjection type) that owns the screen capture:
 * MediaProjection -> VirtualDisplay -> ImageReader -> JPEG frames, plus
 * optional AudioPlaybackCapture PCM16 audio. Frames and audio are sent to
 * Dart through [EventBus].
 *
 * Start order matters on Android 14+: the foreground service must be
 * running with the mediaProjection type BEFORE getMediaProjection() is
 * called, and one projection token allows one VirtualDisplay. Resizing
 * (scale change, rotation) therefore reuses the same VirtualDisplay.
 */
class ScreenCaptureService : Service() {

    companion object {
        const val ACTION_START = "com.nexa.screenshare.action.START_CAPTURE"
        const val ACTION_STOP = "com.nexa.screenshare.action.STOP_CAPTURE"
        const val ACTION_UPDATE = "com.nexa.screenshare.action.UPDATE_CAPTURE"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_DATA = "data"

        private const val CHANNEL_ID = "nexa_screen_share_capture"
        private const val NOTIFICATION_ID = 4101
        private const val DISPLAY_ID = "main"

        @Volatile
        var instance: ScreenCaptureService? = null
            private set

        fun isCapturing(): Boolean = instance?.running?.get() == true
    }

    private val running = AtomicBoolean(false)
    private val frameLock = Any()

    private var projection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var handlerThread: HandlerThread? = null
    private var handler: Handler? = null

    private var captureWidth = 0
    private var captureHeight = 0
    private var densityDpi = DisplayMetrics.DENSITY_DEFAULT
    private var lastFrameAtMs = 0L

    @Volatile
    private var audioRunning = false
    private var audioThread: Thread? = null

    @Volatile
    private var audioRecord: AudioRecord? = null

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            // The user stopped sharing from the system UI, or the system
            // revoked the projection.
            stopCaptureInternal("Stopped by system", emitEvent = true)
            stopSelf()
        }
    }

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY && running.get()) {
                // Rotation or resolution change: resize to the new shape.
                handler?.post { applySettings() }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
                val data: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(EXTRA_DATA, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(EXTRA_DATA)
                }
                if (data == null) {
                    EventBus.error("Screen capture permission data was missing")
                    stopSelf()
                } else {
                    startCapture(resultCode, data)
                }
            }
            ACTION_STOP -> {
                stopCaptureInternal("Stopped by user", emitEvent = true)
                stopSelf()
            }
            ACTION_UPDATE -> handler?.post { applySettings() }
        }
        // A projection token cannot be reused after a restart, so never
        // ask the system to recreate this service with the old intent.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopCaptureInternal("Service destroyed", emitEvent = true)
        if (instance === this) instance = null
        super.onDestroy()
    }

    /** Called from the method channel handler for stopCapture(). */
    fun stopFromOutside(reason: String): Boolean {
        val wasRunning = running.get()
        stopCaptureInternal(reason, emitEvent = true)
        stopSelf()
        return wasRunning
    }

    // ------------------------------------------------------------------
    // Capture setup
    // ------------------------------------------------------------------

    private fun startCapture(resultCode: Int, data: Intent) {
        if (running.get()) return

        // 1. Foreground service first (required before getMediaProjection
        //    on Android 14+, harmless on older versions).
        try {
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            EventBus.error("Could not start screen share service: ${e.message}")
            stopSelf()
            return
        }

        // 2. Background thread for frame and audio work.
        val thread = HandlerThread("nexa-screen-capture").apply { start() }
        handlerThread = thread
        handler = Handler(thread.looper)

        // 3. Projection from the permission the user just granted.
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE)
            as MediaProjectionManager
        val mediaProjection = try {
            manager.getMediaProjection(resultCode, data)
        } catch (e: Exception) {
            null
        }
        if (mediaProjection == null) {
            EventBus.error("Could not start screen capture")
            stopCaptureInternal("Could not start screen capture", emitEvent = true)
            stopSelf()
            return
        }
        projection = mediaProjection
        // Must be registered before createVirtualDisplay on Android 14+.
        mediaProjection.registerCallback(projectionCallback, handler)

        // 4. Virtual display at the requested scale (1.0 = original size).
        val realSize = realDisplaySize()
        densityDpi = resources.displayMetrics.densityDpi
        captureWidth = scaled(realSize.x)
        captureHeight = scaled(realSize.y)

        val reader = createImageReader(captureWidth, captureHeight)
        imageReader = reader
        virtualDisplay = try {
            mediaProjection.createVirtualDisplay(
                "NexaScreenShare",
                captureWidth,
                captureHeight,
                densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                handler
            )
        } catch (e: Exception) {
            null
        }
        if (virtualDisplay == null) {
            EventBus.error("Could not create virtual display")
            stopCaptureInternal("Could not create virtual display", emitEvent = true)
            stopSelf()
            return
        }

        running.set(true)
        lastFrameAtMs = 0L

        val displayManager = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        displayManager.registerDisplayListener(displayListener, handler)

        // 5. Audio is best-effort: failure reports an error event but the
        //    video keeps running.
        if (CaptureSettings.audio) {
            startAudioCapture(mediaProjection)
        }
    }

    private fun scaled(realPixels: Int): Int {
        // Keep dimensions even; some encoders and displays dislike odd sizes.
        val value = (realPixels * CaptureSettings.scale).toInt()
        return (value and 1.inv()).coerceAtLeast(2)
    }

    /**
     * Applies quality/fps/scale changes. Quality and fps are read per frame,
     * so only a size change needs work here.
     */
    private fun applySettings() {
        if (!running.get()) return
        val realSize = realDisplaySize()
        val newWidth = scaled(realSize.x)
        val newHeight = scaled(realSize.y)
        if (newWidth == captureWidth && newHeight == captureHeight) return

        synchronized(frameLock) {
            val display = virtualDisplay ?: return
            val oldReader = imageReader
            val newReader = createImageReader(newWidth, newHeight)
            try {
                display.resize(newWidth, newHeight, densityDpi)
                display.surface = newReader.surface
            } catch (e: Exception) {
                newReader.close()
                EventBus.error("Could not resize capture: ${e.message}")
                return
            }
            imageReader = newReader
            captureWidth = newWidth
            captureHeight = newHeight
            oldReader?.close()
        }
    }

    private fun createImageReader(width: Int, height: Int): ImageReader {
        val reader = ImageReader.newInstance(
            width, height, PixelFormat.RGBA_8888, 2
        )
        reader.setOnImageAvailableListener({ available ->
            onFrameAvailable(available)
        }, handler)
        return reader
    }

    // ------------------------------------------------------------------
    // Video frames
    // ------------------------------------------------------------------

    private fun onFrameAvailable(reader: ImageReader) {
        val image: Image = try {
            reader.acquireLatestImage()
        } catch (e: Exception) {
            null
        } ?: return

        try {
            if (!running.get()) return

            // Frame-rate limit: drop frames that arrive too soon. The image
            // is still acquired and closed so the reader never backs up.
            val now = System.currentTimeMillis()
            val minIntervalMs = 1000L / CaptureSettings.fps
            if (now - lastFrameAtMs < minIntervalMs) return
            lastFrameAtMs = now

            synchronized(frameLock) {
                val jpeg = encodeJpeg(image) ?: return
                EventBus.emit(
                    mapOf(
                        "kind" to "video",
                        "displayId" to DISPLAY_ID,
                        "width" to captureWidth,
                        "height" to captureHeight,
                        "jpeg" to jpeg
                    )
                )
            }
        } catch (e: Exception) {
            // A single bad frame must not kill the share; the next frame
            // usually succeeds. Avoid error-event spam from here.
        } finally {
            image.close()
        }
    }

    private fun encodeJpeg(image: Image): ByteArray? {
        val plane = image.planes.firstOrNull() ?: return null
        val width = image.width
        val height = image.height
        val pixelStride = plane.pixelStride
        val rowStride = plane.rowStride
        val rowPadding = rowStride - pixelStride * width

        var bitmap = Bitmap.createBitmap(
            width + rowPadding / pixelStride,
            height,
            Bitmap.Config.ARGB_8888
        )
        bitmap.copyPixelsFromBuffer(plane.buffer)

        if (rowPadding != 0) {
            val cropped = Bitmap.createBitmap(bitmap, 0, 0, width, height)
            bitmap.recycle()
            bitmap = cropped
        }

        val stream = ByteArrayOutputStream()
        val ok = bitmap.compress(
            Bitmap.CompressFormat.JPEG, CaptureSettings.quality, stream
        )
        bitmap.recycle()
        return if (ok) stream.toByteArray() else null
    }

    // ------------------------------------------------------------------
    // Audio capture (Android 10+)
    // ------------------------------------------------------------------

    private fun startAudioCapture(mediaProjection: MediaProjection) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            EventBus.error("Audio sharing needs Android 10 or newer")
            return
        }
        startAudioCaptureApi29(mediaProjection)
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun startAudioCaptureApi29(mediaProjection: MediaProjection) {
        audioRunning = true
        audioThread = Thread({
            var record: AudioRecord? = null
            try {
                val config = AudioPlaybackCaptureConfiguration.Builder(mediaProjection)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .build()

                val sampleRate = 48000
                val channelMask = AudioFormat.CHANNEL_IN_STEREO
                val minBuffer = AudioRecord.getMinBufferSize(
                    sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT
                )
                if (minBuffer <= 0) {
                    EventBus.error("Audio capture is not available on this device")
                    return@Thread
                }

                record = AudioRecord.Builder()
                    .setAudioPlaybackCaptureConfig(config)
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sampleRate)
                            .setChannelMask(channelMask)
                            .build()
                    )
                    .setBufferSizeInBytes(minBuffer * 2)
                    .build()

                audioRecord = record
                if (record.state != AudioRecord.STATE_INITIALIZED) {
                    EventBus.error(
                        "Audio capture could not start. " +
                            "Microphone permission may be missing."
                    )
                    return@Thread
                }

                record.startRecording()

                // 20 ms chunks: 960 frames * 2 channels * 2 bytes.
                val chunk = ByteArray(960 * 2 * 2)
                while (audioRunning && running.get()) {
                    val read = record.read(chunk, 0, chunk.size)
                    when {
                        read > 0 -> EventBus.emit(
                            mapOf(
                                "kind" to "audio",
                                "pcm" to chunk.copyOf(read),
                                "sampleRate" to sampleRate,
                                "channels" to 2
                            )
                        )
                        read < 0 -> {
                            if (audioRunning) {
                                EventBus.error("Audio capture stopped (error $read)")
                            }
                            break
                        }
                    }
                }
            } catch (e: SecurityException) {
                EventBus.error(
                    "Audio capture was not allowed. " +
                        "Video sharing continues without sound."
                )
            } catch (e: Exception) {
                EventBus.error("Audio capture failed: ${e.message}")
            } finally {
                try {
                    record?.stop()
                } catch (e: Exception) {
                    // Already stopped.
                }
                record?.release()
                if (audioRecord === record) audioRecord = null
            }
        }, "nexa-audio-capture").apply {
            isDaemon = true
            start()
        }
    }

    // ------------------------------------------------------------------
    // Shutdown
    // ------------------------------------------------------------------

    private fun stopCaptureInternal(reason: String, emitEvent: Boolean) {
        val wasRunning = running.getAndSet(false)
        audioRunning = false
        // Unblock the audio thread's read() so it can release the record.
        try {
            audioRecord?.stop()
        } catch (e: Exception) {
            // Already stopped.
        }

        val displayManager = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        try {
            displayManager?.unregisterDisplayListener(displayListener)
        } catch (e: Exception) {
            // Listener may never have been registered.
        }

        synchronized(frameLock) {
            try {
                virtualDisplay?.release()
            } catch (e: Exception) {
                // Already released.
            }
            virtualDisplay = null
            try {
                imageReader?.close()
            } catch (e: Exception) {
                // Already closed.
            }
            imageReader = null
        }

        projection?.let {
            try {
                it.unregisterCallback(projectionCallback)
            } catch (e: Exception) {
                // Already unregistered.
            }
            try {
                it.stop()
            } catch (e: Exception) {
                // Already stopped.
            }
        }
        projection = null

        handlerThread?.quitSafely()
        handlerThread = null
        handler = null
        audioThread = null

        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (e: Exception) {
            // Service may not have reached the foreground state.
        }

        if (emitEvent && wasRunning) {
            EventBus.captureStopped(reason)
        }
    }

    // ------------------------------------------------------------------
    // Notification
    // ------------------------------------------------------------------

    private fun createNotificationChannel() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE)
            as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Screen sharing",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Shown while your screen is being shared"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPendingIntent = PendingIntent.getActivity(
            this, 0, openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, ScreenCaptureService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPendingIntent = PendingIntent.getService(
            this, 1, stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Screen sharing is on")
            .setContentText("Your screen is being shared. Tap Stop to end sharing.")
            .setSmallIcon(R.drawable.ic_stat_screen_share)
            .setContentIntent(openPendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(
                        this, android.R.drawable.ic_menu_close_clear_cancel
                    ),
                    "Stop",
                    stopPendingIntent
                ).build()
            )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(
                Notification.FOREGROUND_SERVICE_IMMEDIATE
            )
        }
        return builder.build()
    }

    // ------------------------------------------------------------------
    // Display helpers
    // ------------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun realDisplaySize(): Point {
        val windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val size = Point()
        windowManager.defaultDisplay.getRealSize(size)
        if (size.x <= 0 || size.y <= 0) {
            val metrics = resources.displayMetrics
            size.set(metrics.widthPixels, metrics.heightPixels)
        }
        return size
    }
}
