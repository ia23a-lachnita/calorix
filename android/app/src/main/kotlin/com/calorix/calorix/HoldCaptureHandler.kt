package com.calorix.calorix

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Bridges the Flutter hold-to-capture preference and gesture stream. */
class HoldCaptureHandler(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "com.calorix.calorix/hold_capture"
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private var closed = false
    private val gestureListener: (HoldCaptureGesture) -> Unit = { gesture ->
        if (!closed) {
            try {
                channel.invokeMethod("gesture", gesture.toMap())
            } catch (_: Exception) {
                // The Dart engine may be detaching; current() catches up on restart.
            }
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (closed) {
                result.error("closed", "Hold capture is closed.", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "status" -> result.success(HoldCapturePrefs.status(activity))
                "setEnabled" -> {
                    val enabled = call.arguments as? Boolean
                    if (enabled == null) {
                        result.error("invalid_argument", "Expected a boolean.", null)
                    } else {
                        result.success(setEnabled(enabled))
                    }
                }
                "openPermission" -> {
                    openPermission()
                    result.success(null)
                }
                "current" -> result.success(HoldCaptureState.current()?.toMap())
                else -> result.notImplemented()
            }
        }
        HoldCaptureState.addListener(gestureListener)
    }

    private fun setEnabled(enabled: Boolean): Boolean {
        val context = activity.applicationContext
        if (!enabled) {
            HoldCapturePrefs.setStoredEnabled(context, false)
            try {
                context.stopService(Intent(context, HoldCaptureService::class.java))
            } catch (_: Exception) {
                // Already stopped.
            }
            return false
        }
        if (!HoldCapturePrefs.supported() || !HoldCapturePrefs.permitted(context)) {
            return false
        }
        HoldCapturePrefs.setStoredEnabled(context, true)
        return try {
            val intent = Intent(context, HoldCaptureService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
            true
        } catch (_: Exception) {
            HoldCapturePrefs.setStoredEnabled(context, false)
            false
        }
    }

    private fun openPermission() {
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${activity.packageName}")
            )
            activity.startActivity(intent)
        } catch (_: Exception) {
            // The preference stays off if no permission activity exists.
        }
    }

    fun close() {
        if (closed) return
        closed = true
        channel.setMethodCallHandler(null)
        HoldCaptureState.removeListener(gestureListener)
    }
}
