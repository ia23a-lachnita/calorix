import 'package:calorix/features/tier1/barcode_scanner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.calorix.calorix/barcode_scanner');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('retains leading zeros and validates retail GTIN', () async {
    messenger.setMockMethodCallHandler(channel, (_) async =>
        <String, Object>{'value': '0036000291452', 'format': 'ean13'});
    expect(await scanRetailBarcode(), '0036000291452');
  });

  test('expands UPC-E to equivalent GTIN-12', () async {
    messenger.setMockMethodCallHandler(channel, (_) async =>
        <String, Object>{'value': '04252614', 'format': 'upce'});
    expect(await scanRetailBarcode(), '042100005264');
  });

  test('ITF must be a valid 14-digit retail code', () async {
    messenger.setMockMethodCallHandler(channel, (_) async =>
        <String, Object>{'value': '12345678901231', 'format': 'itf'});
    expect(await scanRetailBarcode(), '12345678901231');
    messenger.setMockMethodCallHandler(channel, (_) async =>
        <String, Object>{'value': '123456', 'format': 'itf'});
    await expectLater(scanRetailBarcode(), throwsA(isA<PlatformException>()
        .having((e) => e.code, 'code', 'invalid_barcode')));
  });

  test('cancel is null and scanner errors stay structured', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await scanRetailBarcode(), isNull);
    messenger.setMockMethodCallHandler(channel, (_) async =>
        throw PlatformException(code: 'scanner_unavailable'));
    await expectLater(scanRetailBarcode(), throwsA(isA<PlatformException>()
        .having((e) => e.code, 'code', 'scanner_unavailable')));
  });

  test('invalid check digit or malformed response raises structured error', () async {
    messenger.setMockMethodCallHandler(channel, (_) async =>
        <String, Object>{'value': '0036000291453', 'format': 'ean13'});
    await expectLater(scanRetailBarcode(), throwsA(isA<PlatformException>()
        .having((e) => e.code, 'code', 'invalid_barcode')));
  });
}
