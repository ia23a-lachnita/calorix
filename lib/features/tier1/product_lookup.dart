import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'local_meal.dart';
import 'off_lookup.dart';

/// The owner's Swiss Shopping server, set at build time
/// (`--dart-define=SWISS_SHOPPING_URL=https://…`); empty leaves it out. Kept
/// out of the source: the repository is public and the server is private.
const swissShoppingUrl = String.fromEnvironment('SWISS_SHOPPING_URL');

enum ProductLookupStatus {
  found,
  several,
  notFound,
  unavailable,
  noLabel,
  invalid
}

/// A product one of several share a number with, to be chosen by name.
class ProductChoice {
  const ProductChoice(
      {required this.chain,
      required this.id,
      required this.name,
      this.size,
      this.imageUrl});
  final String chain, id, name;
  final String? size;

  /// The shop's packshot, loaded from the shop's own image server.
  final String? imageUrl;
  String get shop => shopName(chain);
}

class ProductLookupResult {
  const ProductLookupResult(this.status,
      {this.product, this.choices = const []});
  final ProductLookupStatus status;
  final BarcodeProduct? product;
  final List<ProductChoice> choices;
}

/// A barcode or a shop's article number to its nutrition label.
abstract class ProductLookup {
  /// Digits only: spaces and the dots of a printed number are dropped first.
  Future<ProductLookupResult> find(String code);

  /// The label of one of several products [find] or [search] returned.
  Future<ProductLookupResult> choose(String code, ProductChoice choice);

  /// Products by name: the shops' own products whose labels can be read.
  Future<ProductLookupResult> search(String text);

  /// Whether [search] can be asked at all (it needs Swiss Shopping).
  bool get searchesNames;
}

/// The digits of a typed barcode or article number, or null.
String? productCode(String text) {
  final digits = text.trim().replaceAll(RegExp(r"[\s.'’]"), '');
  return RegExp(r'^[0-9]{6,14}$').hasMatch(digits) ? digits : null;
}

bool _isGtin(String code) {
  try {
    Gtin.parse(code);
    return true;
  } catch (_) {
    return false;
  }
}

String shopName(String chain) => switch (chain) {
      'ottos' => "Otto's",
      '' => '',
      _ => chain[0].toUpperCase() + chain.substring(1),
    };

/// Swiss Shopping first (it knows the shops' own article numbers and labels
/// Open Food Facts lacks), Open Food Facts for any barcode it does not hold.
/// Off the tailnet Swiss Shopping is unreachable and barcodes still resolve.
class StandardProductLookup implements ProductLookup {
  StandardProductLookup({SwissLookup? swiss, OffLookup? off})
      : _swiss = swiss ??
            (swissShoppingUrl.isEmpty
                ? null
                : SwissLookup(Uri.parse(swissShoppingUrl))),
        _off = off ?? OffLookup();
  final SwissLookup? _swiss;
  final OffLookup _off;

  @override
  Future<ProductLookupResult> find(String code) async {
    final gtin = _isGtin(code);
    var swiss = const ProductLookupResult(ProductLookupStatus.notFound);
    if (_swiss != null) swiss = await _swiss.find(code, gtin: gtin);
    if (swiss.status == ProductLookupStatus.found ||
        swiss.status == ProductLookupStatus.several ||
        !gtin) {
      return _swiss == null && !gtin
          ? const ProductLookupResult(ProductLookupStatus.invalid)
          : swiss;
    }
    final off = await _off.lookup(Gtin.parse(code));
    return switch (off.status) {
      OffLookupStatus.found =>
        ProductLookupResult(ProductLookupStatus.found, product: off.product),
      OffLookupStatus.notFound =>
        // Preserve a known missing label or an unsearched unavailable source.
        swiss.status == ProductLookupStatus.noLabel ||
                swiss.status == ProductLookupStatus.unavailable
            ? swiss
            : const ProductLookupResult(ProductLookupStatus.notFound),
      OffLookupStatus.unavailable =>
        const ProductLookupResult(ProductLookupStatus.unavailable),
      OffLookupStatus.malformed =>
        const ProductLookupResult(ProductLookupStatus.noLabel),
    };
  }

  @override
  Future<ProductLookupResult> choose(String code, ProductChoice choice) =>
      _swiss?.label(code, choice) ??
      Future.value(const ProductLookupResult(ProductLookupStatus.unavailable));

