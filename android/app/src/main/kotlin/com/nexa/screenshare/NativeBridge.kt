package com.nexa.screenshare

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Point
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * MethodChannel "nexa/screen_share" and EventChannel
 * "nexa/screen_share/events" handler.
 *
 * startCapture completes its Future only after the user answers the system
 * screen-capture dialog: true when sharing started, false when the user
 * refused or the dialog could not be shown.
 */
class NativeBridge(private val activity: MainActivity) :
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        private const val METHOD_CHANNEL = "nexa/screen_share"
        private const val EVENT_CHANNEL = "nexa/screen_share/events"
        private const val REQUEST_PERMISSIONS = 4102
        private const val REQUEST_PROJECTION = 4103
        private const val EXPECTED_PACKAGE = "com.nexa.screenshare"
    }

    private var pendingStartResult: MethodChannel.Result? = null
    private var ignoreNextProjectionResult = false

    fun register(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(this)
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(this)
    }

    // ------------------------------------------------------------------
    // EventChannel
    // ------------------------------------------------------------------

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        EventBus.setSink(events)
    }

    override fun onCancel(arguments: Any?) {
        EventBus.setSink(null)
    }

    // ------------------------------------------------------------------
    // MethodChannel
    // ------------------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getDisplays" -> result.success(getDisplays())
            "startCapture" -> startCapture(call, result)
            "stopCapture" -> result.success(stopCapture())
            "setCaptureQuality" -> {
                CaptureSettings.update(
                    quality = intArg(call, "quality"),
                    fps = intArg(call, "fps"),
                    scale = doubleArg(call, "scale"),
                    audio = null
                )
                notifyServiceUpdate()
                result.success(true)
            }
            "injectControl" -> result.success(injectControl(call))
            "openAccessibilitySettings" -> result.success(openAccessibilitySettings())
            "playAudio" -> result.success(
                AudioPlayer.start(
                    intArg(call, "sampleRate") ?: 48000,
                    intArg(call, "channels") ?: 2
                )
            )
            "feedAudio" -> {
                val pcm = call.argument<ByteArray>("pcm")
                result.success(pcm != null && AudioPlayer.feed(pcm))
            }
            "stopAudio" -> result.success(AudioPlayer.stop())
            "installApk" -> result.success(
                installApk(call.argument<String>("path") ?: "")
            )
            "getDeviceName" -> result.success(Build.MODEL ?: "Android device")
            "checkIntegrity" -> result.success(checkIntegrity())
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------------
    // Displays
    // ------------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun getDisplays(): List<Map<String, Any>> {
        val windowManager = activity.getSystemService(Context.WINDOW_SERVICE)
            as WindowManager
        val size = Point()
        windowManager.defaultDisplay.getRealSize(size)
        if (size.x <= 0 || size.y <= 0) {
            val metrics = activity.resources.displayMetrics
            size.set(metrics.widthPixels, metrics.heightPixels)
        }
        // Android phones and tablets expose one shareable display here.
        return listOf(
            mapOf(
                "id" to "main",
                "name" to "Main display",
                "width" to size.x,
                "height" to size.y,
                "x" to 0,
                "y" to 0,
                "primary" to true
            )
        )
    }

    // ------------------------------------------------------------------
    // Capture start/stop
    // ------------------------------------------------------------------

    private fun startCapture(call: MethodCall, result: MethodChannel.Result) {
        CaptureSettings.update(
            quality = intArg(call, "quality"),
            fps = intArg(call, "fps"),
            scale = doubleArg(call, "scale"),
            audio = call.argument<Boolean>("audio")
        )

        if (ScreenCaptureService.isCapturing()) {
            notifyServiceUpdate()
            result.success(true)
            return
        }
        if (pendingStartResult != null) {
            // A permission dialog is already on screen.
            result.success(false)
            return
        }

        pendingStartResult = result
        ignoreNextProjectionResult = false

        // Runtime permissions first, then the system capture dialog, so the
        // user is never asked for two things at the same moment.
        val needed = mutableListOf<String>()
        if (CaptureSettings.audio &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            // AudioPlaybackCapture requires RECORD_AUDIO even though the
            // microphone itself is never used.
            needed.add(Manifest.permission.RECORD_AUDIO)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }

        if (needed.isNotEmpty()) {
            activity.requestPermissions(needed.toTypedArray(), REQUEST_PERMISSIONS)
        } else {
            launchProjectionDialog()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != REQUEST_PERMISSIONS) return false
        if (pendingStartResult == null) return true
        // Continue even if a permission was refused: video can still share,
        // and audio failure is reported as an error event by the service.
        launchProjectionDialog()
        return true
    }

    private fun launchProjectionDialog() {
        val manager = activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
            as MediaProjectionManager
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(
                manager.createScreenCaptureIntent(), REQUEST_PROJECTION
            )
        } catch (e: Exception) {
            EventBus.error("Could not show the screen capture permission dialog")
            completePendingStart(false)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PROJECTION) return false

        if (ignoreNextProjectionResult) {
            ignoreNextProjectionResult = false
            return true
        }

        if (resultCode == Activity.RESULT_OK && data != null) {
            val serviceIntent = Intent(activity, ScreenCaptureService::class.java).apply {
                action = ScreenCaptureService.ACTION_START
                putExtra(ScreenCaptureService.EXTRA_RESULT_CODE, resultCode)
                putExtra(ScreenCaptureService.EXTRA_DATA, data)
            }
            try {
                activity.startForegroundService(serviceIntent)
                // The service can still fail asynchronously; that is
                // reported through error / captureStopped events.
                completePendingStart(true)
            } catch (e: Exception) {
                EventBus.error("Could not start screen share service: ${e.message}")
                completePendingStart(false)
            }
        } else {
            completePendingStart(false)
        }
        return true
    }

    private fun completePendingStart(value: Boolean) {
        pendingStartResult?.success(value)
        pendingStartResult = null
    }

    private fun stopCapture(): Boolean {
        if (pendingStartResult != null) {
            // Cancel a start that is still waiting for the system dialog.
            ignoreNextProjectionResult = true
            completePendingStart(false)
            return true
        }
        val service = ScreenCaptureService.instance ?: return false
        return service.stopFromOutside("Stopped from app")
    }

    private fun notifyServiceUpdate() {
        if (!ScreenCaptureService.isCapturing()) return
        val intent = Intent(activity, ScreenCaptureService::class.java).apply {
            action = ScreenCaptureService.ACTION_UPDATE
        }
        try {
            activity.startService(intent)
        } catch (e: Exception) {
            // Service stopped in the meantime; settings apply next start.
        }
    }

    // ------------------------------------------------------------------
    // Remote control
    // ------------------------------------------------------------------

    private fun injectControl(call: MethodCall): Boolean {
        val service = ControlAccessibilityService.instance ?: return false
        return service.inject(
            type = call.argument<String>("type") ?: return false,
            x = doubleArg(call, "x") ?: 0.0,
            y = doubleArg(call, "y") ?: 0.0,
            button = call.argument<String>("button") ?: "left",
            delta = doubleArg(call, "delta") ?: 0.0,
            key = call.argument<String>("key") ?: "",
            text = call.argument<String>("text") ?: ""
        )
    }

    private fun openAccessibilitySettings(): Boolean {
        return try {
            activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            true
        } catch (e: Exception) {
            false
        }
    }

    // ------------------------------------------------------------------
    // APK install (in-app update)
    // ------------------------------------------------------------------

    private fun installApk(path: String): Boolean {
        if (path.isEmpty()) return false
        val file = File(path)
        if (!file.exists()) {
            EventBus.error("Update file was not found")
            return false
        }

        // Android 8+: the user must allow this app to install packages.
        if (!activity.packageManager.canRequestPackageInstalls()) {
            return try {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}")
                )
                activity.startActivity(settingsIntent)
                EventBus.error(
                    "Allow installing apps from Nexa Screen Share, " +
                        "then try the update again"
                )
                false
            } catch (e: Exception) {
                false
            }
        }

        return try {
            val uri = FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                file
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            true
        } catch (e: Exception) {
            EventBus.error("Could not open the update installer: ${e.message}")
            false
        }
    }

    // ------------------------------------------------------------------
    // Integrity
    // ------------------------------------------------------------------

    private fun checkIntegrity(): Map<String, Any> {
        val packageName = activity.packageName
        return if (packageName == EXPECTED_PACKAGE) {
            mapOf("ok" to true, "reason" to "")
        } else {
            mapOf(
                "ok" to false,
                "reason" to "Package name was changed: $packageName"
            )
        }
    }

    // ------------------------------------------------------------------
    // Argument helpers (Dart numbers may arrive as Int, Long or Double)
    // ------------------------------------------------------------------

    private fun intArg(call: MethodCall, name: String): Int? =
        (call.argument<Any>(name) as? Number)?.toInt()

    private fun doubleArg(call: MethodCall, name: String): Double? =
        (call.argument<Any>(name) as? Number)?.toDouble()
}
