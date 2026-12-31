import 'local_meal.dart';
import 'manual_nutrient_catalog.dart';
import 'off_lookup.dart';
import 'packaged_drink.dart';

/// The photo-correction request contract.
const photoCorrectionConsent = 'tier1-photo-correction-v1';
const extraPhotoByteLimit = 1600000;
const extraPhotoLimit = 3;
const extraPhotoCountLimit = 12;

const _nutrientKeys = {'kcal', 'proteinG', 'carbsG', 'fatG'};
const _changeKeys = {
  'index',
  'name',
  'grams',
  'nutrients',
  'piece',
  'weighed',
  'reason'
};
const _pieceKeys = {'one', 'many', 'count'};

Map<String, dynamic> _stringMap(Object? value, String label) {
  if (value is! Map) throw const FormatException('Invalid correction object');
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) throw const FormatException('Invalid correction key');
    if (result.containsKey(key)) {
      throw const FormatException('Duplicate correction key');
    }
    result[key] = entry.value;
  }
  return result;
}

bool _boundedLength(Object? value, int minimum, int maximum) =>
    value is String &&
    value.trim().length >= minimum &&
    value.trim().length <= maximum &&
    value.length <= maximum;

double _boundedNumber(Object? value, double maximum, String label) {
  if (value is! num || !value.isFinite || value < 0 || value > maximum) {
    throw const FormatException('Invalid correction number');
  }
  return value.toDouble();
}

Tier1Nutrients? parseMealNutrients(Object? value) {
  if (value == null) return null;
  final map = _stringMap(value, 'nutrients');
  if (map.containsKey('kcal') == false ||
      map.keys.any((key) => !_nutrientKeys.contains(key))) {
    throw const FormatException('Invalid correction nutrients');
  }
  return Tier1Nutrients(
    kcal: _boundedNumber(map['kcal'], 1000000, 'kcal'),
    proteinG:
        map['proteinG'] == null ? null : _boundedNumber(map['proteinG'], 1000000, 'proteinG'),
    carbsG:
        map['carbsG'] == null ? null : _boundedNumber(map['carbsG'], 1000000, 'carbsG'),
    fatG: map['fatG'] == null ? null : _boundedNumber(map['fatG'], 1000000, 'fatG'),
  );
}

ComponentPiece? _parsePiece(Object? value) {
  if (value == null) return null;
  final map = _stringMap(value, 'piece');
  if (map.length != _pieceKeys.length ||
      map.keys.any((key) => !_pieceKeys.contains(key))) {
    throw const FormatException('Invalid correction piece');
  }
  final one = map['one'], many = map['many'], count = map['count'];
  if (!_boundedLength(one, 1, 40) || !_boundedLength(many, 1, 40)) {
    throw const FormatException('Invalid correction piece');
  }
  if (count is! int || count < 1 || count > 500) {
    throw const FormatException('Invalid correction piece count');
  }
  return (one: (one as String).trim(), many: (many as String).trim(), count: count);
}

/// One suggested change from a photo correction response.
class MealChange {
  MealChange({
    required this.index,
    required this.name,
    required this.grams,
    required this.nutrients,
    required this.piece,
    required this.weighed,
    required this.reason,
  }) {
    if (index != null && (index! < 0 || index! > 19)) {
      throw const FormatException('Invalid correction index');
    }
    if (!_boundedLength(name, 1, 160)) {
      throw const FormatException('Invalid correction name');
    }
    if (!grams.isFinite || grams < 0 || grams > 100000) {
      throw const FormatException('Invalid correction grams');
    }
    if (reason.length > 160) {
      throw const FormatException('Invalid correction reason');
    }
    if (index == null && (grams <= 0 || nutrients == null)) {
      throw const FormatException('A new food needs grams and nutrients');
    }
  }

  final int? index;
  final String name;
  final double grams;
  final Tier1Nutrients? nutrients;
  final ComponentPiece? piece;
  final bool weighed;
  final String reason;

  factory MealChange.fromJson(Object? value) {
    final map = _stringMap(value, 'change');
    if (map.length != _changeKeys.length ||
        map.keys.any((key) => !_changeKeys.contains(key))) {
      throw const FormatException('Invalid correction change');
    }
    final rawIndex = map['index'];
    if (rawIndex != null && rawIndex is! int) {
      throw const FormatException('Invalid correction index');
    }
    final rawName = map['name'];
    if (!_boundedLength(rawName, 1, 160)) {
      throw const FormatException('Invalid correction name');
    }
    final grams = _boundedNumber(map['grams'], 100000, 'grams');
    final nutrients = parseMealNutrients(map['nutrients']);
    final piece = _parsePiece(map['piece']);
    final weighed = map['weighed'];
    if (weighed is! bool) {
      throw const FormatException('Invalid correction weighed flag');
    }
    final reason = map['reason'];
    if (reason is! String || reason.length > 160) {
      throw const FormatException('Invalid correction reason');
    }
    return MealChange(
      index: rawIndex as int?,
      name: (rawName as String).trim(),
      grams: grams,
      nutrients: nutrients,
      piece: piece,
      weighed: weighed,
      reason: reason.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
        'index': index,
        'name': name,
        'grams': grams,
        'nutrients': nutrients?.toJson(),
        'piece': piece == null
            ? null
            : {'one': piece!.one, 'many': piece!.many, 'count': piece!.count},
        'weighed': weighed,
        'reason': reason,
      };
}

/// A whole correction response: changes plus the note about assumed amounts.
class MealCorrection {
  MealCorrection({required List<MealChange> changes, required this.note})
      : changes = List.unmodifiable(changes) {
    if (this.changes.length > 20) {
      throw const FormatException('Too many correction changes');
    }
    if (note.length > 200) {
      throw const FormatException('Invalid correction note');
    }
    final seen = <int>{};
    for (final change in this.changes) {
      final index = change.index;
      if (index != null && !seen.add(index)) {
        throw const FormatException('Duplicate correction index');
      }
    }
  }

