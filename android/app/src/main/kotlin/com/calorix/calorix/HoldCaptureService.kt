package com.calorix.calorix

import android.app.Activity
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import java.util.UUID

internal object HoldCapturePrefs {
    private const val PREFS_NAME = "hold_capture"
    private const val KEY_ENABLED = "enabled"

    fun supported(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O

    fun permitted(context: Context): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && Settings.canDrawOverlays(context)

    fun isStoredEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_ENABLED, false)

    fun setStoredEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_ENABLED, enabled).apply()
    }

    fun status(context: Context): Map<String, Boolean> {
        val supported = supported()
        val canDraw = supported && permitted(context)
        val enabled = canDraw && isStoredEnabled(context)
        return mapOf(
            "supported" to supported,
            "permitted" to canDraw,
            "enabled" to enabled
        )
    }
}

internal data class HoldCaptureGesture(
    val id: String,
    val phase: String,
    val armed: Boolean
) {
    fun toMap(): Map<String, Any> = mapOf(
        "id" to id,
        "phase" to phase,
        "armed" to armed
    )
}

/** In-process gesture state shared by the overlay service and Flutter engines. */
internal object HoldCaptureState {
    const val HOLDING = "HOLDING"
    const val RELEASED = "RELEASED"
    const val CANCELLED = "CANCELLED"
    private const val EXPIRE_MILLIS = 5000L

    private class Current(val gesture: HoldCaptureGesture, val endedAt: Long?)

    private val lock = Any()
    private var current: Current? = null
    private val listeners = mutableSetOf<(HoldCaptureGesture) -> Unit>()
    private var lastDeliveredFinishedId: String? = null

    fun update(gesture: HoldCaptureGesture) {
        val toNotify: List<(HoldCaptureGesture) -> Unit>
        synchronized(lock) {
            pruneLocked()
            if (gesture.phase == HOLDING) {
                current = Current(gesture, null)
                toNotify = listeners.toList()
            } else {
                current = Current(gesture, SystemClock.elapsedRealtime())
                if (lastDeliveredFinishedId == gesture.id) {
                    toNotify = emptyList()
                } else {
                    lastDeliveredFinishedId = gesture.id
                    toNotify = listeners.toList()
                }
            }
        }
        for (listener in toNotify) {
            try {
                listener(gesture)
            } catch (_: Exception) {
                // The overlay survives a detached Flutter engine.
            }
        }
    }

    fun current(): HoldCaptureGesture? = synchronized(lock) {
        pruneLocked()
        current?.gesture
    }

    fun addListener(listener: (HoldCaptureGesture) -> Unit) {
        synchronized(lock) { listeners.add(listener) }
    }

    fun removeListener(listener: (HoldCaptureGesture) -> Unit) {
        synchronized(lock) { listeners.remove(listener) }
    }

    private fun pruneLocked() {
        val entry = current ?: return
        val endedAt = entry.endedAt ?: return
        if (SystemClock.elapsedRealtime() - endedAt >= EXPIRE_MILLIS) {
            current = null
        }
    }
}

class HoldCaptureService : Service() {
    companion object {
        const val CHANNEL_ID = "hold_capture"
        const val NOTIFICATION_ID = 4201
        private const val HANDLE_WIDTH_DP = 32
        private const val HANDLE_HEIGHT_DP = 96
        private const val HOLD_DELAY_MILLIS = 200L
        private const val CANCEL_DISTANCE_DP = 120f
    }

    private val handler = Handler(Looper.getMainLooper())
    private var windowManager: WindowManager? = null
    private var handleView: HoldHandleView? = null
    private var overlayAdded = false
    private var foregroundStarted = false
    private var activityResumed = false

    private var touching = false
    private var armed = true
    private var gestureId: String? = null
    private var startX = 0f
    private var startY = 0f

    private val holdRunnable = Runnable { beginHold() }

    private val lifecycleCallbacks = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityResumed(activity: Activity) {
            if (activity is MainActivity) {
                activityResumed = true
                updateHandleVisibility()
            }
        }

        override fun onActivityPaused(activity: Activity) {
            if (activity is MainActivity) {
                activityResumed = false
                updateHandleVisibility()
            }
        }

        override fun onActivityStopped(activity: Activity) {
            if (activity is MainActivity) {
                activityResumed = false
                updateHandleVisibility()
            }
        }

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
        override fun onActivityStarted(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
        override fun onActivityDestroyed(activity: Activity) {}
    }

    override fun onCreate() {
        super.onCreate()
        if (!HoldCapturePrefs.supported() ||
            !HoldCapturePrefs.permitted(this) ||
            !HoldCapturePrefs.isStoredEnabled(this)) {
            stopAtOnce()
            return
        }
        ensureChannel()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
        activityResumed = MainActivity.isResumed
        // Android 15 requires the overlay before startForeground for a background start.
        if (!addOverlay()) {
            stopAtOnce()
            return
        }
        try {
            startForegroundNow()
        } catch (_: Exception) {
            removeOverlay()
            stopSelf()
            return
        }
        application.registerActivityLifecycleCallbacks(lifecycleCallbacks)
    }

