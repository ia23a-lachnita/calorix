import 'dart:convert';

import 'package:flutter/services.dart';

import 'food_photos.dart';
import 'local_meal.dart';
import 'manual_nutrient_catalog.dart';
import 'swiss_food_photos.dart';

const swissFoodCatalogAsset = 'assets/catalog/swiss_foods_v7_1.json';
const swissFoodCatalogVersion = 'swiss-fcdb-7.1-v1';
const swissFoodCatalogName = 'Swiss Food Composition Database';
const swissFoodCatalogSourceVersion = '7.1';
const swissFoodCatalogUrl = 'https://naehrwertdaten.ch';
const swissFoodCredits =
    'Food values: Swiss Food Composition Database 7.1, Federal Food Safety and Veterinary Office (naehrwertdaten.ch).';

/// Picker groups, in the order they appear for an empty search.
const addFoodGroupOrder = <String>[
  'Bread with toppings',
  'Bread',
  'Sandwiches and take-away',
  'Dishes',
  'Basics',
  'Breakfast and dairy',
  'Toppings',
  'Fruit',
  'Sweets and snacks',
  'Drinks',
];

/// One household amount, such as "1 slice" of 45 g.
class FoodPortion {
  const FoodPortion(this.label, this.grams);
  final String label;
  final double grams;

  factory FoodPortion.fromJson(Object? value) {
    if (value is! List || value.length != 2) {
      throw const FormatException('Invalid portion');
    }
    final label = value[0], grams = value[1];
    if (label is! String ||
        label.trim().isEmpty ||
        grams is! num ||
        !grams.isFinite ||
        grams <= 0) {
      throw const FormatException('Invalid portion');
    }
    return FoodPortion(label.trim(), grams.toDouble());
  }
}

class SwissFoodRecord {
  const SwissFoodRecord({
    required this.id,
    required this.en,
    required this.de,
    required this.synonyms,
    required this.category,
    required this.kcal,
    required this.proteinG,
    required this.carbsG,
    required this.fatG,
  });

  final String id, en, de, category;
  final List<String> synonyms;
  final double kcal;
  final double? proteinG, carbsG, fatG;
}

class SwissPortionRow {
  const SwissPortionRow({
    required this.id,
    required this.en,
    required this.de,
    required this.portions,
    required this.first,
    required this.role,
    required this.hides,
    required this.group,
  });

  final String id, en, de, role, group;
  final List<FoodPortion> portions;
  final int first;
  final List<String> hides;
}

/// A common food put together from single foods, such as bread with butter and
/// jam. The first part is the bread.
class SwissFoodMix {
  const SwissFoodMix({
    required this.id,
    required this.en,
    required this.de,
    required this.label,
    required this.parts,
    required this.hides,
    required this.group,
  });

  final String id, en, de, label, group;
  final List<(String, double)> parts;
  final List<String> hides;
}

class SwissFoodCatalog {
  const SwissFoodCatalog({
    required this.version,
    required this.sourceName,
    required this.sourceVersion,
    required this.sourceUrl,
    required this.sha256En,
    required this.sha256De,
    required this.records,
    required this.portionRows,
    required this.mixes,
    required this.recordsById,
  });

  final String version;
  final String sourceName, sourceVersion, sourceUrl;
  final String sha256En, sha256De;
  final List<SwissFoodRecord> records;
  final List<SwissPortionRow> portionRows;
  final List<SwissFoodMix> mixes;
  final Map<String, SwissFoodRecord> recordsById;

  SwissFoodRecord? record(String id) => recordsById[id];
}

/// The one picker type for Add food. Built from a [ManualFoodRecord] or a Swiss
/// Food Composition Database record.
class AddFood {
  const AddFood({
    required this.id,
    required this.name,
    this.germanName = '',
    required this.description,
    required this.per100,
    this.portions = const [],
    this.firstPortion,
    this.isBread = false,
    this.isTopping = false,
    this.photo,
    this.group = 'Basics',
    this.isSwiss = false,
    this.inPortionTable = false,
    this.synonyms = const [],
    this.mix = const [],
  });

  final String id;
  final String name;

  /// German names, the usual one first, then others that only help searching.
  final String germanName;

  /// The German name to show, or empty when it adds nothing.
  String get shownGermanName {
    final first = germanName.split(', ').first;
    return first == name ? '' : first;
  }

  final String description;

  /// kcal, proteinG, carbsG and fatG per 100 g. Unknown values are null.
  final Map<String, double?> per100;
  final List<FoodPortion> portions;
  final int? firstPortion;
  final bool isBread, isTopping;
  final FoodPhoto? photo;
  final String group;
  final bool isSwiss;
  final bool inPortionTable;
  final List<String> synonyms;

