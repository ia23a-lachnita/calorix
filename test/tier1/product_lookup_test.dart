import 'dart:convert';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:calorix/features/tier1/product_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

// Swiss Shopping's own answers for the Alnatura rice cakes (2026-12-02).
const _riceCakes = {
  'id': '100049700',
  'chain': 'migros',
  'name': 'Reiswaffeln',
  'brand': 'Alnatura',
  'variant': 'Bio, Rote Beete & Apfel',
  'size': '23.5g',
  'image': 'https://image.migros.ch/rice.png',
};
const _riceLabel = {
  'chain': 'migros',
  'productId': '100049700',
  'nutrition': {
    'energyKcal': 372,
    'protein': 6.9,
    'carbs': 81,
    'fat': 1.8,
    'sugar': 13,
    'per': 'g'
  }
};

OffResponse _ok(Object body) => OffResponse(200, utf8.encode(jsonEncode(body)));

/// A Swiss Shopping that answers a search with [data] and [exactKeys], and a
/// product detail with [label]; [down] refuses every call.
SwissLookup _swiss(
    {List<Map<String, Object>> data = const [],
    List<String> exactKeys = const [],
    Object? label = _riceLabel,
    bool down = false,
    List<String>? calls}) {
  return SwissLookup(Uri.parse('https://swiss.test'),
      transport: (uri, {postJson}) async {
    calls?.add(postJson == null ? uri.toString() : '${uri.path} $postJson');
    if (down) throw Exception('offline');
    if (uri.path == '/api/search-products') {
      return _ok({
        'ok': true,
        'data': data,
        'metadata': {
          'barcode': {'exactKeys': exactKeys}
        }
      });
    }
    return _ok({'ok': true, 'data': label});
  });
}

class _Off extends OffLookup {
  _Off(this.result);
  final OffLookupResult result;
  final asked = <String>[];
  @override
  Future<OffLookupResult> lookup(Gtin gtin) async {
    asked.add(gtin.digits);
    return result;
  }
}

BarcodeProduct _offProduct(String code) => BarcodeProduct(
    name: 'Cola',
    code: code,
    basis: BarcodeNutritionBasis(
        quantity: const BarcodeQuantity(amount: 100, unit: BarcodeUnit.ml),
        nutrients: Tier1Nutrients(kcal: 42),
        labelSource: 'packaging'));

