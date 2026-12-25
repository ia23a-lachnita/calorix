import 'dart:convert';
import 'food_photos.dart';
import 'manual_nutrient_catalog_data.dart';

// Explicit local selections only; automatic inference keeps its original catalog.
const manualFoodCatalogVersion = 'usda-sr-2018-tier1-20261108-v2';
const manualFoodCatalogSha256 =
    'bad3d924253513d093728351436cdcc6e099caba25eead2cae24778ea35ff178';

class ManualFoodRecord {
  const ManualFoodRecord(
      {required this.id,
      required this.description,
      required this.preparation,
      required this.per100,
      required this.sourceUrl,
      required this.sourceArchiveSha256,
      required this.sourceRowSha256});
  final String id,
      description,
      preparation,
      sourceUrl,
      sourceArchiveSha256,
      sourceRowSha256;
  final Map<String, double> per100;
}

final List<ManualFoodRecord> _records = _load();
List<ManualFoodRecord> _load() {
  final value = jsonDecode(manualFoodCatalogRawJson) as Map;
  if (value['version'] != manualFoodCatalogVersion ||
      manualFoodCatalogDataSha256 != manualFoodCatalogSha256) {
    throw const FormatException('Manual nutrient catalog version mismatch');
  }
  return List.unmodifiable((value['records'] as List).map((raw) =>
      ManualFoodRecord(
          id: raw['id'] as String,
          description: raw['description'] as String,
          preparation: raw['preparation'] as String,
          per100: Map.unmodifiable((raw['per100'] as Map)
              .map((k, v) => MapEntry(k as String, (v as num).toDouble()))),
          sourceUrl: raw['sourceUrl'] as String,
          sourceArchiveSha256: raw['sourceArchiveSha256'] as String,
          sourceRowSha256: raw['sourceRowSha256'] as String)));
}

final Map<String, ManualFoodRecord> _byId =
    Map.unmodifiable({for (final record in _records) record.id: record});
List<ManualFoodRecord> get manualFoods => _records;
ManualFoodRecord? manualFood(String id) => _byId[id];
String _normalize(String value) {
  var result = value.toLowerCase();
  const groups = {
    'a': 'àáâãäå',
    'c': 'ç',
    'e': 'èéêë',
    'i': 'ìíîï',
    'n': 'ñ',
    'o': 'òóôõö',
    'u': 'ùúûü',
    'y': 'ýÿ'
  };
  for (final entry in groups.entries) {
    for (final rune in entry.value.runes) {
      result = result.replaceAll(String.fromCharCode(rune), entry.key);
    }
  }
  return result.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
}

FoodPhoto? foodPhotoFor(ManualFoodRecord record) => foodPhotos[record.id];

String foodShortName(ManualFoodRecord record) =>
    foodPhotoFor(record)?.name ?? record.description;

/// A built-in food chosen in Add food, as kept in a manual meal's metadata.
class ManualFoodServing {
  const ManualFoodServing({required this.record, required this.grams});
  final ManualFoodRecord record;
  final double grams;
}

const manualFoodMetadataKey = 'manualFood';

Map<String, dynamic> manualFoodMetadata(ManualFoodRecord record, double grams) =>
    {
      'id': record.id,
      'grams': grams,
      'catalog': manualFoodCatalogVersion,
    };

/// The catalog food behind a saved manual meal. Missing or malformed metadata
/// is ignored, so older meals and damaged entries still open.
ManualFoodServing? manualFoodServing(Map<String, dynamic> metadata) {
  final value = metadata[manualFoodMetadataKey];
  if (value is! Map) return null;
  final id = value['id'];
  final grams = value['grams'];
  if (id is! String) return null;
  final record = manualFood(id);
  if (record == null) return null;
  if (grams is! num || !grams.isFinite || grams <= 0 || grams > 5000) {
    return null;
  }
  return ManualFoodServing(record: record, grams: grams.toDouble());
}

List<ManualFoodRecord> searchManualFoods(String query) {
  final normalizedQuery = _normalize(query);
  if (normalizedQuery.isEmpty) return List.unmodifiable(_records);
  final tokens = normalizedQuery.split(' ');
  final starts = <ManualFoodRecord>[];
  final contains = <ManualFoodRecord>[];
  final rest = <ManualFoodRecord>[];
  for (final record in _records) {
    final shortName = _normalize(foodShortName(record));
    final usdaText = _normalize('${record.description} ${record.preparation}');
    final matches = tokens.every(
      (token) => shortName.contains(token) || usdaText.contains(token),
    );
    if (!matches) continue;
    if (shortName.startsWith(normalizedQuery)) {
      starts.add(record);
    } else if (tokens.every(shortName.contains)) {
      contains.add(record);
    } else {
      rest.add(record);
    }
  }
  return List.unmodifiable([...starts, ...contains, ...rest]);
}
