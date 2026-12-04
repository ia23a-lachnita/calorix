package com.calorix.calorix

import android.app.Activity
import android.net.Uri
import java.io.File
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.common.InputImage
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
            if (call.method == "readPhoto") {
                readPhoto(call.argument<String>("path"), result)
            } else if (call.method != "scan") {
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
                            val format = formatName(barcode.format)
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
                            } else if (error is MlKitException && error.errorCode == MlKitException.CODE_SCANNER_UNAVAILABLE) {
                                finishError("scanner_module_unavailable", "Barcode scanner is not ready.")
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

    private fun formatName(format: Int): String? = when (format) {
        Barcode.FORMAT_EAN_13 -> "ean13"
        Barcode.FORMAT_EAN_8 -> "ean8"
        Barcode.FORMAT_UPC_A -> "upca"
        Barcode.FORMAT_UPC_E -> "upce"
        Barcode.FORMAT_ITF -> "itf"
        else -> null
    }

    /** The first retail barcode in a photo on the phone, or null; the photo stays on the phone. */
    private fun readPhoto(path: String?, result: MethodChannel.Result) {
        val file = path?.let { File(it) }
        if (file == null || !file.isFile) {
            result.success(null)
            return
        }
        try {
            val options = BarcodeScannerOptions.Builder()
                .setBarcodeFormats(Barcode.FORMAT_EAN_13, Barcode.FORMAT_EAN_8,
                    Barcode.FORMAT_UPC_A, Barcode.FORMAT_UPC_E, Barcode.FORMAT_ITF)
                .build()
            val scanner = BarcodeScanning.getClient(options)
            scanner.process(InputImage.fromFilePath(activity, Uri.fromFile(file)))
                .addOnSuccessListener { codes ->
                    val code = codes.firstOrNull { formatName(it.format) != null && it.rawValue != null }
                    result.success(code?.let { mapOf("value" to it.rawValue, "format" to formatName(it.format)) })
                }
                .addOnFailureListener { result.success(null) }
                .addOnCompleteListener { scanner.close() }
        } catch (_: Exception) {
            result.success(null)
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
