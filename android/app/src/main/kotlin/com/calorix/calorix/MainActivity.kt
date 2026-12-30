package com.calorix.calorix

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        @Volatile
        var isResumed: Boolean = false
    }

    private var mealExport: MealExportHandler? = null
    private var barcodeScanner: BarcodeScannerHandler? = null
    private var holdCapture: HoldCaptureHandler? = null

    private val channelName = "com.calorix.calorix/system_ui"
    private val estimateOfflineHintChannelName = "com.calorix.calorix/estimate_offline_hint"
    private var insetsController: WindowInsetsControllerCompat? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        mealExport?.close()
        mealExport = MealExportHandler(this, flutterEngine.dartExecutor.binaryMessenger)
        barcodeScanner?.close()
        barcodeScanner = BarcodeScannerHandler(this, flutterEngine.dartExecutor.binaryMessenger)
        holdCapture?.close()
        holdCapture = HoldCaptureHandler(this, flutterEngine.dartExecutor.binaryMessenger)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            channelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "hideSystemBars" -> {
                    hideSystemBars()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            estimateOfflineHintChannelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // Older versions require foreground support in the worker.
                "canExpedite" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        mealExport?.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        barcodeScanner?.close()
        barcodeScanner = null
        mealExport?.close()
        mealExport = null
        holdCapture?.close()
        holdCapture = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        isResumed = true
    }

    override fun onPause() {
        isResumed = false
        super.onPause()
    }

    override fun onDestroy() {
        isResumed = false
        barcodeScanner?.close()
        barcodeScanner = null
        mealExport?.close()
        mealExport = null
        holdCapture?.close()
        holdCapture = null
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ensureInsetsController()
    }

    override fun onPostResume() {
        super.onPostResume()
        hideSystemBars()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    private fun ensureInsetsController() {
        val w = window ?: return
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            w.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            w.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        WindowCompat.setDecorFitsSystemWindows(w, false)
        insetsController = WindowCompat.getInsetsController(w, w.decorView)
    }

    private fun hideSystemBars() {
        ensureInsetsController()
        insetsController?.let { controller ->
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        }
    }
}