  /// The parts of a food put together from single foods, the bread first.
  final List<AddFoodPart> mix;

  double? get kcalPer100 => per100['kcal'];
  double? get proteinPer100 => per100['proteinG'];
  double? get carbsPer100 => per100['carbsG'];
  double? get fatPer100 => per100['fatG'];

  FoodPortion? get defaultPortion {
    final index = firstPortion;
    if (index == null || index < 0 || index >= portions.length) return null;
    return portions[index];
  }

  static Map<String, double?> _per100(Map<String, double> values) => {
        'kcal': values['kcal'],
        'proteinG': values['proteinG'],
        'carbsG': values['carbsG'],
        'fatG': values['fatG'],
      };

  /// Converts a built-in USDA record without consulting the Swiss asset.
  factory AddFood.fromManualRecord(ManualFoodRecord record) => AddFood(
        id: record.id,
        name: foodShortName(record),
        description: record.description,
        per100: _per100(record.per100),
        photo: foodPhotoFor(record),
        synonyms: [record.description, record.preparation],
      );

  Tier1Nutrients nutrientsForGrams(double grams) {
    final factor = grams / 100;
    final kcal = per100['kcal'];
    if (kcal == null) {
      throw StateError('Food has no calorie value');
    }
    return Tier1Nutrients(
      kcal: kcal * factor,
      proteinG:
          per100['proteinG'] == null ? null : per100['proteinG']! * factor,
      carbsG: per100['carbsG'] == null ? null : per100['carbsG']! * factor,
      fatG: per100['fatG'] == null ? null : per100['fatG']! * factor,
    );
  }
}

class AddFoodGroup {
  const AddFoodGroup(this.title, this.foods);
  final String title;
  final List<AddFood> foods;
}

class AddFoodCatalog {
  const AddFoodCatalog({
    required this.all,
    required this.portionFoods,
    required this.emptySearchGroups,
    required this.toppings,
    required this.byId,
  });

  final List<AddFood> all;
  final List<AddFood> portionFoods;
  final List<AddFoodGroup> emptySearchGroups;
  final List<AddFood> toppings;
  final Map<String, AddFood> byId;
}

class _IndexedFood {
  _IndexedFood(this.food, this.order) {
    nameBase = _normalizeFoodText(food.name, expandUmlauts: false);
    nameExpanded = _normalizeFoodText(food.name, expandUmlauts: true);
    germanBase = _normalizeFoodText(food.germanName, expandUmlauts: false);
    germanExpanded = _normalizeFoodText(food.germanName, expandUmlauts: true);
    final synonyms = food.synonyms.where((word) => word.trim().isNotEmpty);
    final text = [food.name, food.germanName, ...synonyms].join(' ');
    baseText = _normalizeFoodText(text, expandUmlauts: false);
    expandedText = _normalizeFoodText(text, expandUmlauts: true);
    baseWords = baseText.isEmpty ? const <String>[] : baseText.split(' ');
    expandedWords =
        expandedText.isEmpty ? const <String>[] : expandedText.split(' ');
  }

  final AddFood food;
  final int order;
  late final String nameBase, nameExpanded, germanBase, germanExpanded;
  late final String baseText, expandedText;
  late final List<String> baseWords, expandedWords;
}

/// Normalises case, accents, umlauts and punctuation for food search.
///
/// With [expandUmlauts] false "ä" becomes "a", "ö" "o" and "ü" "u"; with true
/// they become "ae", "oe" and "ue". "ß" is always "ss".
String _normalizeFoodText(String value, {required bool expandUmlauts}) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final character = String.fromCharCode(rune);
    if (character == 'ß') {
      buffer.write('ss');
      continue;
    }
    switch (character) {
      case 'ä':
        buffer.write(expandUmlauts ? 'ae' : 'a');
      case 'ö':
        buffer.write(expandUmlauts ? 'oe' : 'o');
      case 'ü':
        buffer.write(expandUmlauts ? 'ue' : 'u');
      case 'æ':
        buffer.write('ae');
      case 'œ':
        buffer.write('oe');
      case 'ø':
        buffer.write('o');
      case 'ł':
        buffer.write('l');
      case 'à' || 'á' || 'â' || 'ã' || 'å' || 'ā' || 'ă' || 'ą':
        buffer.write('a');
      case 'ç' || 'ć' || 'č':
        buffer.write('c');
      case 'è' || 'é' || 'ê' || 'ë' || 'ē' || 'ĕ' || 'ė' || 'ę' || 'ě':
        buffer.write('e');
      case 'ì' || 'í' || 'î' || 'ï' || 'ī' || 'ĭ' || 'į' || 'ı':
        buffer.write('i');
      case 'ñ' || 'ń' || 'ň':
        buffer.write('n');
      case 'ò' || 'ó' || 'ô' || 'õ' || 'ō' || 'ŏ' || 'ő':
        buffer.write('o');
      case 'ù' || 'ú' || 'û' || 'ū' || 'ŭ' || 'ů' || 'ű' || 'ų':
        buffer.write('u');
      case 'ý' || 'ÿ':
        buffer.write('y');
      case 'ż' || 'ź' || 'ž':
        buffer.write('z');
      default:
        buffer.write(character);
    }
  }
  return buffer
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