    /** startForegroundService() must be answered even when stopping at once. */
    private fun stopAtOnce() {
        ensureChannel()
        try {
            startForegroundNow()
        } catch (_: Exception) {
            // Nothing to show; the service stops below.
        }
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!HoldCapturePrefs.supported() ||
            !HoldCapturePrefs.permitted(this) ||
            !HoldCapturePrefs.isStoredEnabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        handler.removeCallbacks(holdRunnable)
        try {
            application.unregisterActivityLifecycleCallbacks(lifecycleCallbacks)
        } catch (_: Exception) {
            // Not registered when startup stopped early.
        }
        touching = false
        gestureId?.let {
            gestureId = null
            HoldCaptureState.update(HoldCaptureGesture(it, HoldCaptureState.CANCELLED, false))
        }
        removeOverlay()
        if (foregroundStarted) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            foregroundStarted = false
        }
        super.onDestroy()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Hold to capture",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Shows the handle for taking a meal photo from any app."
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }

    private fun startForegroundNow() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        foregroundStarted = true
    }

    private fun buildNotification(): android.app.Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        launchIntent.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        )
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_estimate)
            .setContentTitle("Hold to capture is on")
            .setContentText("Hold the handle at the screen edge to open the camera.")
            .setContentIntent(pendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    private fun addOverlay(): Boolean {
        val manager = windowManager ?: return false
        if (!HoldCapturePrefs.permitted(this)) return false
        return try {
            val view = HoldHandleView(this).apply {
                contentDescription = "Hold to take a meal photo"
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                setOnTouchListener { v, event -> handleTouch(v, event) }
            }
            manager.addView(view, buildOverlayParams())
            handleView = view
            overlayAdded = true
            updateHandleVisibility()
            true
        } catch (_: Exception) {
            handleView = null
            overlayAdded = false
            false
        }
    }

    private fun buildOverlayParams(): WindowManager.LayoutParams {
        val metrics = resources.displayMetrics
        val width = dp(HANDLE_WIDTH_DP)
        val height = dp(HANDLE_HEIGHT_DP)
        val y = (metrics.heightPixels * 0.6f - height / 2f).toInt().coerceAtLeast(0)
        return WindowManager.LayoutParams(
            width,
            height,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = 0
            this.y = y
        }
    }

    private fun removeOverlay() {
        val view = handleView ?: return
        handleView = null
        if (overlayAdded) {
            try {
                windowManager?.removeView(view)
            } catch (_: Exception) {
                // The window may already be gone with the process.
            }
        }
        overlayAdded = false
    }

    private fun updateHandleVisibility() {
        val view = handleView ?: return
        val visible = !activityResumed || touching || gestureId != null
        view.visibility = if (visible) View.VISIBLE else View.GONE
    }

    private fun handleTouch(view: View, event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                touching = true
                armed = true
                gestureId = null
                startX = event.rawX
                startY = event.rawY
                handler.removeCallbacks(holdRunnable)
                handler.postDelayed(holdRunnable, HOLD_DELAY_MILLIS)
                updateHandleVisibility()
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                if (!touching) return false
                val dx = event.rawX - startX
                val dy = event.rawY - startY
                val limit = dp(CANCEL_DISTANCE_DP)
                val newArmed = dx * dx + dy * dy <= limit * limit
                if (newArmed != armed) {
                    armed = newArmed
                    val id = gestureId
                    if (id != null) {
                        HoldCaptureState.update(
                            HoldCaptureGesture(id, HoldCaptureState.HOLDING, armed)
                        )
                    }
                }
                return true
            }

            MotionEvent.ACTION_UP -> {
                if (!touching) return false
                handler.removeCallbacks(holdRunnable)
                touching = false
                val id = gestureId
                gestureId = null
                if (id != null) {
                    val phase = if (armed) {
                        HoldCaptureState.RELEASED
                    } else {
                        HoldCaptureState.CANCELLED
                    }
                    HoldCaptureState.update(HoldCaptureGesture(id, phase, armed))
                }
                updateHandleVisibility()
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                if (!touching && gestureId == null) return false
                handler.removeCallbacks(holdRunnable)
                touching = false
                val id = gestureId
                gestureId = null
                if (id != null) {
                    HoldCaptureState.update(
                        HoldCaptureGesture(id, HoldCaptureState.CANCELLED, armed)
                    )
                }
                updateHandleVisibility()
                return true
            }
        }
        return false
    }

    private fun beginHold() {
        if (!touching) return
        val view = handleView ?: return
        val id = UUID.randomUUID().toString()
        gestureId = id
        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        HoldCaptureState.update(HoldCaptureGesture(id, HoldCaptureState.HOLDING, armed))
        launchApp()
    }

    private fun launchApp() {
        try {
            val intent = packageManager.getLaunchIntentForPackage(packageName)
                ?: Intent(this, MainActivity::class.java)
            intent.addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
            )
            startActivity(intent)
        } catch (_: Exception) {
            // The gesture can still be read when the app starts later.
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    private inner class HoldHandleView(context: Context) : View(context) {
        private val density = resources.displayMetrics.density
        private val barPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(150, 24, 28, 32)
            style = Paint.Style.FILL
        }
        private val edgePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(110, 255, 255, 255)
            style = Paint.Style.STROKE
            strokeWidth = 1f * density
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val barWidth = 8f * density
            val barHeight = 64f * density
            val left = (width - barWidth) / 2f
            val top = (height - barHeight) / 2f
            val rect = RectF(left, top, left + barWidth, top + barHeight)
            val radius = barWidth / 2f
            canvas.drawRoundRect(rect, radius, radius, barPaint)
            canvas.drawRoundRect(rect, radius, radius, edgePaint)
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            super.onLayout(changed, left, top, right, bottom)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && width > 0 && height > 0) {
                setSystemGestureExclusionRects(listOf(Rect(0, 0, width, height)))
            }
        }
    }
}