  /// Names go to Swiss Shopping only: Open Food Facts' search allows a few
  /// requests a minute and finds the world's products, not the shelf's.
  @override
  bool get searchesNames => _swiss != null;

  @override
  Future<ProductLookupResult> search(String text) =>
      _swiss?.search(text) ??
      Future.value(const ProductLookupResult(ProductLookupStatus.invalid));
}

typedef SwissTransport = Future<OffResponse> Function(Uri uri,
    {String? postJson});

/// Swiss Shopping's search (a barcode or an article number to the shops'
/// products) and product detail (their nutrition label per 100 g or mL).
class SwissLookup {
  SwissLookup(this.base, {SwissTransport? transport})
      : _transport = transport ?? _send;
  final Uri base;
  final SwissTransport _transport;

  Future<Object?> _json(Uri uri, {String? postJson}) async {
    final response = await _transport(uri, postJson: postJson)
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw HttpException('${response.statusCode}');
    }
    final body = jsonDecode(utf8.decode(response.body));
    if (body is! Map || body['ok'] != true) throw const FormatException();
    return body['data'];
  }

  /// Swiss Shopping's search answer, or null when it could not be had.
  Future<Map?> _search(String query, Duration timeout,
      {Iterable<String>? chains}) async {
    try {
      final response = await _transport(base.resolve('/api/search-products'),
          postJson: jsonEncode({
            'query': query,
            if (chains != null) 'chains': [...chains]
          })).timeout(timeout);
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(response.body));
      return decoded is Map && decoded['ok'] == true ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static List<ProductChoice> _choices(Map body) => [
        for (final p in body['data'] is List ? body['data'] as List : const [])
          if (p is Map &&
              p['chain'] is String &&
              p['id'] is String &&
              p['name'] is String)
            ProductChoice(
                chain: p['chain'] as String,
                id: p['id'] as String,
                name: _name(p),
                size: p['size'] is String ? p['size'] as String : null,
                imageUrl: imageAddress(p['image']))
      ];

  /// Swiss Shopping publishes labels for these shops' products only (of 95
  /// results for three searches, 2026-12-03: 91 of Migros' and Coop's had one,
  /// none of Aldi's, Lidl's, Denner's, Volg's or Otto's).
  static const _labelled = {'migros', 'coop'};

  Future<ProductLookupResult> search(String text) async {
    // A name search reaches out to the shops when the catalogue is short.
    final body = await _search(text.trim(), const Duration(seconds: 12),
        chains: _labelled);
    if (body == null) {
      return const ProductLookupResult(ProductLookupStatus.unavailable);
    }
    final byShop = [
      for (final chain in _labelled)
        [
          for (final c in _choices(body))
            if (c.chain == chain && RegExp(r'^[0-9]{6,14}$').hasMatch(c.id)) c
        ]
    ];
    // In turn, so that one shop's many matches do not push the other's out.
    final choices = [
      for (var i = 0; i < 12; i++)
        for (final shop in byShop)
          if (i < shop.length) shop[i]
    ];
    return choices.isEmpty
        ? const ProductLookupResult(ProductLookupStatus.notFound)
        : ProductLookupResult(ProductLookupStatus.several,
            choices: choices.take(12).toList());
  }

  Future<ProductLookupResult> find(String code, {required bool gtin}) async {
    final body = await _search(code, const Duration(seconds: 6));
    if (body == null) {
      return const ProductLookupResult(ProductLookupStatus.unavailable);
    }
    final match =
        body['metadata'] is Map ? (body['metadata'] as Map)['barcode'] : null;
    final exact = match is Map && match['exactKeys'] is List
        ? (match['exactKeys'] as List).whereType<String>().toList()
        : <String>[];
    final choices = _choices(body);
    // One article at several shops (Coop and Migros share 4,437 barcodes):
    // the first whose label is published.
    final same = [
      for (final key in exact)
        ...choices.where((c) => '${c.chain}:${c.id}' == key)
    ];
    for (final choice in same) {
      final label = await this.label(code, choice);
      if (label.status != ProductLookupStatus.noLabel) return label;
    }
    if (same.isNotEmpty) {
      return const ProductLookupResult(ProductLookupStatus.noLabel);
    }
    // A barcode's other results are similar products, not this one; an
    // article number's several are the products that share it.
    if (gtin || choices.isEmpty) {
      return const ProductLookupResult(ProductLookupStatus.notFound);
    }
    return ProductLookupResult(ProductLookupStatus.several,
        choices: choices.take(8).toList());
  }

  Future<ProductLookupResult> label(String code, ProductChoice choice) async {
    final Object? data;
    try {
      data = await _json(base
          .resolve('/api/product-detail')
          .replace(queryParameters: {'chain': choice.chain, 'id': choice.id}));
    } catch (_) {
      return const ProductLookupResult(ProductLookupStatus.unavailable);
    }
    try {
      final n = data is Map ? data['nutrition'] : null;
      if (n is! Map) {
        return const ProductLookupResult(ProductLookupStatus.noLabel);
      }
      double? num_(String key) =>
          n[key] is num ? (n[key] as num).toDouble() : null;
      final kcal = num_('energyKcal') ??
          (num_('energyKj') == null ? null : num_('energyKj')! / 4.184);
      if (kcal == null) {
        return const ProductLookupResult(ProductLookupStatus.noLabel);
      }
      final unit = switch (n['per']) {
        'g' => BarcodeUnit.g,
        'ml' => BarcodeUnit.ml,
        _ => null,
      };
      if (unit == null) {
        return const ProductLookupResult(ProductLookupStatus.noLabel);
      }
      final pack = _size(choice.size);
      return ProductLookupResult(ProductLookupStatus.found,
          product: BarcodeProduct(
              name: choice.name.length > 160
                  ? choice.name.substring(0, 160)
                  : choice.name,
              code: code,
              source: swissSource,
              shop: choice.shop,
              imageUrl: choice.imageUrl,
              basis: BarcodeNutritionBasis(
                  quantity: BarcodeQuantity(amount: 100, unit: unit),
                  nutrients: Tier1Nutrients(
                      kcal: kcal,
                      proteinG: num_('protein'),
                      carbsG: num_('carbs'),
                      fatG: num_('fat')),
                  sugarsG: num_('sugar'),
                  labelSource: 'packaging'),
              productQuantity: pack?.unit == unit ? pack : null));
    } catch (_) {
      return const ProductLookupResult(ProductLookupStatus.noLabel);
    }
  }

  /// "Alnatura Reiswaffeln, Bio, Rote Beete & Apfel": the shop's brand, name
  /// and variant, the brand once.
  static String _name(Map p) {
    final name = (p['name'] as String).trim();
    final brand = p['brand'] is String ? (p['brand'] as String).trim() : '';
    final variant =
        p['variant'] is String ? (p['variant'] as String).trim() : '';
    final head =
        brand.isEmpty || name.toLowerCase().startsWith(brand.toLowerCase())
            ? name
            : '$brand $name';
    return variant.isEmpty ? head : '$head, $variant';
  }

  /// A plain pack size ("23.5g", "1 l", "500ml"); a multipack is left out.
  static BarcodeQuantity? _size(String? size) {
    final m = RegExp(r'^\s*([0-9]+(?:[.,][0-9]+)?)\s*(kg|g|ml|cl|dl|l)\s*$',
            caseSensitive: false)
        .firstMatch(size ?? '');
    if (m == null) return null;
    final value = double.parse(m.group(1)!.replaceAll(',', '.'));
    final (factor, unit) = switch (m.group(2)!.toLowerCase()) {
      'kg' => (1000.0, BarcodeUnit.g),
      'g' => (1.0, BarcodeUnit.g),
      'l' => (1000.0, BarcodeUnit.ml),
      'dl' => (100.0, BarcodeUnit.ml),
      'cl' => (10.0, BarcodeUnit.ml),
      _ => (1.0, BarcodeUnit.ml),
    };
    if (value <= 0) return null;
    return BarcodeQuantity(amount: value * factor, unit: unit);
  }

  static Future<OffResponse> _send(Uri uri, {String? postJson}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = postJson == null
          ? await client.getUrl(uri)
          : await client.postUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (postJson != null) {
        request.headers.contentType = ContentType.json;
        request.write(postJson);
      }
      final response = await request.close();
      final bytes = BytesBuilder(copy: false);
      var length = 0;
      await for (final chunk in response) {
        length += chunk.length;
        if (length > 2 * 1024 * 1024) {
          throw const FormatException('Response too large');
        }
        bytes.add(chunk);
      }
      return OffResponse(response.statusCode, bytes.takeBytes());
    } finally {
      client.close(force: true);
    }
  }
}