String normalizeFoodSearch(String value) =>
    _normalizeFoodText(value, expandUmlauts: false);

class AddFoodSearchIndex {
  AddFoodSearchIndex(List<AddFood> foods)
      : _foods = [
          for (var index = 0; index < foods.length; index++)
            _IndexedFood(foods[index], index)
        ];

  final List<_IndexedFood> _foods;

  static const resultLimit = 200;

  static bool _tokensMatch(
      _IndexedFood item, List<String> baseTokens, List<String> expandedTokens) {
    for (var i = 0; i < baseTokens.length; i++) {
      final baseToken = baseTokens[i];
      final expandedToken = expandedTokens[i];
      if (baseToken.isEmpty) continue;
      if (!item.baseText.contains(baseToken) &&
          !item.expandedText.contains(expandedToken)) {
        return false;
      }
    }
    return true;
  }

  static int _rank(_IndexedFood item, String qBase, String qExpanded,
      List<String> baseTokens, List<String> expandedTokens) {
    if (item.nameBase == qBase ||
        item.germanBase == qBase ||
        item.nameExpanded == qExpanded ||
        item.germanExpanded == qExpanded) {
      return 0;
    }
    if (item.nameBase.startsWith(qBase) ||
        item.germanBase.startsWith(qBase) ||
        item.nameExpanded.startsWith(qExpanded) ||
        item.germanExpanded.startsWith(qExpanded)) {
      return 1;
    }
    var wordPrefix = true;
    for (var i = 0; i < baseTokens.length; i++) {
      final baseToken = baseTokens[i];
      final expandedToken = expandedTokens[i];
      if (baseToken.isEmpty) continue;
      if (!item.baseWords.any((word) => word.startsWith(baseToken)) &&
          !item.expandedWords.any((word) => word.startsWith(expandedToken))) {
        wordPrefix = false;
        break;
      }
    }
    if (wordPrefix) return 2;
    return 3;
  }

  List<AddFood> search(String query) {
    final qBase = _normalizeFoodText(query, expandUmlauts: false);
    final qExpanded = _normalizeFoodText(query, expandUmlauts: true);
    if (qBase.isEmpty) return const <AddFood>[];
    final baseTokens = qBase.split(' ');
    final expandedTokens = qExpanded.split(' ');
    final matches = <(int, int, int, AddFood)>[];
    for (final item in _foods) {
      if (!_tokensMatch(item, baseTokens, expandedTokens)) continue;
      final rank = _rank(item, qBase, qExpanded, baseTokens, expandedTokens);
      matches.add((
        item.food.inPortionTable ? 0 : 1,
        rank,
        item.order,
        item.food,
      ));
    }
    matches.sort((a, b) {
      final byTable = a.$1.compareTo(b.$1);
      if (byTable != 0) return byTable;
      final byRank = a.$2.compareTo(b.$2);
      if (byRank != 0) return byRank;
      return a.$3.compareTo(b.$3);
    });
    return List.unmodifiable(
        matches.take(resultLimit).map((entry) => entry.$4));
  }
}

String addFoodSubtitle(AddFood food) {
  final kcal = food.kcalPer100;
  final kcalText = kcal == null ? '—' : '${kcal.round()} kcal';
  final portion = food.defaultPortion;
  if (portion != null && kcal != null) {
    final total = kcal * portion.grams / 100;
    return '${portion.label} · ${total.round()} kcal';
  }
  return '$kcalText / 100 g';
}

FoodPhoto? foodPhotoForId(String id) => foodPhotos[id] ?? swissFoodPhotos[id];

FoodPhoto? savedFoodPhoto(Map<String, dynamic> metadata) {
  final value = metadata[manualFoodMetadataKey];
  final id = value is Map ? value['id'] : null;
  return id is String ? foodPhotoForId(id) : null;
}

