import 'dart:convert';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('GTIN validates length and checksum and retains leading zeros', () {
    final gtin = Gtin.parse('0036000291452');
    expect(gtin.digits, '0036000291452');
    expect(gtin.canonical14, '00036000291452');
    for (final invalid in [
      '36000291452',
      '0036000291453',
      ' 0036000291452',
      '１２３４５６７８'
    ]) {
      expect(() => Gtin.parse(invalid), throwsFormatException);
    }
    expect(Gtin.parse('96385074').canonical14, '00000096385074');
    expect(Gtin.parse('036000291452').canonical14, gtin.canonical14);
  });
  test('OFF returns explicit zero and missing macros with verified provenance',
      () async {
    Uri? requested;
    final lookup = OffLookup(transport: (uri) async {
      requested = uri;
      return OffResponse(
          200,
          utf8.encode(jsonEncode({
            'status': 'success',
            'result': {'id': 'product_found'},
            'product': {
              'code': '5449000131805',
              'product_name': 'Zero',
              'image_front_small_url':
                  'https://images.openfoodfacts.org/images/products/544/900/013/1805/front_en.200.jpg',
              'serving_quantity': 330,
              'serving_quantity_unit': 'ml',
              'nutrition': {
                'input_sets': [
                  {
                    'source': 'packaging',
                    'preparation': 'as_sold',
                    'per_quantity': 100,
                    'per_unit': 'ml',
                    'nutrients': {
                      'energy-kcal': {'value': 0, 'unit': 'kcal'},
                      'energy-kj': {'value': 0.9, 'unit': 'kJ'},
                      'proteins': {'value': 0, 'unit': 'g'},
                      'carbohydrates': {'value': 0, 'unit': 'g'}
                    }
                  }
                ]
              }
            }
          })));
    });
    final result = await lookup.lookup(Gtin.parse('5449000131805'));
    expect(result.status, OffLookupStatus.found);
    expect(requested!.path, endsWith('/5449000131805'));
    expect(requested!.queryParameters['fields'],
        contains('image_front_small_url'));
    expect(result.product!.imageUrl, endsWith('/front_en.200.jpg'));
    final product = result.product!;
    expect(product.basis.quantity.unit, BarcodeUnit.ml);
    expect(product.servingQuantity!.amount, 330);
    expect(product.productQuantity, isNull);
    final total =
        product.scale(const BarcodeQuantity(amount: 330, unit: BarcodeUnit.ml));
    expect(total.kcal, 0);
    expect(total.proteinG, 0);
    expect(total.fatG, isNull);
    final restored = BarcodeProduct.fromJson(product.toJson());
    expect(
        restored
            .scale(const BarcodeQuantity(amount: 100, unit: BarcodeUnit.ml))
            .kcal,
        0);
    expect(
        () => product
            .scale(const BarcodeQuantity(amount: 1, unit: BarcodeUnit.g)),
        throwsArgumentError);
    expect(
        () => product
            .scale(const BarcodeQuantity(amount: 0, unit: BarcodeUnit.ml)),
        throwsArgumentError);
  });
  test('rejects unknown basis, mismatched identity and provider failures',
      () async {
    Future<OffLookupResult> run(Map<String, dynamic> product) => OffLookup(
        transport: (_) async => OffResponse(
            200,
            utf8.encode(jsonEncode({
              'status': 'success',
              'result': {'id': 'product_found'},
              'product': product
            })))).lookup(Gtin.parse('3017620422003'));
    final base = <String, dynamic>{
      'code': '3017620422003',
      'product_name': 'Food',
      'nutrition': {'input_sets': []}
    };
    expect((await run(base)).status, OffLookupStatus.malformed);
    expect(
        (await run({
          ...base,
          'serving_quantity_unit': 'g',
          'code': '5449000131805'
        }))
            .status,
        OffLookupStatus.malformed);
    final good = await run({
      ...base,
      'nutrition': {
        'input_sets': [
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per_quantity': 100,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'value': 539, 'unit': 'kcal'}
            }
          }
        ]
      }
    });
    expect(good.status, OffLookupStatus.found);
    expect(good.product!.servingQuantity, isNull);
    expect(good.product!.productQuantity, isNull);
    expect(
        (await OffLookup(transport: (_) async => const OffResponse(404, []))
                .lookup(Gtin.parse('3017620422003')))
            .status,
        OffLookupStatus.notFound);
    expect(
        (await OffLookup(transport: (_) async => throw Exception())
                .lookup(Gtin.parse('3017620422003')))
            .status,
        OffLookupStatus.unavailable);
  });
  test('uses coherent declared as-sold sets and selects matching volume',
      () async {
    Map<String, dynamic> set(String source, String unit, double amount,
            double kcal, double protein) =>
        {
          'source': source,
          'preparation': 'as_sold',
          'per_quantity': amount,
          'per_unit': unit,
          'nutrients': {
            'energy-kcal': {'unit': 'kcal', 'value': kcal},
            'proteins': {'unit': 'g', 'value': protein},
            'sugars': {'unit': 'g', 'value': 0}
          }
        };
    Future<BarcodeProduct> find(
        String code, List<Map<String, dynamic>> sets, String unit) async {
      final payload = {
        'status': 'success',
        'result': {'id': 'product_found'},
        'product': {
          'code': code,
          'product_name': 'Example',
          'serving_quantity': 330,
          'serving_quantity_unit': unit,
          'nutrition': {'input_sets': sets}
        }
      };
      final r = await OffLookup(
              transport: (_) async =>
                  OffResponse(200, utf8.encode(jsonEncode(payload))))
          .lookup(Gtin.parse(code));
      expect(r.status, OffLookupStatus.found);
      return r.product!;
    }

    final cola = await find(
        '5449000131805',
        [set('packaging', 'g', 100, 0, 0), set('packaging', 'ml', 330, 1, 0)],
        'ml');
    expect(cola.basis.quantity.amount, 330);
    expect(cola.basis.quantity.unit, BarcodeUnit.ml);
    expect(
        cola
            .scale(const BarcodeQuantity(amount: 330, unit: BarcodeUnit.ml))
            .kcal,
        1);
    expect(cola.basis.sugarsG, 0);
    final food = await find(
        '3017620422003',
        [
          set('packaging', 'g', 100, 539, 30),
          set('manufacturer', 'g', 100, 539, 6.3),
          set('estimate', 'g', 100, 400, 99)
        ],
        'g');
    expect(food.basis.nutrients.proteinG, 6.3);
  });
  test('exposes an explicit manufacturer serving when top-level is absent',
      () async {
    final product = {
      'code': '3017620422003',
      'product_name': 'Food',
      'nutrition': {
        'input_sets': [
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per': '100g',
            'per_quantity': 100,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'unit': 'kcal', 'value': 539}
            }
          },
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per': 'serving',
            'per_quantity': 15,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'unit': 'kcal', 'value': 80}
            }
          },
        ]
      }
    };
    final lookup = OffLookup(
        transport: (_) async => OffResponse(
            200,
            utf8.encode(jsonEncode({
              'status': 'success',
              'result': {'id': 'product_found'},
              'product': product
            }))));
    final result = await lookup.lookup(Gtin.parse('3017620422003'));
    expect(result.status, OffLookupStatus.found);
    expect(result.product!.basis.quantity.amount, 100);
    expect(result.product!.servingQuantity!.amount, 15);
  });

  test('two disagreeing manufacturer servings give no serving', () async {
    final product = {
      'code': '3017620422003',
      'product_name': 'Food',
      'nutrition': {
        'input_sets': [
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per': '100g',
            'per_quantity': 100,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'unit': 'kcal', 'value': 539}
            }
          },
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per': 'serving',
            'per_quantity': 15,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'unit': 'kcal', 'value': 80}
            }
          },
          {
            'source': 'manufacturer',
            'preparation': 'as_sold',
            'per': 'serving',
            'per_quantity': 30,
            'per_unit': 'g',
            'nutrients': {
              'energy-kcal': {'unit': 'kcal', 'value': 160}
            }
          },
        ]
      }
    };
    final lookup = OffLookup(
        transport: (_) async => OffResponse(
            200,
            utf8.encode(jsonEncode({
              'status': 'success_with_warnings',
              'result': {'id': 'product_found'},
              'product': product
            }))));
    final result = await lookup.lookup(Gtin.parse('3017620422003'));
    expect(result.status, OffLookupStatus.found);
    expect(result.product!.servingQuantity, isNull);
  });
}
