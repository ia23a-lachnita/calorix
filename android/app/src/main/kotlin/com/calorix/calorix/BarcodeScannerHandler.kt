package com.calorix.calorix

import android.app.Activity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Opens Google's on-device retail scanner; no lookup or image is sent by Ravlo. */
class BarcodeScannerHandler(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.calorix.calorix/barcode_scanner")
    private var pending: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "scan") {
                result.notImplemented()
            } else if (pending != null) {
                result.error("scanner_busy", "A barcode scan is already open.", null)
            } else {
                pending = result
                try {
                    val options = GmsBarcodeScannerOptions.Builder()
                        .setBarcodeFormats(Barcode.FORMAT_EAN_13, Barcode.FORMAT_EAN_8,
                            Barcode.FORMAT_UPC_A, Barcode.FORMAT_UPC_E, Barcode.FORMAT_ITF)
                        .build()
                    GmsBarcodeScanning.getClient(activity, options).startScan()
                        .addOnSuccessListener { barcode ->
                            val format = when (barcode.format) {
                                Barcode.FORMAT_EAN_13 -> "ean13"
                                Barcode.FORMAT_EAN_8 -> "ean8"
                                Barcode.FORMAT_UPC_A -> "upca"
                                Barcode.FORMAT_UPC_E -> "upce"
                                Barcode.FORMAT_ITF -> "itf"
                                else -> null
                            }
                            val value = barcode.rawValue
                            if (format == null || value == null) {
                                finishError("invalid_barcode", "Could not read a retail barcode.")
                            } else {
                                finish(mapOf("value" to value, "format" to format))
                            }
                        }
                        .addOnCanceledListener { finish(null) }
                        .addOnFailureListener { error ->
                            if ((error is MlKitException && error.errorCode == MlKitException.CODE_SCANNER_CANCELLED) ||
                                (error is ApiException && error.statusCode == CommonStatusCodes.CANCELED)) {
                                finish(null)
                            } else {
                                finishError("scanner_unavailable", "Barcode scanner unavailable. Enter the code instead.")
                            }
                        }
                } catch (_: Exception) {
                    finishError("scanner_unavailable", "Barcode scanner unavailable. Enter the code instead.")
                }
            }
        }
    }

    private fun finish(value: Any?) {
        val result = pending ?: return
        pending = null
        result.success(value)
    }

    private fun finishError(code: String, message: String) {
        val result = pending ?: return
        pending = null
        result.error(code, message, null)
    }

    fun close() {
        channel.setMethodCallHandler(null)
        pending = null
    }
}
