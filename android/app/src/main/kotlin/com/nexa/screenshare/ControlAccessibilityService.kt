package com.nexa.screenshare

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Path
import android.graphics.Point
import android.os.Build
import android.os.Bundle
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import kotlin.math.abs
import kotlin.math.hypot

/**
 * Receives remote-control input (tap, long press, swipe/scroll, keys, text)
 * and injects it with accessibility gestures.
 *
 * The user must switch this service on once in Android Settings >
 * Accessibility. Until then [instance] is null and injectControl returns
 * false; the app should then offer openAccessibilitySettings().
 *
 * Pointer model: "down" only records the position, "move" while pressed
 * collects path points, and "up" dispatches one gesture:
 *  - short press, little movement  -> tap
 *  - long press or right button    -> long press
 *  - movement                      -> swipe along the collected path
 * So a drag is executed on release, not live. "move" with no button pressed
 * is acknowledged but does nothing: Android has no hover pointer to move.
 */
class ControlAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: ControlAccessibilityService? = null
            private set

        fun isEnabled(): Boolean = instance != null
    }

    private var downX = 0f
    private var downY = 0f
    private var downTimeMs = 0L
    private var downButton = "left"
    private var isDown = false
    private val pathPoints = mutableListOf<Point>()

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No event handling needed; gestures and node actions only.
    }

    override fun onInterrupt() {
        // Nothing to interrupt.
    }

    /**
     * @param x horizontal position as a fraction of screen width, 0..1
     * @param y vertical position as a fraction of screen height, 0..1
     * @param delta scroll amount: fraction of screen height when within
     *              -1.5..1.5, otherwise treated as pixels. Positive scrolls
     *              down (finger swipes up).
     */
    fun inject(
        type: String,
        x: Double,
        y: Double,
        button: String,
        delta: Double,
        key: String,
        text: String
    ): Boolean {
        val size = screenSize()
        val px = (x.coerceIn(0.0, 1.0) * size.x).toFloat()
        val py = (y.coerceIn(0.0, 1.0) * size.y).toFloat()

        return when (type) {
            "down" -> {
                downX = px
                downY = py
                downTimeMs = System.currentTimeMillis()
                downButton = button
                isDown = true
                pathPoints.clear()
                pathPoints.add(Point(px.toInt(), py.toInt()))
                true
            }
            "move" -> {
                if (isDown) {
                    val last = pathPoints.lastOrNull()
                    if (last == null ||
                        hypot(px - last.x, py - last.y) > 4f
                    ) {
                        if (pathPoints.size < 200) {
                            pathPoints.add(Point(px.toInt(), py.toInt()))
                        }
                    }
                }
                true
            }
            "up" -> {
                if (!isDown) {
                    // A lone "up" is treated as a tap at that point.
                    dispatchTap(px, py)
                } else {
                    isDown = false
                    val durationMs = System.currentTimeMillis() - downTimeMs
                    val moved = hypot(px - downX, py - downY)
                    val touchSlop = 24f
                    when {
                        moved > touchSlop -> {
                            pathPoints.add(Point(px.toInt(), py.toInt()))
                            dispatchPath(
                                pathPoints,
                                durationMs.coerceIn(100L, 2000L)
                            )
                        }
                        downButton == "right" || button == "right" ||
                            durationMs >= 500L -> dispatchLongPress(downX, downY)
                        else -> dispatchTap(downX, downY)
                    }
                }
            }
            "scroll" -> dispatchScroll(px, py, delta, size.y)
            "key" -> injectKey(key)
            "text" -> injectText(text)
            else -> false
        }
    }

    // ------------------------------------------------------------------
    // Gestures
    // ------------------------------------------------------------------

    private fun dispatchTap(x: Float, y: Float): Boolean {
        val path = Path().apply {
            moveTo(x, y)
            lineTo(x, y)
        }
        return dispatchGesture(path, 60L)
    }

    private fun dispatchLongPress(x: Float, y: Float): Boolean {
        val path = Path().apply {
            moveTo(x, y)
            lineTo(x, y)
        }
        return dispatchGesture(path, 650L)
    }

    private fun dispatchPath(points: List<Point>, durationMs: Long): Boolean {
        if (points.isEmpty()) return false
        val path = Path()
        path.moveTo(points.first().x.toFloat(), points.first().y.toFloat())
        for (point in points.drop(1)) {
            path.lineTo(point.x.toFloat(), point.y.toFloat())
        }
        return dispatchGesture(path, durationMs)
    }

    private fun dispatchScroll(x: Float, y: Float, delta: Double, screenHeight: Int): Boolean {
        if (delta == 0.0) return false
        val distancePx = if (abs(delta) <= 1.5) {
            (delta * screenHeight).toFloat()
        } else {
            delta.toFloat()
        }.coerceIn(-screenHeight * 0.8f, screenHeight * 0.8f)
        if (abs(distancePx) < 8f) return false

        // Positive delta = scroll down = finger moves up.
        val startY = y.coerceIn(screenHeight * 0.1f, screenHeight * 0.9f)
        val endY = (startY - distancePx).coerceIn(0f, screenHeight.toFloat())
        val path = Path().apply {
            moveTo(x, startY)
            lineTo(x, endY)
        }
        return dispatchGesture(path, 250L)
    }

    private fun dispatchGesture(path: Path, durationMs: Long): Boolean {
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        return dispatchGesture(gesture, null, null)
    }

    // ------------------------------------------------------------------
    // Keys and text
    // ------------------------------------------------------------------

    private fun injectKey(key: String): Boolean {
        return when (key.lowercase()) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "quicksettings", "quick_settings" ->
                performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)
            "lockscreen", "lock_screen" ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                } else {
                    false
                }
            "screenshot" ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT)
                } else {
                    false
                }
            "enter" -> {
                val node = focusedEditableNode()
                if (node != null &&
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                ) {
                    true
                } else {
                    injectText("\n")
                }
            }
            "backspace" -> deleteText(backwards = true)
            "delete" -> deleteText(backwards = false)
            "space" -> injectText(" ")
            "tab" -> injectText("\t")
            "arrowleft", "arrow_left" -> moveCursor(-1)
            "arrowright", "arrow_right" -> moveCursor(1)
            else -> false
        }
    }

    /**
     * Inserts [text] into the focused editable field at the cursor, first by
     * setting the node's text, then by clipboard + paste as a fallback.
     * Note the fallback replaces the user's clipboard content.
     */
    private fun injectText(text: String): Boolean {
        if (text.isEmpty()) return false
        val node = focusedEditableNode() ?: return false

        if (insertBySettingText(node, text)) return true

        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            ?: return false
        clipboard.setPrimaryClip(ClipData.newPlainText("Nexa Screen Share", text))
        return node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
    }

    private fun insertBySettingText(node: AccessibilityNodeInfo, text: String): Boolean {
        val current = currentTextOf(node)
        val selectionStart = node.textSelectionStart
        val selectionEnd = node.textSelectionEnd
        val newText: String
        val newCursor: Int
        if (selectionStart in 0..current.length &&
            selectionEnd in selectionStart..current.length
        ) {
            newText = current.substring(0, selectionStart) + text +
                current.substring(selectionEnd)
            newCursor = selectionStart + text.length
        } else {
            newText = current + text
            newCursor = newText.length
        }

        val args = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, newText
            )
        }
        if (!node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return false
        }
        setSelection(node, newCursor, newCursor)
        return true
    }

    private fun deleteText(backwards: Boolean): Boolean {
        val node = focusedEditableNode() ?: return false
        val current = currentTextOf(node)
        if (current.isEmpty()) return false

        var start = node.textSelectionStart
        var end = node.textSelectionEnd
        if (start !in 0..current.length || end !in start..current.length) {
            start = current.length
            end = current.length
        }
        if (start == end) {
            if (backwards) {
                if (start == 0) return false
                start -= 1
            } else {
                if (end >= current.length) return false
                end += 1
            }
        }
        val newText = current.substring(0, start) + current.substring(end)
        val args = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, newText
            )
        }
        if (!node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return false
        }
        setSelection(node, start, start)
        return true
    }

    private fun moveCursor(offset: Int): Boolean {
        val node = focusedEditableNode() ?: return false
        val current = currentTextOf(node)
        val cursor = node.textSelectionEnd
        if (cursor !in 0..current.length) return false
        val target = (cursor + offset).coerceIn(0, current.length)
        return setSelection(node, target, target)
    }

    private fun setSelection(node: AccessibilityNodeInfo, start: Int, end: Int): Boolean {
        val args = Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, start)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, end)
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, args)
    }

    private fun focusedEditableNode(): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: root.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
            ?: return null
        return if (focused.isEditable) focused else null
    }

    private fun currentTextOf(node: AccessibilityNodeInfo): String {
        // When the field is empty, node.text may hold the hint instead.
        if (node.isShowingHintText) return ""
        return node.text?.toString() ?: ""
    }

    @Suppress("DEPRECATION")
    private fun screenSize(): Point {
        val windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val display: Display = windowManager.defaultDisplay
        val size = Point()
        display.getRealSize(size)
        if (size.x <= 0 || size.y <= 0) {
            val metrics = resources.displayMetrics
            size.set(metrics.widthPixels, metrics.heightPixels)
        }
        return size
    }
}
