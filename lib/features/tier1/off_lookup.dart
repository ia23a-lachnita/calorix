import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'local_meal.dart';

/// A checked GS1 identifier. Leading zeroes are part of the observed input.
class Gtin {
  Gtin._(this.digits);
  final String digits;
  String get canonical14 => digits.padLeft(14, '0');

  factory Gtin.parse(String digits) {
    if (!RegExp(r'^(?:[0-9]{8}|[0-9]{12}|[0-9]{13}|[0-9]{14})$')
        .hasMatch(digits)) {
      throw const FormatException('Invalid GTIN length or characters');
    }
    var sum = 0;
    for (var i = digits.length - 2, position = 0; i >= 0; i--, position++) {
      sum += int.parse(digits[i]) * (position.isEven ? 3 : 1);
    }
    if ((10 - sum % 10) % 10 != int.parse(digits[digits.length - 1])) {
      throw const FormatException('Invalid GTIN check digit');
    }
    return Gtin._(digits);
  }
}

enum BarcodeUnit { g, ml }

class BarcodeQuantity {
  const BarcodeQuantity({required this.amount, required this.unit});
  final double amount;
  final BarcodeUnit unit;
  void validate() {
    if (!amount.isFinite || amount <= 0 || amount > 1000000) {
      throw ArgumentError.value(amount, 'amount');
    }
  }

  Map<String, dynamic> toJson() => {'amount': amount, 'unit': unit.name};
  factory BarcodeQuantity.fromJson(Object? value) {
    if (value is! Map || value['amount'] is! num) {
      throw const FormatException('Invalid quantity');
    }
    final unit = switch (value['unit']) {
      'g' => BarcodeUnit.g,
      'ml' => BarcodeUnit.ml,
      _ => throw const FormatException('Invalid unit')
    };
    final result = BarcodeQuantity(
        amount: (value['amount'] as num).toDouble(), unit: unit);
    try {
      result.validate();
    } catch (_) {
      throw const FormatException('Invalid quantity');
    }
    return result;
  }
}

class BarcodeNutritionBasis {
  BarcodeNutritionBasis(
      {required this.quantity,
      required this.nutrients,
      this.sugarsG,
      required this.labelSource}) {
    quantity.validate();
    if (labelSource != 'manufacturer' && labelSource != 'packaging') {
      throw ArgumentError.value(labelSource, 'labelSource');
    }
    if (sugarsG != null &&
        (!sugarsG!.isFinite || sugarsG! < 0 || sugarsG! > 1000000)) {
      throw ArgumentError.value(sugarsG, 'sugarsG');
    }
  }
  final BarcodeQuantity quantity;
  final Tier1Nutrients nutrients;
  final double? sugarsG;
  final String labelSource;
  Map<String, dynamic> toJson() => {
        'quantity': quantity.toJson(),
        'nutrients': nutrients.toJson(),
        'sugarsG': sugarsG,
        'labelSource': labelSource
      };
  factory BarcodeNutritionBasis.fromJson(Object? value) {
    try {
      if (value is! Map ||
          value['nutrients'] is! Map ||
          (value['sugarsG'] != null && value['sugarsG'] is! num)) {
        throw const FormatException('Invalid basis');
      }
      return BarcodeNutritionBasis(
          quantity: BarcodeQuantity.fromJson(value['quantity']),
          nutrients: Tier1Nutrients.fromJson(
              Map<String, dynamic>.from(value['nutrients'] as Map)),
          sugarsG: (value['sugarsG'] as num?)?.toDouble(),
          labelSource: value['labelSource'] as String);
    } catch (_) {
      throw const FormatException('Invalid basis');
    }
  }
}

/// Where a label came from: Open Food Facts by barcode, or the owner's Swiss
/// Shopping catalogue by barcode or a shop's own article number.
const offSource = 'Open Food Facts';
const swissSource = 'Swiss Shopping';

/// An image address the app may load: https only.
String? imageAddress(Object? value) {
  if (value is! String) return null;
  final uri = Uri.tryParse(value.trim());
  return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
      ? uri.toString()
      : null;
}

class BarcodeProduct {
  BarcodeProduct(
      {required this.name,
      required this.code,
      required this.basis,
      this.source = offSource,
      this.shop,
      this.productQuantity,
      this.servingQuantity,
      this.imageUrl}) {
    if (name.trim().isEmpty || name.length > 160) {
      throw ArgumentError.value(name, 'name');
    }
    if (source == offSource) {
      Gtin.parse(code);
    } else if (source != swissSource ||
        !RegExp(r'^[0-9]{6,14}$').hasMatch(code)) {
      throw ArgumentError.value(code, 'code');
    }
    productQuantity?.validate();
    servingQuantity?.validate();
  }
  final String name;

  /// [name] without the barcode Open Food Facts names often carry
  /// ("Alnatura Reiswaffeln 4104420188174 Bio"), for the screen and the meal.
  String get displayName {
    final clean = name.replaceAll(RegExp(r'\s*\b\d{8,14}\b\s*'), ' ').trim();
    return clean.isEmpty ? name : clean;
  }