double? savedManualFoodGrams(Map<String, dynamic> metadata) {
  final value = metadata[manualFoodMetadataKey];
  if (value is! Map) return null;
  final grams = value['grams'];
  return grams is num && grams.isFinite && grams > 0 ? grams.toDouble() : null;
}

/// The manualFood metadata for a picked food: today's USDA shape for built-in
/// foods and the Swiss catalog shape for Swiss foods.
Map<String, dynamic> addFoodMetadata(AddFood food, double grams) {
  if (food.isSwiss || food.mix.isNotEmpty) {
    return {
      'id': food.id,
      'grams': grams,
      'catalog': swissFoodCatalogVersion,
    };
  }
  final record = manualFood(food.id);
  if (record != null) return manualFoodMetadata(record, grams);
  return {
    'id': food.id,
    'grams': grams,
    'catalog': manualFoodCatalogVersion,
  };
}

// ---------------------------------------------------------------------------
// Loading and validation

SwissFoodCatalog? _swissCatalog;
Future<SwissFoodCatalog?>? _swissLoad;
bool _swissAttempted = false;

SwissFoodCatalog? get swissFoodCatalog => _swissCatalog;

void resetSwissFoodCatalogForTests() {
  _swissCatalog = null;
  _swissLoad = null;
  _swissAttempted = false;
  _cachedAddFoodCatalog = null;
  _cachedAddFoodCatalogSource = null;
  _cachedAddFoodIndex = null;
  _cachedAddFoodIndexCatalog = null;
}

/// Loads the bundled Swiss catalog once. A broken or missing asset returns
/// null and leaves the built-in USDA foods working.
Future<SwissFoodCatalog?> loadSwissFoodCatalog(
    {AssetBundle? bundle, bool force = false}) {
  if (force) resetSwissFoodCatalogForTests();
  // A second caller waits for the first one's result.
  if (_swissLoad != null) return _swissLoad!;
  if (_swissAttempted) return Future.value(_swissCatalog);
  _swissAttempted = true;
  final future = () async {
    try {
      final text =
          await (bundle ?? rootBundle).loadString(swissFoodCatalogAsset);
      final parsed = parseSwissFoodCatalog(text);
      _swissCatalog = parsed;
      return parsed;
    } catch (_) {
      _swissCatalog = null;
      return null;
    }
  }();
  _swissLoad = future;
  return future;
}

Map<String, dynamic> _map(Object? value, String label) {
  if (value is! Map) throw FormatException('Invalid $label');
  return value.map((key, item) => MapEntry(key.toString(), item));
}

String _text(Object? value, String label) {
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('Invalid $label');
  }
  return value;
}

double _nonNegative(Object? value, String label) {
  if (value is! num || !value.isFinite || value < 0) {
    throw FormatException('Invalid $label');
  }
  return value.toDouble();
}

double? _optionalNonNegative(Object? value, String label) =>
    value == null ? null : _nonNegative(value, label);

