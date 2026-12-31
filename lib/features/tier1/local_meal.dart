import 'photo_attempt.dart';
import 'meal_enrichment.dart';
import 'off_lookup.dart';
import 'manual_nutrient_catalog.dart';
import 'portion_input.dart';
import 'packaged_drink.dart';

/// A countable unit named by an estimate, such as 20 slices in 180 g.
typedef ComponentPiece = ({String one, String many, int count});

/// Local Tier1 records separate approximate served food from confirmed intake.
class Tier1Nutrients {
  Tier1Nutrients({required this.kcal, this.proteinG, this.carbsG, this.fatG}) {
    for (final value in [kcal, proteinG, carbsG, fatG]) {
      if (value != null && (!value.isFinite || value < 0 || value > 1000000)) {
        throw ArgumentError('Nutrition must be finite and nonnegative');
      }
    }
  }
  final double kcal;
  final double? proteinG, carbsG, fatG;
  factory Tier1Nutrients.fromJson(Map<String, dynamic> json) => Tier1Nutrients(
        kcal: (json['kcal'] as num).toDouble(),
        proteinG: (json['proteinG'] as num?)?.toDouble(),
        carbsG: (json['carbsG'] as num?)?.toDouble(),
        fatG: (json['fatG'] as num?)?.toDouble(),
      );
  Map<String, dynamic> toJson() =>
      {'kcal': kcal, 'proteinG': proteinG, 'carbsG': carbsG, 'fatG': fatG};
  Tier1Nutrients scaled(double factor) => Tier1Nutrients(
      kcal: kcal * factor,
      proteinG: proteinG == null ? null : proteinG! * factor,
      carbsG: carbsG == null ? null : carbsG! * factor,
      fatG: fatG == null ? null : fatG! * factor);
}

/// Marks a food whose saved mass is only a stand-in.
const amountUnknownAssumption = 'Amount unknown';