  /// The barcode, or for Swiss Shopping also a shop's article number.
  final String code;
  final BarcodeNutritionBasis basis;
  final String source;

  /// The shop whose label this is (Migros, Coop …), for Swiss Shopping.
  final String? shop;
  final BarcodeQuantity? productQuantity;
  final BarcodeQuantity? servingQuantity;

  /// The pack's picture (the shop's packshot, Open Food Facts' front photo).
  final String? imageUrl;
  Tier1Nutrients scale(BarcodeQuantity portion) {
    portion.validate();
    if (portion.unit != basis.quantity.unit) {
      throw ArgumentError('Portion unit does not match basis');
    }
    return basis.nutrients.scaled(portion.amount / basis.quantity.amount);
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': 1,
        'source': source,
        if (shop != null) 'shop': shop,
        'name': name,
        'barcode': code,
        'basis': basis.toJson(),
        'productQuantity': productQuantity?.toJson(),
        'servingQuantity': servingQuantity?.toJson(),
        if (imageUrl != null) 'imageUrl': imageUrl
      };
  factory BarcodeProduct.fromJson(Object? value) {
    try {
      if (value is! Map ||
          value['schemaVersion'] != 1 ||
          (value['source'] != offSource && value['source'] != swissSource) ||
          (value['shop'] != null && value['shop'] is! String) ||
          value['name'] is! String ||
          value['barcode'] is! String) {
        throw const FormatException('Invalid product');
      }
      return BarcodeProduct(
          name: value['name'] as String,
          code: value['barcode'] as String,
          source: value['source'] as String,
          shop: value['shop'] as String?,
          basis: BarcodeNutritionBasis.fromJson(value['basis']),
          productQuantity: value['productQuantity'] == null
              ? null
              : BarcodeQuantity.fromJson(value['productQuantity']),
          servingQuantity: value['servingQuantity'] == null
              ? null
              : BarcodeQuantity.fromJson(value['servingQuantity']),
          imageUrl: imageAddress(value['imageUrl']));
    } catch (_) {
      throw const FormatException('Invalid product');
    }
  }
}

enum OffLookupStatus { found, notFound, unavailable, malformed }

class OffLookupResult {
  const OffLookupResult(this.status, [this.product]);
  final OffLookupStatus status;
  final BarcodeProduct? product;
}

class OffResponse {
  const OffResponse(this.statusCode, this.body);
  final int statusCode;
  final List<int> body;
}

typedef OffTransport = Future<OffResponse> Function(Uri uri);