/// Parses and validates the generated Swiss catalog asset.
SwissFoodCatalog parseSwissFoodCatalog(String jsonText) {
  final root = _map(jsonDecode(jsonText), 'catalog');
  if (root['version'] != swissFoodCatalogVersion) {
    throw const FormatException('Swiss food catalog version mismatch');
  }
  final source = _map(root['source'], 'source');
  if (source['name'] != swissFoodCatalogName ||
      source['version'] != swissFoodCatalogSourceVersion ||
      source['url'] != swissFoodCatalogUrl) {
    throw const FormatException('Invalid Swiss food catalog source');
  }
  final hashes = _map(source['sha256'], 'source hashes');
  String hash(Object? value, String label) {
    if (value is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
      throw FormatException('Invalid $label');
    }
    return value;
  }

  final shaEn = hash(hashes['en'], 'English source hash');
  final shaDe = hash(hashes['de'], 'German source hash');

  final rawRecords = root['records'];
  if (rawRecords is! List || rawRecords.isEmpty) {
    throw const FormatException('Invalid Swiss food records');
  }
  final records = <SwissFoodRecord>[];
  final recordsById = <String, SwissFoodRecord>{};
  var previousId = -1;
  for (final raw in rawRecords) {
    final map = _map(raw, 'record');
    final id = _text(map['id'], 'record id');
    final match = RegExp(r'^ch:(\d+)$').firstMatch(id);
    if (match == null) throw const FormatException('Invalid Swiss food id');
    final number = int.parse(match.group(1)!);
    if (number <= previousId) {
      throw const FormatException('Swiss food records are not in id order');
    }
    previousId = number;
    final rawSynonyms = map['syn'];
    if (rawSynonyms is! List || rawSynonyms.any((word) => word is! String)) {
      throw const FormatException('Invalid Swiss food synonyms');
    }
    final record = SwissFoodRecord(
      id: id,
      en: _text(map['en'], 'English name'),
      de: _text(map['de'], 'German name'),
      synonyms: List.unmodifiable(rawSynonyms.cast<String>()),
      category: map['cat'] is String ? map['cat'] as String : '',
      kcal: _nonNegative(map['kcal'], 'kcal'),
      proteinG: _optionalNonNegative(map['p'], 'protein'),
      carbsG: _optionalNonNegative(map['c'], 'carbs'),
      fatG: _optionalNonNegative(map['f'], 'fat'),
    );
    if (recordsById.containsKey(id)) {
      throw const FormatException('Duplicate Swiss food id');
    }
    records.add(record);
    recordsById[id] = record;
  }

  final rawPortions = root['portions'];
  if (rawPortions is! List) {
    throw const FormatException('Invalid Swiss portion rows');
  }
  final portionRows = <SwissPortionRow>[];
  final seenPortionIds = <String>{};
  for (final raw in rawPortions) {
    final map = _map(raw, 'portion row');
    final id = _text(map['id'], 'portion id');
    if (!seenPortionIds.add(id)) {
      throw const FormatException('Duplicate portion row id');
    }
    if (id.startsWith('ch:')) {
      if (!recordsById.containsKey(id)) {
        throw const FormatException('Unknown Swiss portion id');
      }
    } else if (id.startsWith('usda:')) {
      if (manualFood(id) == null) {
        throw const FormatException('Unknown built-in portion id');
      }
    } else {
      throw const FormatException('Invalid portion row id');
    }
    final rawPortionList = map['portions'];
    if (rawPortionList is! List || rawPortionList.isEmpty) {
      throw const FormatException('Invalid portions');
    }
    final portions = List<FoodPortion>.unmodifiable(
        rawPortionList.map(FoodPortion.fromJson));
    final first = map['first'];
    if (first is! int || first < 0 || first >= portions.length) {
      throw const FormatException('Invalid default portion');
    }
    final role = map['role'];
    if (role is! String || !{'', 'bread', 'topping'}.contains(role)) {
      throw const FormatException('Invalid portion role');
    }
    final group = map['group'];
    if (group is! String || !addFoodGroupOrder.contains(group)) {
      throw const FormatException('Invalid portion group');
    }
    final rawHides = map['hides'];
    if (rawHides is! List || rawHides.any((id) => id is! String)) {
      throw const FormatException('Invalid hidden ids');
    }
    final hides = rawHides.cast<String>();
    for (final hidden in hides) {
      if (!recordsById.containsKey(hidden)) {
        throw const FormatException('Unknown hidden id');
      }
    }
    portionRows.add(SwissPortionRow(
      id: id,
      en: _text(map['en'], 'English name'),
      de: _text(map['de'], 'German name'),
      portions: portions,
      first: first,
      role: role,
      hides: List.unmodifiable(hides),
      group: group,
    ));
  }

  final rawMixes = root['mixes'];
  if (rawMixes is! List) {
    throw const FormatException('Invalid food combinations');
  }
  final mixes = <SwissFoodMix>[];
  final seenMixIds = <String>{};
  for (final raw in rawMixes) {
    final map = _map(raw, 'food combination');
    final id = _text(map['id'], 'combination id');
    final rawParts = map['parts'], rawHides = map['hides'];
    final group = map['group'];
    if (!id.startsWith('mix:') ||
        !seenMixIds.add(id) ||
        rawParts is! List ||
        rawParts.length < 2 ||
        rawHides is! List ||
        group is! String ||
        !addFoodGroupOrder.contains(group)) {
      throw const FormatException('Invalid food combination');
    }
    final parts = <(String, double)>[];
    for (final part in rawParts) {
      if (part is! List || part.length != 2) {
        throw const FormatException('Invalid combination part');
      }
      final partId = part[0], grams = _nonNegative(part[1], 'part grams');
      if (partId is! String ||
          grams <= 0 ||
          !recordsById.containsKey(partId) && manualFood(partId) == null) {
        throw const FormatException('Invalid combination part');
      }
      parts.add((partId, grams));
    }
    if (rawHides.any((hidden) => !recordsById.containsKey(hidden))) {
      throw const FormatException('Unknown hidden id');
    }
    mixes.add(SwissFoodMix(
      id: id,
      en: _text(map['en'], 'English name'),
      de: _text(map['de'], 'German name'),
      label: _text(map['label'], 'portion label'),
      parts: List.unmodifiable(parts),
      hides: List.unmodifiable(rawHides.cast<String>()),
      group: group,
    ));
  }

  return SwissFoodCatalog(
    version: swissFoodCatalogVersion,
    sourceName: swissFoodCatalogName,
    sourceVersion: swissFoodCatalogSourceVersion,
    sourceUrl: swissFoodCatalogUrl,
    sha256En: shaEn,
    sha256De: shaDe,
    records: List.unmodifiable(records),
    portionRows: List.unmodifiable(portionRows),
    mixes: List.unmodifiable(mixes),
    recordsById: Map.unmodifiable(recordsById),
  );
}