class Tier1Meal {
  Tier1Meal(
      {required this.id,
      required this.capturedAt,
      required this.name,
      this.served,
      this.photoPath,
      this.metadata = const {},
      this.analysis,
      this.analysisPending = false,
      this.attempt,
      this.completedAttemptId,
      this.consumedFraction,
      this.cloudConsent = false,
      this.source = 'manual',
      this.revision = 0,
      this.repeatOf,
      Map<int, double> portionOverrides = const {},
      Map<int, PortionInput> portionInputs = const {},
      Map<int, String> foodOverrides = const {},
      String? foodOverridesCatalogVersion,
      List<Map<String, dynamic>> adjustmentHistory = const []})
      : portionOverrides = Map.unmodifiable(portionOverrides),
        portionInputs = Map.unmodifiable(portionInputs),
        foodOverrides = Map.unmodifiable(foodOverrides),
        foodOverridesCatalogVersion = foodOverrides.isEmpty
            ? null
            : foodOverridesCatalogVersion ?? manualFoodCatalogVersion,
        adjustmentHistory = List.unmodifiable(adjustmentHistory
            .map((e) => Map<String, dynamic>.unmodifiable(e))) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(id) ||
        name.trim().isEmpty ||
        name.length > 160 ||
        revision < 0 ||
        (attempt != null && (!cloudConsent || !analysisPending)) ||
        (analysisPending && photoPath == null)) {
      throw ArgumentError('Invalid meal record');
    }
    if (consumedFraction != null &&
        (!consumedFraction!.isFinite ||
            consumedFraction! < 0 ||
            consumedFraction! > 1 ||
            served == null)) {
      throw ArgumentError('Invalid confirmed consumption');
    }
    if (foodOverrides.isNotEmpty) {
      final (components, _) = _portionBasis();
      if (this.foodOverridesCatalogVersion != manualFoodCatalogVersion) {
        throw const FormatException(
            'Unsupported saved food catalog; data retained');
      }
      for (final entry in foodOverrides.entries) {
        if (entry.key < 0 ||
            entry.key >= components.length ||
            manualFood(entry.value) == null) {
          throw const FormatException(
              'Invalid saved food selection; data retained');
        }
      }
    }
    for (final entry in portionInputs.entries) {
      final index = entry.key, input = entry.value;
      final (components, _) = _portionBasis();
      if (index < 0 ||
          index >= components.length ||
          (componentMassG(index) - input.grams).abs() > .000001 ||
          (input.referenceSource == 'photo' &&
              input.referenceGrams !=
                  (components[index]['massG'] as num).toDouble()) ||
          (householdReferences.containsKey(input.referenceSource) &&
              input.referenceSource != componentRecordId(index))) {
        throw const FormatException(
            'Stored food quantity disagrees with its reference');
      }
    }
    if (portionOverrides.isNotEmpty || portionInputs.isNotEmpty) {
      final (components, baseline) = _portionBasis();
      for (final entry in portionOverrides.entries) {
        if (entry.key < 0 ||
            entry.key >= components.length ||
            !entry.value.isFinite ||
            entry.value < 0 ||
            entry.value > 100000) {
          throw ArgumentError('Invalid saved portion');
        }
      }
      if (!_sameNutrients(
          served,
          _sumComponents(components, portionOverrides,
              baseline: baseline, foods: foodOverrides),
          approximate: true)) {
        throw ArgumentError('Saved portions and served totals disagree');
      }
    }
  }
  final String id, name, source;
  final DateTime capturedAt;
  final Tier1Nutrients? served;
  final String? photoPath, repeatOf;
  final Map<String, dynamic> metadata;
  final Map<String, dynamic>? analysis;
  final bool analysisPending;
  final PhotoAttempt? attempt;
  // Local notification association. Edits invalidate it.
  final String? completedAttemptId;
  final double? consumedFraction;
  final bool cloudConsent;
  final int revision;
  final Map<int, double> portionOverrides;
  final Map<int, PortionInput> portionInputs;
  final Map<int, String> foodOverrides;
  final String? foodOverridesCatalogVersion;
  final List<Map<String, dynamic>> adjustmentHistory;
  double? get consumedKcal =>
      consumedFraction == null ? null : served!.kcal * consumedFraction!;
  String get consumptionSource =>
      consumedFraction == null ? 'served_only' : 'confirmed_fraction';

  Tier1Meal _copy(
          {String? name,
          Tier1Nutrients? served,
          bool? cloudConsent,
          int? revision,
          Map<String, dynamic>? analysis,
          bool? analysisPending,
          PhotoAttempt? attempt,
          String? completedAttemptId,
          String? source,
          double? fraction,
          bool resetConsumption = false,
          Map<int, double>? portionOverrides,
          Map<int, PortionInput>? portionInputs,
          Map<int, String>? foodOverrides,
          List<Map<String, dynamic>>? adjustmentHistory,
          Map<String, dynamic>? metadata}) =>
      Tier1Meal(
          id: id,
          capturedAt: capturedAt,
          name: name ?? this.name,
          served: served ?? this.served,
          photoPath: photoPath,
          metadata: metadata ?? this.metadata,
          analysis: analysis ?? this.analysis,
          analysisPending: analysisPending ?? this.analysisPending,
          attempt: analysisPending == false ? null : attempt ?? this.attempt,
          completedAttemptId: completedAttemptId,
          cloudConsent: cloudConsent ?? this.cloudConsent,
          source: source ?? this.source,
          revision: revision ?? this.revision,
          repeatOf: repeatOf,
          portionOverrides: portionOverrides ?? this.portionOverrides,
          portionInputs: portionInputs ?? this.portionInputs,
          foodOverrides: foodOverrides ?? this.foodOverrides,
          adjustmentHistory: adjustmentHistory ?? this.adjustmentHistory,
          consumedFraction:
              resetConsumption ? null : fraction ?? consumedFraction);
  PackagedDrink? get packagedDrink => metadata.containsKey('packagedDrink')
      ? PackagedDrink.fromJson(metadata['packagedDrink'])
      : null;

  static bool isExtraPhotoName(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= 255 &&
      !value.contains('/') &&
      !value.contains('\\') &&
      value != '.' &&
      value != '..';

  /// Saved extra photo file names. Malformed entries are ignored.
  List<String> get extraPhotos {
    final raw = metadata['extraPhotos'];
    if (raw is! List) return const [];
    final names = <String>[];
    for (final value in raw) {
      if (!isExtraPhotoName(value)) continue;
      final name = value as String;
      if (!names.contains(name)) names.add(name);
      if (names.length == extraPhotoCountLimit) break;
    }
    return List.unmodifiable(names);
  }

  Tier1Meal withPackagedDrink(String name, PackagedDrink drink) {
    if (revision != 0 ||
        served != null ||
        analysis != null ||
        photoPath != null) {
      throw StateError('Packaged drinks require a new manual meal');
    }
    return _copy(
        name: name.trim(),
        served: drink.total,
        source: 'manual',
        metadata: {...metadata, 'packagedDrink': drink.toJson()});
  }

  Tier1Meal withBarcodeLabel(BarcodeProduct product, BarcodeQuantity quantity) {
    // A photo may carry a label read off its barcode; an AI estimate may not.
    if (analysis != null) {
      throw StateError('Barcode labels require a meal without an estimate');
    }
    final total = product.scale(quantity);
    return _copy(
        name: revision == 0 || name == 'New meal' ? product.displayName : name,
        served: total,
        source: 'manual',
        resetConsumption: true,
        metadata: {
          ...metadata,
          'barcodeLabel': {
            'product': product.toJson(),
            'quantity': quantity.toJson()
          }
        });
  }

  Tier1Meal withRevision(int value) =>
      _copy(revision: value, completedAttemptId: completedAttemptId);
  Tier1Meal withConsent() => _copy(cloudConsent: true);
  Tier1Meal withAttempt(PhotoAttempt value) =>
      _copy(analysisPending: true, attempt: value);
  Tier1Meal withAnalysisPending([bool pending = true]) =>
      _copy(analysisPending: pending);
  Tier1Meal confirmConsumption(double fraction) =>
      _copy(fraction: fraction, analysisPending: false);
  Tier1Meal clearConsumption() =>
      _copy(resetConsumption: true, analysisPending: false);
  static const _nutrientKeys = ['kcal', 'proteinG', 'carbsG', 'fatG'];
  static bool _sameNutrients(Tier1Nutrients? a, Tier1Nutrients? b,
      {bool approximate = false}) {
    if (a == null || b == null) return a == b;
    final left = a.toJson(), right = b.toJson();
    return _nutrientKeys.every((key) {
      final x = left[key] as double?, y = right[key] as double?;
      return x == y ||
          (approximate && x != null && y != null && (x - y).abs() <= .000001);
    });
  }

  static Tier1Nutrients _sumComponents(
      List<Map<String, dynamic>> components, Map<int, double> overrides,
      {Tier1Nutrients? baseline, Map<int, String> foods = const {}}) {
    // Returning the baseline also restores its exact stored floating-point values.
    if (overrides.isEmpty && foods.isEmpty && baseline != null) return baseline;
    final totals = <String, dynamic>{for (final key in _nutrientKeys) key: 0.0};
    for (var index = 0; index < components.length; index++) {
      final component = components[index];
      final original = (component['massG'] as num).toDouble();
      final record = foods[index] == null ? null : manualFood(foods[index]!)!;
      final factor =
          (overrides[index] ?? original) / (record == null ? original : 100);
      final nutrients = record?.per100 ??
          Tier1Nutrients.fromJson(
                  Map<String, dynamic>.from(component['nutrients'] as Map))
              .toJson();
      for (final key in _nutrientKeys) {
        final n = nutrients[key] as double?;
        // An unknown amount stays unknown even when that food is excluded.
        totals[key] = totals[key] == null || n == null
            ? null
            : (totals[key] as double) + n * factor;
      }
    }
    if (baseline != null && foods.isEmpty) {
      for (final key in _nutrientKeys) {
        if (baseline.toJson()[key] == null) totals[key] = null;
      }
    }
    return Tier1Nutrients.fromJson(totals);
  }

  (List<Map<String, dynamic>>, Tier1Nutrients) _portionBasis() {
    final value = analysis;
    if (value == null) throw StateError('No original food estimate');
    final components = (value['components'] as List)
        .map((c) => Map<String, dynamic>.from(c as Map))
        .toList();
    if (components.isEmpty) throw StateError('No original food portions');
    for (final component in components) {
      final mass = (component['massG'] as num).toDouble();
      if (!mass.isFinite || mass <= 0 || mass > 100000) {
        throw StateError('Invalid original portion');
      }
    }
    final baseline = Tier1Nutrients.fromJson(
        Map<String, dynamic>.from(value['totals'] as Map));
    final sum = _sumComponents(components, const {}).toJson(),
        declared = baseline.toJson();
    for (final key in _nutrientKeys) {
      final n = declared[key] as double?, s = sum[key] as double?;
      if (n != null && (s == null || (n - s).abs() > .000001)) {
        throw StateError('Original food totals disagree');
      }
    }
    return (components, baseline);
  }

  bool get canCorrectPortions {
    try {
      _portionBasis();
      return true;
    } catch (_) {
      return false;
    }
  }

  double componentMassG(int index) {
    final (components, _) = _portionBasis();
    RangeError.checkValidIndex(index, components);
    return portionOverrides[index] ??
        (components[index]['massG'] as num).toDouble();
  }

  /// Saved scale-weighed component indexes. Malformed metadata is ignored.
  List<int> get weighedComponents {
    final raw = metadata['weighedComponents'];
    if (raw is! List) return const [];
    final components = analysis?['components'];
    final count = components is List ? components.length : null;
    final indexes = <int>{};
    for (final value in raw) {
      if (value is int && value >= 0 && (count == null || value < count)) {
        indexes.add(value);
      }
    }
    final sorted = indexes.toList()..sort();
    return List.unmodifiable(sorted);
  }

  bool isWeighedComponent(int index) => weighedComponents.contains(index);

  Map<String, dynamic> _metadataWithWeighed(Iterable<int> indexes) {
    final sorted = indexes.toSet().toList()..sort();
    final result = Map<String, dynamic>.from(metadata);
    if (sorted.isEmpty) {
      result.remove('weighedComponents');
    } else {
      result['weighedComponents'] = sorted;
    }
    return result;
  }

  bool get hasManualNutritionOverride {
    if (analysis == null || served == null) return false;
    try {
      final (components, baseline) = _portionBasis();
      return !_sameNutrients(
          served,
          _sumComponents(components, portionOverrides,
              baseline: baseline, foods: foodOverrides),
          approximate: true);
    } catch (_) {
      try {
        return !_sameNutrients(
            served,
            Tier1Nutrients.fromJson(
                Map<String, dynamic>.from(analysis!['totals'] as Map)),
            approximate: true);
      } catch (_) {
        return true;
      }
    }
  }

  bool get hasPendingPreparationQuestion {
    final question = analysis?['question'];
    return canCorrectPortions &&
        !hasManualNutritionOverride &&
        question is Map &&
        question['answered'] != true &&
        question['options'] is List;
  }

  List<Map<String, dynamic>> _record(
          String kind, DateTime? at, Map<String, dynamic> change) =>
      [
        ...adjustmentHistory,
        {
          'kind': kind,
          'at': at?.toUtc().toIso8601String(),
          'previous': {
            'name': name,
            'analysis': analysis,
            'served': served?.toJson(),
            'source': source,
            'portionOverrides': {
              for (final e in portionOverrides.entries)
                e.key.toString(): e.value
            },
            if (portionInputs.isNotEmpty)
              'portionInputs': {
                for (final e in portionInputs.entries)
                  e.key.toString(): e.value.toJson()
              },
            if (foodOverrides.isNotEmpty)
              'foodOverrides': {
                for (final e in foodOverrides.entries) e.key.toString(): e.value
              },
            if (foodOverrides.isNotEmpty)
              'foodOverridesCatalogVersion': foodOverridesCatalogVersion
          },
          'change': change
        },
      ];
  Tier1Meal correctPortion(int index, double grams,
      {required DateTime at, PortionInput? input, bool? weighed}) {
    if (!grams.isFinite || grams < 0 || grams > 100000) {
      throw ArgumentError('Invalid served grams');
    }
    if (!canCorrectPortions) {
      throw StateError('Original estimate cannot be recalculated');
    }
    // A scale reading replaces counted pieces, volume or a batch share.
    if (weighed == true) input = null;
    final (components, baseline) = _portionBasis();
    RangeError.checkValidIndex(index, components);
    final current = componentMassG(index);
    if (grams == current &&
        (input == null
            ? !portionInputs.containsKey(index)
            : input.sameAs(portionInputs[index])) &&
        (weighed == true) == isWeighedComponent(index)) {
      return this;
    }
    final inputs = Map<int, PortionInput>.of(portionInputs);
    if (input == null) {
      inputs.remove(index);
    } else {
      inputs[index] = input;
    }
    final original = (components[index]['massG'] as num).toDouble();
    final overrides = Map<int, double>.from(portionOverrides);
    if (grams == original) {
      overrides.remove(index);
    } else {
      overrides[index] = grams;
    }
    final weighedIndexes = weighedComponents.toList();
    if (weighed == true) {
      if (!weighedIndexes.contains(index)) weighedIndexes.add(index);
    } else {
      weighedIndexes.remove(index);
    }
    return _copy(
        served: _sumComponents(components, overrides,
            baseline: baseline, foods: foodOverrides),
        metadata: _metadataWithWeighed(weighedIndexes),
        portionOverrides: overrides,
        portionInputs: inputs,
        source:
            foodOverrides.isEmpty ? 'portion_correction' : 'food_correction',
        resetConsumption: true,
        analysisPending: false,
        adjustmentHistory: _record('portion', at, {
          'componentIndex': index,
          'fromG': current,
          'toG': grams,
          if (input != null) 'input': input.toJson(),
          'originalG': original
        }));
  }

  /// Calories of one food at its current portion and record, by the same
  /// arithmetic as [_sumComponents]; null when its calories are unknown.
  double? componentKcal(int index) =>
      componentKcalAt(index, componentMassG(index));

  /// Calories of one food if it weighed [grams], by the same arithmetic as
  /// [componentKcal]; null when its calories are unknown.
  double? componentKcalAt(int index, double grams) {
    final (components, _) = _portionBasis();
    RangeError.checkValidIndex(index, components);
    final original = (components[index]['massG'] as num).toDouble();
    final record =
        foodOverrides[index] == null ? null : manualFood(foodOverrides[index]!);
    final kcal = record?.per100['kcal'] ??
        ((components[index]['nutrients'] as Map)['kcal'] as num?)?.toDouble();
    if (kcal == null) return null;
    return kcal * grams / (record == null ? original : 100);
  }

  String componentName(int index) {
    final (components, _) = _portionBasis();
    RangeError.checkValidIndex(index, components);
    return foodOverrides[index] == null
        ? components[index]['name'] as String
        : manualFood(foodOverrides[index]!)!.description;
  }

  String? componentRecordId(int index) {
    final (components, _) = _portionBasis();
    final source = components[index]['source'] as Map;
    return foodOverrides[index] ??
        (source['kind'] == 'database_match'
            ? source['recordId'] as String?
            : null);
  }

  /// The countable unit of one food, or null when the estimate has none.
  /// Malformed saved data is ignored instead of failing the whole meal.
  ComponentPiece? componentPiece(int index) {
    try {
      final (components, _) = _portionBasis();
      RangeError.checkValidIndex(index, components);
      final component = components[index];
      final mass = (component['massG'] as num).toDouble();
      if (!mass.isFinite || mass <= 0) return null;
      final raw = component['piece'];
      if (raw != null) {
        if (raw is! Map) return null;
        final one = raw['one'], many = raw['many'], count = raw['count'];
        if (one is! String || many is! String || count is! int) return null;
        final label = one.trim(), plural = many.trim();
        if (label.isEmpty ||
            plural.isEmpty ||
            label.length > 40 ||
            plural.length > 40 ||
            count < 1 ||
            count > 500) {
          return null;
        }
        return (one: label, many: plural, count: count);
      }
      final recordId = componentRecordId(index);
      final reference = recordId == null ? null : householdReferences[recordId];
      if (reference == null || reference.unit != 'pieces') return null;
      final gramsPerPiece = reference.grams / reference.amount;
      if (!gramsPerPiece.isFinite || gramsPerPiece <= 0) return null;
      final count = (mass / gramsPerPiece).round();
      return (
        one: 'piece',
        many: 'pieces',
        count: count < 1 ? 1 : (count > 500 ? 500 : count)
      );
    } catch (_) {
      return null;
    }
  }

  /// What one counted piece of this food weighs in this meal, such as 45 g for
  /// a slice. Null when the meal has no count or the food was replaced.
  double? componentPieceGrams(int index) {
    final piece = componentPiece(index);
    if (piece == null || foodOverrides.containsKey(index)) return null;
    final (components, _) = _portionBasis();
    return (components[index]['massG'] as num).toDouble() / piece.count;
  }

  Tier1Meal correctFood(int index, String? recordId, {required DateTime at}) {
    final (components, baseline) = _portionBasis();
    RangeError.checkValidIndex(index, components);
    if (recordId != null && manualFood(recordId) == null) {
      throw ArgumentError('Unsupported food record');
    }
    final source = components[index]['source'] as Map;
    if (source['kind'] == 'database_match' && source['recordId'] == recordId) {
      recordId = null;
    }
    if (foodOverrides[index] == recordId) return this;
    final foods = Map<int, String>.from(foodOverrides);
    if (recordId == null) {
      foods.remove(index);
    } else {
      foods[index] = recordId;
    }
    return _copy(
        foodOverrides: foods,
        portionInputs: {...portionInputs}..remove(index),
        metadata: isWeighedComponent(index)
            ? _metadataWithWeighed(
                weighedComponents.where((entry) => entry != index))
            : metadata,
        served: _sumComponents(components, portionOverrides,
            baseline: baseline, foods: foods),
        source: foods.isNotEmpty
            ? 'food_correction'
            : portionOverrides.isNotEmpty
                ? 'portion_correction'
                : 'A1',
        resetConsumption: true,
        analysisPending: false,
        adjustmentHistory: _record('food', at, {
          'componentIndex': index,
          'fromRecordId': foodOverrides[index],
          'toRecordId': recordId,
          'catalogVersion': manualFoodCatalogVersion
        }));
  }

  static const _correctionSource = {
    'kind': 'correction',
    'recordId': null,
    'sourceUrl': null,
    'version': null,
    'description': null
  };
  static const _savedEntrySource = {
    'kind': 'saved_entry',
    'recordId': null,
    'sourceUrl': null,
    'version': null,
    'description': null
  };

  static Map<String, dynamic> _correctionComponent(MealChange change) => {
        'name': change.name,
        'massG': change.grams,
        'catalogId': null,
        'preparation': null,
        'assumptions': [change.reason],
        'nutrients': change.nutrients!.toJson(),
        'estimatedPer100': change.nutrients!.scaled(100 / change.grams).toJson(),
        'piece': change.piece == null
            ? null
            : {
                'one': change.piece!.one,
                'many': change.piece!.many,
                'count': change.piece!.count
              },
        'source': Map<String, dynamic>.from(_correctionSource),
      };

  /// Applies photo-correction changes to this same meal, never creating one.
  Tier1Meal enrich(List<MealChange> changes,
      {required DateTime at, List<String> photos = const []}) {
    if (served == null) throw StateError('Meal has no totals');
    if (changes.length > 20) {
      throw const FormatException('Too many correction changes');
    }
    final seen = <int>{};
    for (final change in changes) {
      final index = change.index;
      if (index != null && !seen.add(index)) {
        throw const FormatException('Duplicate correction index');
      }
    }
    final usable = canCorrectPortions;
    final baseName = name.trim();
    final List<Map<String, dynamic>> components;
    final Map<int, double> overrides;
    final Map<int, PortionInput> inputs;
    final Map<int, String> foods;
    final List<int> weighed;
    var unknownBase = false;
    if (usable) {
      final (original, _) = _portionBasis();
      components = original;
      overrides = Map<int, double>.from(portionOverrides);
      inputs = Map<int, PortionInput>.from(portionInputs);
      foods = Map<int, String>.from(foodOverrides);
      weighed = weighedComponents.toList();
    } else {
      components = [];
      overrides = {};
      inputs = {};
      foods = {};
      weighed = [];
      if (baseName.isEmpty || baseName.length > 160) {
        throw const FormatException('Invalid meal name');
      }
      final known = knownMealGrams(this);
      unknownBase = known == null;
      final grams = known ?? 100.0;
      final onlyMissing = changes.every((change) => change.index == null);
      components.add({
        'name': baseName,
        'massG': grams,
        'catalogId': null,
        'preparation': null,
        'assumptions':
            unknownBase && onlyMissing ? <String>[amountUnknownAssumption] : <String>[],
        'nutrients': served!.toJson(),
        'estimatedPer100': served!.scaled(100 / grams).toJson(),
        'piece': null,
        'source': Map<String, dynamic>.from(_savedEntrySource),
      });
    }
    final known = components.length;
    for (final change in changes) {
      final index = change.index;
      if (index == null) {
        if (change.nutrients == null || change.grams <= 0) {
          throw const FormatException('A new food needs grams and nutrients');
        }
        if (components.length >= 20) {
          throw const FormatException('Too many foods');
        }
        final newIndex = components.length;
        components.add(_correctionComponent(change));
        if (change.weighed) weighed.add(newIndex);
        continue;
      }
      if (index < 0 || index >= known) {
        throw const FormatException('Invalid correction index');
      }
      if (unknownBase &&
          index == 0 &&
          change.grams > 0 &&
          change.nutrients == null) {
        throw const FormatException('Unknown amount needs nutrients');
      }
      // A label read after weighing does not undo the scale reading.
      final isWeighed = change.weighed ||
          (weighed.contains(index) &&
              change.grams ==
                  (overrides[index] ??
                      (components[index]['massG'] as num).toDouble()));
      weighed.remove(index);
      if (isWeighed) weighed.add(index);
      if (change.nutrients == null || change.grams == 0) {
        final original = (components[index]['massG'] as num).toDouble();
        if (change.grams == original) {
          overrides.remove(index);
        } else {
          overrides[index] = change.grams;
        }
        inputs.remove(index);
      } else {
        components[index] = _correctionComponent(change);
        overrides.remove(index);
        inputs.remove(index);
        foods.remove(index);
      }
    }
    final totals = _sumComponents(components, const {});
    final nextAnalysis = Map<String, dynamic>.from(
        analysis ?? const <String, dynamic>{});
    if (!usable) {
      nextAnalysis['schemaVersion'] = 1;
      nextAnalysis['mealName'] = baseName;
      nextAnalysis['ambiguities'] = <String>[];
      nextAnalysis['askAddedFat'] = false;
    }
    nextAnalysis['components'] = components;
    nextAnalysis['totals'] = totals.toJson();
    final nextServed =
        _sumComponents(components, overrides, baseline: totals, foods: foods);
    final nextMetadata = Map<String, dynamic>.from(metadata);
    if (!usable) {
      nextMetadata.remove('barcodeLabel');
      nextMetadata.remove('packagedDrink');
    }
    final weighedSorted = weighed.toSet().toList()..sort();
    if (weighedSorted.isEmpty) {
      nextMetadata.remove('weighedComponents');
    } else {
      nextMetadata['weighedComponents'] = weighedSorted;
    }
    final incoming = <String>[];
    for (final value in photos) {
      if (isExtraPhotoName(value) && !incoming.contains(value)) {
        incoming.add(value);
      }
    }
    final combined = <String>{...extraPhotos, ...incoming}.toList();
    if (combined.length > extraPhotoCountLimit) {
      combined.removeRange(extraPhotoCountLimit, combined.length);
    }
    if (combined.isEmpty) {
      nextMetadata.remove('extraPhotos');
    } else {
      nextMetadata['extraPhotos'] = combined;
    }
    return _copy(
      analysis: nextAnalysis,
      served: nextServed,
      metadata: nextMetadata,
      portionOverrides: overrides,
      portionInputs: inputs,
      foodOverrides: foods,
      source: 'food_correction',
      resetConsumption: true,
      analysisPending: false,
      adjustmentHistory: _record('photo_added', at, {
        'changes': [for (final change in changes) change.toJson()],
        'photos': List<String>.of(photos),
      }),
    );
  }

  Tier1Meal edit(String name, Tier1Nutrients nutrients,
      {DateTime? at, Map<String, dynamic>? extraMetadata}) {
    final sameNutrition = _sameNutrients(served, nutrients);
    if (name.trim() == this.name && sameNutrition && extraMetadata == null) {
      return this;
    }
    Map<String, dynamic> nextMetadata;
    if (extraMetadata == null) {
      nextMetadata = sameNutrition
          ? metadata
          : (Map<String, dynamic>.from(metadata)
            ..remove('packagedDrink')
            ..remove('barcodeLabel'));
    } else {
      nextMetadata = Map<String, dynamic>.from(metadata)
        ..remove('packagedDrink')
        ..remove('barcodeLabel')
        ..addAll(extraMetadata);
    }
    if (!sameNutrition) nextMetadata.remove('weighedComponents');
    // Another name may be another food, so the catalog food and its photo go;
    // changed totals no longer belong to the grams.
    final food = nextMetadata['manualFood'];
    if (extraMetadata == null && food is Map) {
      nextMetadata = Map<String, dynamic>.from(nextMetadata);
      if (name.trim() != this.name) {
        nextMetadata.remove('manualFood');
      } else {
        nextMetadata['manualFood'] = Map<String, dynamic>.from(food)
          ..remove('grams');
      }
    }
    return _copy(
        name: name.trim(),
        served: nutrients,
        source: 'manual_correction',
        metadata: nextMetadata,
        resetConsumption: !sameNutrition,
        analysisPending: false,
        portionOverrides: sameNutrition ? portionOverrides : const {},
        portionInputs: sameNutrition ? portionInputs : const {},
        adjustmentHistory: served == null && analysis == null
            ? adjustmentHistory
            : _record(sameNutrition ? 'rename' : 'manual_totals', at,
                {'name': name.trim(), 'served': nutrients.toJson()}));
  }

  /// Saves a hand-picked food whose parts are already listed as analysis
  /// components, such as a slice of bread with toppings.
  Tier1Meal withManualAnalysis({
    required String name,
    required Tier1Nutrients nutrients,
    required Map<String, dynamic> analysis,
    required Map<String, dynamic> metadata,
    DateTime? at,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 160) {
      throw ArgumentError('Invalid meal name');
    }
    final nextMetadata = Map<String, dynamic>.from(this.metadata)
      ..remove('packagedDrink')
      ..remove('barcodeLabel')
      ..addAll(metadata);
    if (!_sameNutrients(served, nutrients)) {
      nextMetadata.remove('weighedComponents');
    }
    return _copy(
        name: trimmed,
        served: nutrients,
        analysis: analysis,
        metadata: nextMetadata,
        source: 'manual_correction',
        resetConsumption: !_sameNutrients(served, nutrients),
        analysisPending: false,
        portionOverrides: const {},
        portionInputs: const {},
        foodOverrides: const {},
        adjustmentHistory: served == null && this.analysis == null
            ? adjustmentHistory
            : _record('manual_totals', at,
                {'name': trimmed, 'served': nutrients.toJson()}));
  }

  Tier1Meal answerPreparation(String answer, {DateTime? at}) {
    if (!hasPendingPreparationQuestion) {
      throw StateError('No active preparation question');
    }
    final value = Map<String, dynamic>.from(analysis!);
    final rawQuestion = value['question'];
    if (rawQuestion is! Map || rawQuestion['answered'] == true) {
      throw StateError('No unanswered question');
    }
    final question = Map<String, dynamic>.from(rawQuestion);
    final options = (question['options'] as List)
        .map((o) => Map<String, dynamic>.from(o as Map));
    final option = options.where((o) => o['id'] == answer).firstOrNull;
    if (option == null) throw ArgumentError('Unsupported preparation answer');
    final components = (value['components'] as List)
        .map((c) => Map<String, dynamic>.from(c as Map))
        .toList();
    if (option['component'] != null) {
      components.add(Map<String, dynamic>.from(option['component'] as Map));
    }
    final oldBaseline = Tier1Nutrients.fromJson(
        Map<String, dynamic>.from(value['totals'] as Map));
    final totals = option['component'] == null
        ? oldBaseline
        : _sumComponents(components, const {});
    final declared = totals.toJson();
    for (final key in _nutrientKeys) {
      if (oldBaseline.toJson()[key] == null) declared[key] = null;
    }
    final baseline = Tier1Nutrients.fromJson(declared);
    value['components'] = components;
    value['totals'] = baseline.toJson();
    value['question'] = {...question, 'answered': true, 'answer': answer};
    value['userPreparationAnswer'] = option['label'];
    return _copy(
        analysis: value,
        served: _sumComponents(components, portionOverrides,
            baseline: baseline, foods: foodOverrides),
        source: foodOverrides.isNotEmpty
            ? 'food_correction'
            : portionOverrides.isEmpty
                ? 'A1'
                : 'portion_correction',
        resetConsumption: true,
        analysisPending: false,
        adjustmentHistory:
            _record('preparation_answer', at, {'answer': answer}));
  }

  Tier1Meal withAnalysis(Map<String, dynamic> value, {DateTime? at}) => _copy(
      name: value['mealName'] as String,
      served: Tier1Nutrients.fromJson(
          Map<String, dynamic>.from(value['totals'] as Map)),
      analysis: value,
      metadata: _metadataWithWeighed(const []),
      completedAttemptId: attempt?.id,
      analysisPending: false,
      source: 'A1',
      resetConsumption: true,
      portionOverrides: const {},
      portionInputs: const {},
      foodOverrides: const {},
      adjustmentHistory: analysis == null && served == null
          ? adjustmentHistory
          : _record('new_estimate', at, {'mealName': value['mealName']}));
  Tier1Meal repeat(String newId, DateTime at, double multiplier) {
    if (!multiplier.isFinite ||
        multiplier <= 0 ||
        multiplier > 10 ||
        served == null) {
      throw ArgumentError('Invalid repeat portion');
    }
    return Tier1Meal(
        id: newId,
        capturedAt: at,
        name: name,
        served: served!.scaled(multiplier),
        source: 'confirmed_repeat',
        repeatOf: id,
        metadata: {
          'portionMultiplier': multiplier,
          'referenceIsWeighed': false
        });
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion':
            portionInputs.isNotEmpty ? 3 : (foodOverrides.isEmpty ? 1 : 2),
        if (portionInputs.isNotEmpty)
          'portionInputs': {
            for (final e in portionInputs.entries)
              e.key.toString(): e.value.toJson()
          },
        'id': id,
        'capturedAt': capturedAt.toIso8601String(),
        'name': name,
        'served': served?.toJson(),
        'photoPath': photoPath,
        'metadata': metadata,
        'analysis': analysis,
        if (analysisPending) 'analysisPending': true,
        if (completedAttemptId != null) 'completedAttemptId': completedAttemptId,
        if (attempt != null) 'attempt': attempt!.toJson(),
        'consumedFraction': consumedFraction,
        'consumptionSource': consumptionSource,
        'cloudConsent': cloudConsent,
        'consentVersion': cloudConsent ? 'tier1-v1' : null,
        'source': source,
        'revision': revision,
        'repeatOf': repeatOf,
        if (portionOverrides.isNotEmpty)
          'portionOverrides': {
            for (final e in portionOverrides.entries) e.key.toString(): e.value
          },
        if (foodOverrides.isNotEmpty)
          'foodOverrides': {
            for (final e in foodOverrides.entries) e.key.toString(): e.value
          },
        if (foodOverrides.isNotEmpty)
          'foodOverridesCatalogVersion': foodOverridesCatalogVersion,
        if (adjustmentHistory.isNotEmpty) 'adjustmentHistory': adjustmentHistory
      };
  factory Tier1Meal.fromJson(Map<String, dynamic> value) {
    final version = value['schemaVersion'];
    if (version != 1 && version != 2 && version != 3) {
      throw const FormatException('Unsupported local meal version');
    }
    if (value.containsKey('analysisPending') &&
        value['analysisPending'] is! bool) {
      throw const FormatException('Invalid local analysis state');
    }
    if ((version == 3 &&
            (value['portionInputs'] is! Map ||
                (value['portionInputs'] as Map).isEmpty)) ||
        (version != 3 && value.containsKey('portionInputs'))) {
      throw const FormatException('Invalid saved food quantities');
    }
    if (version == 1 &&
        (value.containsKey('foodOverrides') ||
            value.containsKey('foodOverridesCatalogVersion'))) {
      throw const FormatException(
          'Food selections require local meal version 2');
    }
    if ((version == 2 ||
            (version == 3 &&
                (value.containsKey('foodOverrides') ||
                    value.containsKey('foodOverridesCatalogVersion')))) &&
        (value['foodOverrides'] is! Map ||
            (value['foodOverrides'] as Map).isEmpty ||
            value['foodOverridesCatalogVersion'] != manualFoodCatalogVersion)) {
      throw const FormatException('Invalid saved food catalog; data retained');
    }
    final result = Tier1Meal(
        id: value['id'] as String,
        capturedAt: DateTime.parse(value['capturedAt'] as String),
        name: value['name'] as String,
        served: value['served'] == null
            ? null
            : Tier1Nutrients.fromJson(
                Map<String, dynamic>.from(value['served'] as Map)),
        photoPath: value['photoPath'] as String?,
        metadata: Map<String, dynamic>.from(value['metadata'] as Map),
        analysis: value['analysis'] == null
            ? null
            : Map<String, dynamic>.from(value['analysis'] as Map),
        analysisPending: value['analysisPending'] == true,
        completedAttemptId: value['completedAttemptId'] as String?,
        attempt: value['attempt'] == null
            ? null
            : PhotoAttempt.fromJson(value['attempt'] as Map<String, dynamic>),
        consumedFraction: (value['consumedFraction'] as num?)?.toDouble(),
        cloudConsent: value['cloudConsent'] == true &&
            value['consentVersion'] == 'tier1-v1',
        source: value['source'] as String,
        revision: value['revision'] as int,
        repeatOf: value['repeatOf'] as String?,
        portionInputs: {
          for (final e in (value['portionInputs'] as Map? ?? {}).entries)
            _portionIndex(e.key):
                PortionInput.fromJson(Map<String, dynamic>.from(e.value as Map))
        },
        portionOverrides: {
          for (final e in (value['portionOverrides'] as Map? ?? {}).entries)
            _portionIndex(e.key): (e.value as num).toDouble()
        },
        foodOverrides: {
          for (final e in (value['foodOverrides'] as Map? ?? {}).entries)
            _portionIndex(e.key): _foodId(e.value)
        },
        foodOverridesCatalogVersion:
            value['foodOverridesCatalogVersion'] as String?,
        adjustmentHistory: (value['adjustmentHistory'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    if (result.metadata.containsKey('packagedDrink')) {
      final drink = result.packagedDrink!;
      if (result.photoPath != null ||
          result.analysis != null ||
          !_sameNutrients(result.served, drink.total, approximate: true)) {
        throw const FormatException(
            'Invalid packaged drink totals; data retained');
      }
    }
    if (result.metadata.containsKey('barcodeLabel')) {
      try {
        final label = result.metadata['barcodeLabel'] as Map;
        final product = BarcodeProduct.fromJson(label['product']);
        final quantity = BarcodeQuantity.fromJson(label['quantity']);
        // A photo may carry its barcode's label (`withBarcodeLabel`).
        if (result.analysis != null ||
            !_sameNutrients(result.served, product.scale(quantity),
                approximate: true)) {
          throw const FormatException();
        }
      } catch (_) {
        throw const FormatException('Invalid barcode label; data retained');
      }
    }
    return result;
  }
  static String _foodId(dynamic value) {
    if (value is! String || manualFood(value) == null) {
      throw const FormatException('Invalid saved food record; data retained');
    }
    return value;
  }

  static int _portionIndex(dynamic key) {
    if (key is! String) throw const FormatException('Invalid portion index');
    final index = int.tryParse(key);
    if (index == null || index.toString() != key) {
      throw const FormatException('Invalid portion index');
    }
    return index;
  }
}