  final List<MealChange> changes;
  final String note;

  factory MealCorrection.fromJson(Object? value) {
    final map = _stringMap(value, 'correction');
    if (map.length != 2 ||
        !map.containsKey('changes') ||
        !map.containsKey('note')) {
      throw const FormatException('Invalid correction response');
    }
    final rawChanges = map['changes'];
    if (rawChanges is! List || rawChanges.length > 20) {
      throw const FormatException('Invalid correction changes');
    }
    final note = map['note'];
    if (note is! String || note.length > 200) {
      throw const FormatException('Invalid correction note');
    }
    return MealCorrection(
      changes: [
        for (final item in rawChanges) MealChange.fromJson(item)
      ],
      note: note.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
        'changes': [for (final change in changes) change.toJson()],
        'note': note,
      };
}

MealCorrection parseMealCorrection(Object? value) => MealCorrection.fromJson(value);

List<MealChange> parseMealChanges(Object? value) =>
    MealCorrection.fromJson(value).changes;

/// The grams of a meal without an estimate, when its saved entry knows them.
double? knownMealGrams(Tier1Meal meal) {
  final manual = meal.metadata[manualFoodMetadataKey];
  if (manual is Map) {
    final grams = manual['grams'];
    if (grams is num && grams.isFinite && grams > 0 && grams <= 100000) {
      return grams.toDouble();
    }
  }
  final label = meal.metadata['barcodeLabel'];
  if (label is Map) {
    try {
      final quantity = BarcodeQuantity.fromJson(label['quantity']);
      final amount = quantity.amount;
      if (amount.isFinite && amount > 0 && amount <= 100000) return amount;
    } catch (_) {
      // Malformed saved label: treat the amount as unknown.
    }
  }
  final drink = meal.metadata['packagedDrink'];
  if (drink != null) {
    try {
      final volume = PackagedDrink.fromJson(drink).volumeMl;
      if (volume.isFinite && volume > 0 && volume <= 100000) return volume;
    } catch (_) {
      // Malformed saved drink: treat the amount as unknown.
    }
  }
  return null;
}

/// The foods a photo correction request describes, 1..20 entries.
List<Map<String, dynamic>> enrichmentComponents(Tier1Meal meal) {
  final served = meal.served;
  if (served == null) {
    throw const FormatException('Meal has no totals');
  }
  if (meal.canCorrectPortions) {
    final count = (meal.analysis!['components'] as List).length;
    if (count == 0 || count > 20) {
      throw const FormatException('Invalid meal components');
    }
    return List.generate(count, (index) {
      final name = meal.componentName(index).trim();
      final grams = meal.componentMassG(index);
      final kcal = meal.componentKcal(index);
      _checkComponent(index: index, name: name, grams: grams, kcal: kcal);
      return {
        'index': index,
        'name': name,
        'grams': grams,
        'kcal': kcal
      };
    });
  }
  final name = meal.name.trim();
  if (name.isEmpty || name.length > 160) {
    throw const FormatException('Invalid meal name');
  }
  _checkComponent(
      index: 0, name: name, grams: knownMealGrams(meal), kcal: served.kcal);
  return [
    {
      'index': 0,
      'name': name,
      'grams': knownMealGrams(meal),
      'kcal': served.kcal
    }
  ];
}

void _checkComponent(
    {required int index,
    required String name,
    required double? grams,
    required double? kcal}) {
  if (index < 0 ||
      index > 19 ||
      name.isEmpty ||
      name.length > 160 ||
      (grams != null && (!grams.isFinite || grams < 0 || grams > 100000)) ||
      (kcal != null && (!kcal.isFinite || kcal < 0 || kcal > 1000000))) {
    throw const FormatException('Invalid meal component');
  }
}

/// Builds the photo correction request for a saved meal.
Map<String, dynamic> buildPhotoCorrectionRequest(
  Tier1Meal meal, {
  required String instruction,
  required List<String> photos,
  String? mealPhoto,
}) {
  final text = instruction.trim();
  if (text.length > 500) {
    throw const FormatException('Instruction is too long');
  }
  if (photos.length > extraPhotoLimit) {
    throw const FormatException('Too many photos');
  }
  if (photos.isEmpty && text.isEmpty) {
    throw const FormatException('Add a photo or an instruction');
  }
  final mealName = meal.name.trim();
  if (mealName.isEmpty || mealName.length > 160) {
    throw const FormatException('Invalid meal name');
  }
  return {
    'consent': photoCorrectionConsent,
    'instruction': text,
    'mealName': mealName,
    'photos': List<String>.of(photos),
    if (mealPhoto != null) 'mealPhoto': mealPhoto,
    'components': enrichmentComponents(meal),
  };
}