// ---------------------------------------------------------------------------
// Picker catalog

AddFoodCatalog? _cachedAddFoodCatalog;
SwissFoodCatalog? _cachedAddFoodCatalogSource;
AddFoodSearchIndex? _cachedAddFoodIndex;
AddFoodCatalog? _cachedAddFoodIndexCatalog;

String groupForCategory(String category) {
  final lower = category.toLowerCase();
  if (lower.contains('bread') || lower.contains('cereal')) return 'Bread';
  if (lower.contains('sweet') || lower.contains('sugar')) {
    return 'Sweets and snacks';
  }
  if (lower.contains('beverage') || lower.contains('drink')) {
    return 'Drinks';
  }
  if (lower.contains('milk') ||
      lower.contains('dairy') ||
      lower.contains('egg')) {
    return 'Breakfast and dairy';
  }
  if (lower.contains('fruit')) return 'Fruit';
  if (lower.contains('snack')) return 'Sweets and snacks';
  return 'Basics';
}

AddFood _swissAddFood(SwissFoodRecord record,
    {SwissPortionRow? row, required bool inPortionTable}) {
  return AddFood(
    id: record.id,
    name: row?.en ?? record.en,
    germanName: row?.de ?? record.de,
    description: record.en,
    per100: {
      'kcal': record.kcal,
      'proteinG': record.proteinG,
      'carbsG': record.carbsG,
      'fatG': record.fatG,
    },
    portions: row == null ? const [] : List.unmodifiable(row.portions),
    firstPortion: row?.first,
    isBread: row?.role == 'bread',
    isTopping: row?.role == 'topping',
    photo: swissFoodPhotos[record.id],
    group: row?.group ?? groupForCategory(record.category),
    isSwiss: true,
    inPortionTable: inPortionTable,
    synonyms: [
      record.en,
      record.de,
      ...record.synonyms,
    ],
  );
}

AddFood _builtInAddFood(ManualFoodRecord record, SwissPortionRow? row) {
  return AddFood(
    id: record.id,
    name: row?.en ?? foodShortName(record),
    germanName: row?.de ?? '',
    description: record.description,
    per100: {
      'kcal': record.per100['kcal'],
      'proteinG': record.per100['proteinG'],
      'carbsG': record.per100['carbsG'],
      'fatG': record.per100['fatG'],
    },
    portions: row == null ? const [] : List.unmodifiable(row.portions),
    firstPortion: row?.first,
    isBread: row?.role == 'bread',
    isTopping: row?.role == 'topping',
    photo: foodPhotoFor(record),
    group: row?.group ?? 'Basics',
    isSwiss: false,
    inPortionTable: row != null,
    synonyms: [
      record.description,
      record.preparation,
      if (row != null) row.de,
    ],
  );
}

AddFood _mixAddFood(SwissFoodMix mix, Map<String, AddFood> byId) {
  final parts = [
    for (final (id, grams) in mix.parts)
      AddFoodPart(food: byId[id]!, grams: grams),
  ];
  final total = parts.fold<double>(0, (sum, part) => sum + part.grams);
  final per100 = sumAddFoodParts(parts).scaled(100 / total);
  return AddFood(
    id: mix.id,
    name: mix.en,
    germanName: mix.de,
    description: mix.en,
    per100: {
      'kcal': per100.kcal,
      'proteinG': per100.proteinG,
      'carbsG': per100.carbsG,
      'fatG': per100.fatG,
    },
    portions: [FoodPortion(mix.label, total)],
    firstPortion: 0,
    photo: swissFoodPhotos[mix.id],
    group: mix.group,
    inPortionTable: true,
    mix: List.unmodifiable(parts),
  );
}

