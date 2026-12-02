import 'package:flutter/services.dart';

import 'off_lookup.dart' show Gtin;

const _channel = MethodChannel('com.calorix.calorix/barcode_scanner');

/// Opens the platform scanner. Cancellation returns null; platform or invalid
/// barcode errors are reported as [PlatformException]. No lookup is made.
Future<String?> scanRetailBarcode() async {
  final result = await _channel.invokeMapMethod<String, Object?>('scan');
  if (result == null) return null;
  final value = result['value'];
  final format = result['format'];
  if (value is! String || format is! String) throw _invalid();
  return _retailDigits(value, format) ?? (throw _invalid());
}

/// The retail barcode in a photo already on the phone, read on the phone, or
/// null when there is none or the reader is unavailable.
Future<String?> readPhotoBarcode(String path) async {
  try {
    // ML Kit answers with a code or nothing; no timer of our own.
    final result = await _channel
        .invokeMapMethod<String, Object?>('readPhoto', {'path': path});
    final value = result?['value'], format = result?['format'];
    return value is String && format is String
        ? _retailDigits(value, format)
        : null;
  } catch (_) {
    return null;
  }
}

/// The meal editor's photo reader; tests put a fake in its place.
Future<String?> Function(String path) photoBarcodeReader = readPhotoBarcode;

/// A scanned value as the GTIN it encodes, or null.
String? _retailDigits(String value, String format) {
  String? digits;
  switch (format) {
    case 'ean8':
      if (value.length == 8) digits = value;
    case 'ean13':
      if (value.length == 13) digits = value;
    case 'itf':
      if (value.length == 14) digits = value;
    case 'upca':
      if (value.length == 12) digits = value;
    case 'upce':
      if (RegExp(r'^[01][0-9]{7}$').hasMatch(value)) {
        final n = value[0],
            a = value.substring(1, 3),
            b = value[3],
            c = value[4],
            d = value[5],
            e = value[6];
        final check = value[7];
        digits = switch (e) {
          '0' || '1' || '2' => '$n$a${e}0000$b$c$d$check',
          '3' => '$n$a${b}00000$c$d$check',
          '4' => '$n$a$b${c}00000$d$check',
          _ => '$n$a$b$c${d}0000$e$check',
        };
      }
  }
  if (digits == null) return null;
  try {
    return Gtin.parse(digits).digits;
  } on FormatException {
    return null;
  }
}

PlatformException _invalid() => PlatformException(
    code: 'invalid_barcode', message: 'Could not read a valid retail barcode.');
