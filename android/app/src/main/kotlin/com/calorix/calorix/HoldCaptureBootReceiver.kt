package com.calorix.calorix

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

class HoldCaptureBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }
        try {
            if (!HoldCapturePrefs.supported() ||
                !HoldCapturePrefs.isStoredEnabled(context) ||
                !HoldCapturePrefs.permitted(context)) {
                return
            }
            val service = Intent(context, HoldCaptureService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(service)
            } else {
                context.startService(service)
            }
        } catch (_: Exception) {
            // A boot start can be denied; the handle simply stays off.
        }
    }
}