AddFoodCatalog buildAddFoodCatalog({SwissFoodCatalog? catalog}) {
  final source = catalog ?? swissFoodCatalog;
  final hidden = <String>{};
  final usdaRows = <String, SwissPortionRow>{};
  final swissRows = <String, SwissPortionRow>{};
  if (source != null) {
    for (final row in source.portionRows) {
      hidden.addAll(row.hides);
      if (row.id.startsWith('usda:')) {
        usdaRows[row.id] = row;
      } else {
        swissRows[row.id] = row;
      }
    }
  }

  for (final mix in source?.mixes ?? const <SwissFoodMix>[]) {
    hidden.addAll(mix.hides);
  }

  final builtIns = <AddFood>[
    for (final record in manualFoods)
      _builtInAddFood(record, usdaRows[record.id]),
  ];
  final builtInsById = {for (final food in builtIns) food.id: food};

  final swissByRow = <String, AddFood>{};
  final swissRest = <AddFood>[];
  if (source != null) {
    for (final row in source.portionRows) {
      if (row.id.startsWith('usda:') || hidden.contains(row.id)) continue;
      final record = source.record(row.id);
      if (record == null) continue;
      swissByRow[row.id] =
          _swissAddFood(record, row: row, inPortionTable: true);
    }
    for (final record in source.records) {
      if (hidden.contains(record.id) || swissRows.containsKey(record.id)) {
        continue;
      }
      swissRest.add(_swissAddFood(record, row: null, inPortionTable: false));
    }
  }

  final portionFoods = <AddFood>[];
  if (source != null) {
    for (final row in source.portionRows) {
      if (row.id.startsWith('usda:')) {
        final food = builtInsById[row.id];
        if (food != null) portionFoods.add(food);
      } else if (!hidden.contains(row.id)) {
        final food = swissByRow[row.id];
        if (food != null) portionFoods.add(food);
      }
    }
  }

  final single = {
    for (final food in [...builtIns, ...portionFoods, ...swissRest])
      food.id: food
  };
  final mixes = <AddFood>[
    for (final mix in source?.mixes ?? const <SwissFoodMix>[])
      if (mix.parts.every((part) => single.containsKey(part.$1)))
        _mixAddFood(mix, single),
  ];

  final all = <AddFood>[
    ...builtIns,
    ...portionFoods.where((food) => food.isSwiss),
    ...mixes,
    ...swissRest,
  ];
  final byId = <String, AddFood>{};
  for (final food in all) {
    byId[food.id] = food;
  }

  final groups = <AddFoodGroup>[];
  if (source == null) {
    groups.add(AddFoodGroup('', List.unmodifiable(builtIns)));
  } else {
    for (final group in addFoodGroupOrder) {
      final foods = <AddFood>[
        ...mixes.where((food) => food.group == group),
        ...portionFoods.where((food) => food.group == group),
        if (group == 'Basics')
          ...builtIns.where((food) => !food.inPortionTable),
      ];
      if (foods.isNotEmpty) {
        groups.add(AddFoodGroup(group, List.unmodifiable(foods)));
      }
    }
  }

  return AddFoodCatalog(
    all: List.unmodifiable(all),
    portionFoods: List.unmodifiable(portionFoods),
    emptySearchGroups: List.unmodifiable(groups),
    toppings: List.unmodifiable(portionFoods.where((food) => food.isTopping)),
    byId: Map.unmodifiable(byId),
  );
}

/// The catalog for the currently loaded Swiss asset, cached between builds.
AddFoodCatalog currentAddFoodCatalog() {
  if (_cachedAddFoodCatalog != null &&
      identical(_cachedAddFoodCatalogSource, _swissCatalog)) {
    return _cachedAddFoodCatalog!;
  }
  _cachedAddFoodCatalog = buildAddFoodCatalog(catalog: _swissCatalog);
  _cachedAddFoodCatalogSource = _swissCatalog;
  return _cachedAddFoodCatalog!;
}

/// The search index for the currently loaded picker catalog, precomputed and
/// cached between builds.
AddFoodSearchIndex currentAddFoodSearchIndex() {
  final catalog = currentAddFoodCatalog();
  if (_cachedAddFoodIndex != null &&
      identical(_cachedAddFoodIndexCatalog, catalog)) {
    return _cachedAddFoodIndex!;
  }
  _cachedAddFoodIndex = AddFoodSearchIndex(catalog.all);
  _cachedAddFoodIndexCatalog = catalog;
  return _cachedAddFoodIndex!;
}