void main() {
  test('a typed number keeps its digits; letters and short numbers are refused',
      () {
    expect(productCode(' 104 238 200 000 '), '104238200000');
    expect(productCode('4.541.900'), '4541900');
    expect(productCode('12345'), isNull);
    expect(productCode('Cola'), isNull);
  });

  test("a Migros article number finds the shop's label and its pack", () async {
    final calls = <String>[];
    final off = _Off(const OffLookupResult(OffLookupStatus.notFound));
    final result = await StandardProductLookup(
            swiss: _swiss(
                data: [_riceCakes],
                exactKeys: ['migros:100049700'],
                calls: calls),
            off: off)
        .find('104238200000');
    final p = result.product!;
    expect(result.status, ProductLookupStatus.found);
    expect(p.name, 'Alnatura Reiswaffeln, Bio, Rote Beete & Apfel');
    expect((p.source, p.shop, p.code), (swissSource, 'Migros', '104238200000'));
    expect(p.basis.nutrients.kcal, 372);
    expect(p.basis.sugarsG, 13);
    expect(p.productQuantity!.amount, 23.5);
    expect(calls.last,
        'https://swiss.test/api/product-detail?chain=migros&id=100049700');
    expect(off.asked, isEmpty);
    // Saved with the meal, it opens again as Swiss Shopping's.
    final back = BarcodeProduct.fromJson(jsonDecode(jsonEncode(p.toJson())));
    expect((back.source, back.shop, back.code),
        (swissSource, 'Migros', '104238200000'));
  });

  test(
      'a number several products share lists them, and a choice gives its label',
      () async {
    final lookup = StandardProductLookup(
        swiss: _swiss(data: [
          _riceCakes,
          {'id': '1042382', 'chain': 'coop', 'name': 'Apfelsaft', 'size': '1l'},
        ]),
        off: _Off(const OffLookupResult(OffLookupStatus.notFound)));
    final several = await lookup.find('1042382');
    expect(several.status, ProductLookupStatus.several);
    expect(several.choices.map((c) => '${c.shop} ${c.name}'), [
      'Migros Alnatura Reiswaffeln, Bio, Rote Beete & Apfel',
      'Coop Apfelsaft'
    ]);
    final chosen = await lookup.choose('1042382', several.choices.first);
    expect(chosen.product!.basis.nutrients.kcal, 372);
  });

  test("a barcode Swiss Shopping does not hold goes to Open Food Facts",
      () async {
    final off = _Off(
        OffLookupResult(OffLookupStatus.found, _offProduct('5449000131805')));
    // Similar products for an unknown code are not this product.
    final result =
        await StandardProductLookup(swiss: _swiss(data: [_riceCakes]), off: off)
            .find('5449000131805');
    expect(result.product!.source, offSource);
    expect(off.asked, ['5449000131805']);
  });

  test('off the tailnet barcodes still resolve, article numbers say so',
      () async {
    final off = _Off(
        OffLookupResult(OffLookupStatus.found, _offProduct('5449000131805')));
    final lookup = StandardProductLookup(swiss: _swiss(down: true), off: off);
    expect(
        (await lookup.find('5449000131805')).status, ProductLookupStatus.found);
    // A Coop number (seven digits, no barcode) needs Swiss Shopping.
    expect(
        (await lookup.find('3755652')).status, ProductLookupStatus.unavailable);
  });

  test('a missing OFF barcode does not hide that Swiss Shopping was down',
      () async {
    final lookup = StandardProductLookup(
        swiss: _swiss(down: true),
        off: _Off(const OffLookupResult(OffLookupStatus.notFound)));
    expect((await lookup.find('5449000131805')).status,
        ProductLookupStatus.unavailable);
  });

  test('a Swiss label needs an unambiguous nutrition unit', () async {
    for (final per in [null, 'serving']) {
      final result = await StandardProductLookup(
              swiss: _swiss(data: [
                _riceCakes
              ], exactKeys: [
                'migros:100049700'
              ], label: {
                'nutrition': {'energyKcal': 372, if (per != null) 'per': per}
              }),
              off: _Off(const OffLookupResult(OffLookupStatus.notFound)))
          .find('104238200000');
      expect(result.status, ProductLookupStatus.noLabel);
    }
  });

  test('a name lists Migros and Coop products, the others have no labels',
      () async {
    final calls = <String>[];
    final lookup = StandardProductLookup(
        swiss: _swiss(data: [
          {'id': 'denner:1023863', 'chain': 'denner', 'name': 'Reiswaffeln'},
          _riceCakes,
          {
            'id': '4287291',
            'chain': 'coop',
            'name': 'Reiswaffeln mit Salz',
            'image': 'http://insecure.example/rice.png'
          },
        ], calls: calls),
        off: _Off(const OffLookupResult(OffLookupStatus.notFound)));
    expect(lookup.searchesNames, isTrue);
    final result = await lookup.search(' Reiswaffeln ');
    expect(calls.single,
        '/api/search-products {"query":"Reiswaffeln","chains":["migros","coop"]}');
    expect(result.status, ProductLookupStatus.several);
    expect(result.choices.map((c) => '${c.shop} ${c.id} ${c.imageUrl}'), [
      'Migros 100049700 https://image.migros.ch/rice.png',
      // Only https pictures are loaded.
      'Coop 4287291 null'
    ]);
    final chosen = await lookup.choose('100049700', result.choices.first);
    expect(chosen.product!.imageUrl, 'https://image.migros.ch/rice.png');
    final back = BarcodeProduct.fromJson(
        jsonDecode(jsonEncode(chosen.product!.toJson())));
    expect(back.imageUrl, 'https://image.migros.ch/rice.png');
  });

  test('one shop with many matches does not push the other out', () async {
    final result = await StandardProductLookup(
        swiss: _swiss(data: [
          for (var i = 0; i < 20; i++)
            {'id': '${100000 + i}', 'chain': 'migros', 'name': 'Joghurt $i'},
          {'id': '200000', 'chain': 'coop', 'name': 'Joghurt'},
          {'id': '200001', 'chain': 'coop', 'name': 'Joghurt Bio'},
        ]),
        off: _Off(const OffLookupResult(OffLookupStatus.notFound)))
        .search('Joghurt');
    expect(result.choices, hasLength(12));
    expect(result.choices.take(5).map((c) => c.id),
        ['100000', '200000', '100001', '200001', '100002']);
  });

  test('without Swiss Shopping a name cannot be searched', () async {
    final lookup = StandardProductLookup(
        off: _Off(const OffLookupResult(OffLookupStatus.notFound)));
    if (swissShoppingUrl.isEmpty) expect(lookup.searchesNames, isFalse);
    expect(
        (await StandardProductLookup(swiss: _swiss(down: true)).search('Milch'))
            .status,
        ProductLookupStatus.unavailable);
  });

  test('a held article without a published label says it has none', () async {
    final result = await StandardProductLookup(
            swiss: _swiss(
                data: [_riceCakes],
                exactKeys: ['migros:100049700'],
                label: {'chain': 'migros', 'productId': '100049700'}),
            off: _Off(const OffLookupResult(OffLookupStatus.notFound)))
        .find('104238200000');
    expect(result.status, ProductLookupStatus.noLabel);
  });
}