class OffLookup {
  OffLookup({OffTransport? transport}) : _transport = transport ?? _get;
  final OffTransport _transport;
  static const _fields =
      'code,product_name,product_quantity,product_quantity_unit,serving_quantity,serving_quantity_unit,nutrition,image_front_small_url';
  Future<OffLookupResult> lookup(Gtin gtin) async {
    final uri = Uri.https('world.openfoodfacts.org',
        '/api/v3.6/product/${gtin.digits}', {'fields': _fields});
    late final OffResponse response;
    try {
      response = await _transport(uri).timeout(const Duration(seconds: 8));
    } catch (_) {
      return const OffLookupResult(OffLookupStatus.unavailable);
    }
    if (response.statusCode == 404) {
      return const OffLookupResult(OffLookupStatus.notFound);
    }
    if (response.statusCode != 200) {
      return const OffLookupResult(OffLookupStatus.unavailable);
    }
    if (response.body.length > 1024 * 1024) {
      return const OffLookupResult(OffLookupStatus.malformed);
    }
    try {
      final body = jsonDecode(utf8.decode(response.body));
      if (body is! Map) throw const FormatException();
      if (body['status'] == 'failure' &&
          body['result'] is Map &&
          (body['result'] as Map)['id'] == 'product_not_found') {
        return const OffLookupResult(OffLookupStatus.notFound);
      }
      if ((body['status'] != 'success' &&
              body['status'] != 'success_with_warnings') ||
          body['result'] is! Map ||
          (body['result'] as Map)['id'] != 'product_found' ||
          body['product'] is! Map) {
        throw const FormatException();
      }
      final product = body['product'] as Map;
      if (product['code'] is! String ||
          Gtin.parse(product['code'] as String).canonical14 !=
              gtin.canonical14 ||
          product['product_name'] is! String ||
          product['nutrition'] is! Map) {
        throw const FormatException();
      }
      BarcodeUnit? unit(Object? value) => switch (value) {
            'g' => BarcodeUnit.g,
            'ml' => BarcodeUnit.ml,
            _ => null
          };
      BarcodeQuantity? quantity(Object? amount, Object? rawUnit) {
        final u = unit(rawUnit);
        if (amount is! num || u == null) return null;
        final q = BarcodeQuantity(amount: amount.toDouble(), unit: u);
        try {
          q.validate();
          return q;
        } catch (_) {
          return null;
        }
      }

      final productUnit = unit(product['product_quantity_unit']);
      final servingUnit = unit(product['serving_quantity_unit']);
      if (productUnit != null &&
          servingUnit != null &&
          productUnit != servingUnit) {
        throw const FormatException();
      }
      final preferredUnit = productUnit ?? servingUnit;
      final serving = quantity(
          product['serving_quantity'], product['serving_quantity_unit']);
      final nutrition = product['nutrition'] as Map;
      final sets = nutrition['input_sets'];
      if (sets is! List) throw const FormatException();
      final candidates = <BarcodeNutritionBasis>[];
      for (final raw in sets) {
        if (raw is! Map ||
            raw['preparation'] != 'as_sold' ||
            (raw['source'] != 'manufacturer' && raw['source'] != 'packaging') ||
            raw['nutrients'] is! Map) {
          continue;
        }
        final basisQuantity = quantity(raw['per_quantity'], raw['per_unit']);
        if (basisQuantity == null ||
            (preferredUnit != null && basisQuantity.unit != preferredUnit)) {
          continue;
        }
        final nutrients = raw['nutrients'] as Map;
        double? number(String key, Map<String, double> units) {
          final field = nutrients[key];
          if (field is! Map ||
              field['modifier'] != null ||
              field['value'] is! num ||
              field['unit'] is! String) {
            return null;
          }
          final factor = units[field['unit']];
          final value = (field['value'] as num).toDouble();
          if (factor == null ||
              !value.isFinite ||
              value < 0 ||
              value > 1000000) {
            return null;
          }
          return value * factor;
        }

        const mass = {'g': 1.0, 'mg': .001};
        final kcal = number('energy-kcal', const {'kcal': 1.0}) ??
            number('energy-kj', const {'kJ': 1 / 4.184}) ??
            number('energy', const {'kJ': 1 / 4.184, 'kcal': 1.0});
        if (kcal == null) continue;
        try {
          candidates.add(BarcodeNutritionBasis(
              quantity: basisQuantity,
              labelSource: raw['source'] as String,
              nutrients: Tier1Nutrients(
                  kcal: kcal,
                  proteinG: number('proteins', mass),
                  carbsG: number('carbohydrates', mass),
                  fatG: number('fat', mass)),
              sugarsG: number('sugars', mass)));
        } catch (_) {
          continue;
        }
      }
      if (candidates.isEmpty) throw const FormatException();
      if (preferredUnit == null &&
          candidates
              .any((c) => c.quantity.unit != candidates.first.quantity.unit)) {
        throw const FormatException();
      }
      candidates.sort((a, b) {
        final source = (a.labelSource == 'manufacturer' ? 0 : 1)
            .compareTo(b.labelSource == 'manufacturer' ? 0 : 1);
        if (source != 0) return source;
        return (a.quantity.amount == 100 ? 0 : 1)
            .compareTo(b.quantity.amount == 100 ? 0 : 1);
      });
      final basis = candidates.first;
      // No top-level serving: the manufacturer's own per-serving label set
      // names one, in the basis's unit.
      var labelServing = serving;
      if (labelServing == null) {
        for (final raw in sets) {
          if (raw is! Map ||
              raw['source'] != 'manufacturer' ||
              raw['preparation'] != 'as_sold' ||
              raw['per'] != 'serving') {
            continue;
          }
          final q = quantity(raw['per_quantity'], raw['per_unit']);
          if (q == null || q.unit != basis.quantity.unit) continue;
          // Two label servings that disagree say nothing: no serving.
          if (labelServing != null && labelServing.amount != q.amount) {
            labelServing = null;
            break;
          }
          labelServing = q;
        }
      }
      return OffLookupResult(
          OffLookupStatus.found,
          BarcodeProduct(
              name: () {
                // A label's long name is cut, not a reason to refuse it.
                final n = (product['product_name'] as String).trim();
                return n.length > 160 ? n.substring(0, 160).trimRight() : n;
              }(),
              code: gtin.digits,
              basis: basis,
              productQuantity: quantity(product['product_quantity'],
                  product['product_quantity_unit']),
              servingQuantity: labelServing,
              imageUrl: imageAddress(product['image_front_small_url'])));
    } catch (_) {
      return const OffLookupResult(OffLookupStatus.malformed);
    }
  }

  static Future<OffResponse> _get(Uri uri) async {
    final client = HttpClient();
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        request.headers.set(HttpHeaders.userAgentHeader,
            'Ravlo/1.0 (Android; https://github.com/ia23a-lachnita/calorix)');
        final response = await request.close();
        final bytes = BytesBuilder(copy: false);
        var length = 0;
        await for (final chunk in response) {
          length += chunk.length;
          if (length > 1024 * 1024) {
            throw const FormatException('Response too large');
          }
          bytes.add(chunk);
        }
        return OffResponse(response.statusCode, bytes.takeBytes());
      })()
          .timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
  }
}