/// Pure search over the picker catalog.
///
/// With an empty query it returns the built-in and portion-table foods in
/// their group order.
List<AddFood> searchAddFoods(String query,
    {List<AddFood>? foods, SwissFoodCatalog? catalog}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) {
    final built = catalog != null
        ? buildAddFoodCatalog(catalog: catalog)
        : currentAddFoodCatalog();
    return List.unmodifiable(
        [for (final group in built.emptySearchGroups) ...group.foods]);
  }
  final pool = foods ??
      (catalog == null
          ? currentAddFoodCatalog().all
          : buildAddFoodCatalog(catalog: catalog).all);
  return AddFoodSearchIndex(pool).search(trimmed);
}

// ---------------------------------------------------------------------------
// Saved meals and analysis

class AddFoodPart {
  const AddFoodPart({
    required this.food,
    required this.grams,
    this.portionLabel,
    this.piece,
  });

  final AddFood food;
  final double grams;
  final String? portionLabel;
  final ComponentPiece? piece;

  Tier1Nutrients get nutrients => food.nutrientsForGrams(grams);

  Map<String, dynamic> get source {
    if (food.isSwiss) {
      return {
        'kind': 'swiss_fcdb',
        'recordId': food.id,
        'sourceUrl': swissFoodCatalogUrl,
        'version': swissFoodCatalogVersion,
        'description': food.description,
      };
    }
    final record = manualFood(food.id);
    return {
      'kind': 'database_match',
      'recordId': food.id,
      'sourceUrl': record?.sourceUrl,
      'version': manualFoodCatalogVersion,
      'description': record?.description,
    };
  }

  String get preparation {
    if (food.isSwiss) return '';
    return manualFood(food.id)?.preparation ?? '';
  }

  Map<String, dynamic> toComponent() => {
        'name': food.name,
        'massG': grams,
        'catalogId': food.isSwiss ? null : food.id,
        'preparation': preparation,
        'assumptions': <String>[],
        'nutrients': nutrients.toJson(),
        'estimatedPer100': {
          'kcal': food.per100['kcal'],
          'proteinG': food.per100['proteinG'],
          'carbsG': food.per100['carbsG'],
          'fatG': food.per100['fatG'],
        },
        'piece': piece == null
            ? null
            : {
                'one': piece!.one,
                'many': piece!.many,
                'count': piece!.count,
              },
        'source': source,
      };
}

/// Sums part nutrients; a null macro anywhere makes that total null.
Tier1Nutrients sumAddFoodParts(List<AddFoodPart> parts) {
  var kcal = 0.0;
  double? protein = 0.0;
  double? carbs = 0.0;
  double? fat = 0.0;
  for (final part in parts) {
    final nutrients = part.nutrients;
    kcal += nutrients.kcal;
    protein = protein == null || nutrients.proteinG == null
        ? null
        : protein + nutrients.proteinG!;
    carbs = carbs == null || nutrients.carbsG == null
        ? null
        : carbs + nutrients.carbsG!;
    fat = fat == null || nutrients.fatG == null ? null : fat + nutrients.fatG!;
  }
  return Tier1Nutrients(
    kcal: kcal,
    proteinG: protein,
    carbsG: carbs,
    fatG: fat,
  );
}

/// Builds an analysis with one component per part, in the same shape as
/// [Tier1Meal.enrich] uses for a meal without an estimate.
Map<String, dynamic> buildAddFoodAnalysis({
  required String mealName,
  required List<AddFoodPart> parts,
}) {
  final components = [for (final part in parts) part.toComponent()];
  final totals = sumAddFoodParts(parts).toJson();
  return {
    'schemaVersion': 1,
    'mealName': mealName,
    'ambiguities': <String>[],
    'askAddedFat': false,
    'components': components,
    'totals': totals,
  };
}

/// Toppings that keep their capital letter inside a meal name.
const _properFoodNames = [
  'Appenzeller', 'Brie', 'Camembert', 'Emmental', 'Gruyère', 'Lyoner', //
  'Mostbröckli', 'Tête de Moine', 'Tilsit',
];

String addFoodMealName(AddFood food, List<AddFood> toppings) {
  final names = [
    for (final item in toppings)
      _properFoodNames.any(item.name.startsWith)
          ? item.name
          : item.name[0].toLowerCase() + item.name.substring(1),
  ];
  final name = switch (names) {
    [] => food.name,
    [final only] => '${food.name} with $only',
    _ => '${food.name} with ${names.sublist(0, names.length - 1).join(', ')} '
        'and ${names.last}',
  };
  return name.length <= 160 ? name : name.substring(0, 160);
}
