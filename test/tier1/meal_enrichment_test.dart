import 'package:flutter_test/flutter_test.dart';

import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/manual_nutrient_catalog.dart';
import 'package:calorix/features/tier1/meal_enrichment.dart';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:calorix/features/tier1/packaged_drink.dart';
import 'package:calorix/features/tier1/portion_input.dart';

import 'support/portion_fixtures.dart';

MealChange change({
  int? index,
  String name = 'Food',
  double grams = 0,
  Tier1Nutrients? nutrients,
  ComponentPiece? piece,
  bool weighed = false,
  String reason = '',
}) =>
    MealChange(
        index: index,
        name: name,
        grams: grams,
        nutrients: nutrients,
        piece: piece,
        weighed: weighed,
        reason: reason);

Tier1Meal manualMeal(String id,
        {String name = 'Lunch',
        double kcal = 300,
        Map<String, dynamic> metadata = const {}}) =>
    Tier1Meal(
        id: id,
        capturedAt: portionDate,
        name: name,
        served: Tier1Nutrients(kcal: kcal, proteinG: 20, carbsG: 30, fatG: 10),
        metadata: metadata,
        source: 'manual');

BarcodeProduct _barcodeProduct() => BarcodeProduct(
    name: 'Yogurt',
    code: '4006381333931',
    basis: BarcodeNutritionBasis(
        quantity: const BarcodeQuantity(amount: 100, unit: BarcodeUnit.g),
        nutrients: Tier1Nutrients(kcal: 60, proteinG: 4, carbsG: 5, fatG: 2),
        labelSource: 'packaging'));

void main() {
  group('strict parsing', () {
    test('parses a platform-style response with all change fields', () {
      final raw = <Object?, Object?>{
        'changes': <Object?>[
          <Object?, Object?>{
            'index': 0,
            'name': 'Apple',
            'grams': 90,
            'nutrients': <Object?, Object?>{
              'kcal': 45,
              'proteinG': null,
              'carbsG': 11,
              'fatG': 0.1
            },
            'piece': null,
            'weighed': true,
            'reason': 'from the label',
          },
          <Object?, Object?>{
            'index': null,
            'name': 'Olive oil',
            'grams': 10,
            'nutrients': <Object?, Object?>{
              'kcal': 88.4,
              'proteinG': 0,
              'carbsG': 0,
              'fatG': 10
            },
            'piece': <Object?, Object?>{
              'one': 'tsp',
              'many': 'tsp',
              'count': 2
            },
            'weighed': false,
            'reason': '',
          },
        ],
        'note': 'from the label',
      };
      final parsed = MealCorrection.fromJson(raw);
      expect(parsed.note, 'from the label');
      expect(parsed.changes, hasLength(2));
      final first = parsed.changes[0];
      expect(first.index, 0);
      expect(first.name, 'Apple');
      expect(first.grams, 90);
      expect(first.nutrients!.kcal, 45);
      expect(first.nutrients!.proteinG, isNull);
      expect(first.nutrients!.carbsG, 11);
      expect(first.piece, isNull);
      expect(first.weighed, isTrue);
      expect(first.reason, 'from the label');
      final second = parsed.changes[1];
      expect(second.index, isNull);
      expect(second.piece, (one: 'tsp', many: 'tsp', count: 2));
      expect(parseMealChanges(raw), hasLength(2));
      expect(MealChange.fromJson((raw['changes'] as List)[0]).toJson(),
          first.toJson());
    });

    test('rejects anything outside the contract', () {
      Map<String, dynamic> valid() => <String, dynamic>{
            'index': 0,
            'name': 'Apple',
            'grams': 90,
            'nutrients': null,
            'piece': null,
            'weighed': false,
            'reason': '',
          };
      final invalid = <Object?>[
        null,
        'text',
        {...valid(), 'extra': true},
        valid()..remove('reason'),
        {...valid(), 'index': 1.5},
        {...valid(), 'index': -1},
        {...valid(), 'index': 20},
        {...valid(), 'name': ''},
        {...valid(), 'name': 'x' * 161},
        {...valid(), 'grams': -1},
        {...valid(), 'grams': double.nan},
        {...valid(), 'grams': '10'},
        {...valid(), 'nutrients': {'kcal': -1}},
        {...valid(), 'nutrients': {'proteinG': 1}},
        {...valid(), 'nutrients': {'kcal': 1, 'fibreG': 2}},
        {...valid(), 'nutrients': {'kcal': '1'}},
        {...valid(), 'piece': {'one': 'slice', 'many': 'slices'}},
        {...valid(), 'piece': {'one': '', 'many': 'slices', 'count': 1}},
        {...valid(), 'piece': {'one': 'slice', 'many': 'slices', 'count': 0}},
        {...valid(), 'weighed': 'yes'},
        {...valid(), 'reason': 'x' * 161},
        {...valid(), 'index': null, 'grams': 0, 'nutrients': {'kcal': 1}},
        {...valid(), 'index': null, 'nutrients': null},
      ];
      for (final value in invalid) {
        expect(() => MealChange.fromJson(value), throwsFormatException,
            reason: value.toString());
      }
      const validResponse = {
        'changes': <Object?>[],
        'note': ''
      };
      expect(() => MealCorrection.fromJson({'changes': [], 'note': ''}),
          returnsNormally);
      expect(() => MealCorrection.fromJson(validResponse), returnsNormally);
      expect(
          () => MealCorrection.fromJson({'changes': [], 'note': ''}),
          returnsNormally);
      final responseInvalid = <Object?>[
        {'changes': []},
        {'changes': [], 'note': '', 'extra': 1},
        {'changes': 'no', 'note': ''},
        {'changes': [], 'note': 'x' * 201},
        {
          'changes': [
            {...valid(), 'index': 1},
            {...valid(), 'index': 1}
          ],
          'note': ''
        },
        {
          'changes': [for (var i = 0; i < 21; i++) valid()],
          'note': ''
        },
      ];
      for (final value in responseInvalid) {
        expect(() => MealCorrection.fromJson(value), throwsFormatException,
            reason: value.toString());
      }
    });
  });

  group('request components', () {
    test('estimate meals list effective names, grams and kcal', () {
      final meal = portionMeal();
      expect(enrichmentComponents(meal), [
        {'index': 0, 'name': 'Apple', 'grams': 160.0, 'kcal': 80.0},
        {'index': 1, 'name': 'Almonds', 'grams': 55.0, 'kcal': 330.0},
        {
          'index': 2,
          'name': 'Cauliflower',
          'grams': 70.0,
          'kcal': 17.5
        }
      ]);
      final record = manualFoods.first;
      final overridden =
          meal.correctFood(0, record.id, at: portionDate);
      expect(enrichmentComponents(overridden).first['name'], record.description);
      expect(enrichmentComponents(overridden).first['grams'], 160.0);
    });

    test('meals without an estimate use one component and known grams', () {
      final record = manualFoods.first;
      final manual = manualMeal('manual', metadata: {
        manualFoodMetadataKey: manualFoodMetadata(record, 150)
      });
      expect(enrichmentComponents(manual), [
        {'index': 0, 'name': 'Lunch', 'grams': 150.0, 'kcal': 300.0}
      ]);
      final barcode = manualMeal('barcode', metadata: {
        'barcodeLabel': {
          'product': _barcodeProduct().toJson(),
          'quantity':
              const BarcodeQuantity(amount: 200, unit: BarcodeUnit.ml).toJson()
        }
      });
      expect(enrichmentComponents(barcode).single['grams'], 200.0);
      final drink = manualMeal('drink', metadata: {
        'packagedDrink': PackagedDrink(
                volumeMl: 330,
                per100Ml: Tier1Nutrients(kcal: 42))
            .toJson()
      });
      expect(enrichmentComponents(drink).single['grams'], 330.0);
      final unknown = manualMeal('unknown');
      expect(enrichmentComponents(unknown).single['grams'], isNull);
    });

    test('builds the photo correction request shape', () {
      final meal = portionMeal();
      final request = buildPhotoCorrectionRequest(meal,
          instruction: '  from the label  ',
          photos: ['one.jpg', 'two.jpg'],
          mealPhoto: 'original.jpg');
      expect(request['consent'], 'tier1-photo-correction-v1');
      expect(request['instruction'], 'from the label');
      expect(request['mealName'], 'Portion meal');
      expect(request['photos'], ['one.jpg', 'two.jpg']);
      expect(request['mealPhoto'], 'original.jpg');
      expect((request['components'] as List), hasLength(3));
      expect(request.containsKey('explain'), isFalse);
      expect(
          () => buildPhotoCorrectionRequest(meal,
              instruction: ' ', photos: const []),
          throwsFormatException);
      expect(
          () => buildPhotoCorrectionRequest(meal,
              instruction: '', photos: ['1', '2', '3', '4']),
          throwsFormatException);
      expect(
          () => buildPhotoCorrectionRequest(meal,
              instruction: 'x' * 501, photos: const []),
          throwsFormatException);
      expect(
          buildPhotoCorrectionRequest(meal,
                  instruction: '', photos: ['one.jpg'])
              .containsKey('mealPhoto'),
          isFalse);
    });
  });

  group('enrich', () {
    test('keeps untouched components and another food\'s override identical', () {
      final meal = portionMeal()
          .correctPortion(2, 35, at: portionDate)
          .correctFood(0, manualFoods.first.id, at: portionDate);
      final before = meal.toJson();
      final beforeComponents =
          (before['analysis']['components'] as List).cast<Map>();
      final updated = meal.enrich([
        change(
            index: 1,
            name: 'Almonds',
            grams: 20,
            nutrients: Tier1Nutrients(
                kcal: 120, proteinG: 4, carbsG: 2, fatG: 10),
            reason: 'a smaller handful')
      ], at: portionDate);
      final components = updated.analysis!['components'] as List;
      expect(components, hasLength(3));
      expect(components[0], beforeComponents[0]);
      expect(components[2], beforeComponents[2]);
      expect(updated.foodOverrides[0], manualFoods.first.id);
      expect(updated.portionOverrides[2], 35);
      expect(updated.componentMassG(2), 35);
      expect(updated.componentMassG(1), 20);
      expect(updated.componentMassG(0), 160);
      expect(updated.served!.kcal,
          closeTo(120 + meal.componentKcal(0)! + 17.5 * 35 / 70, .000001));
      expect(updated.source, 'food_correction');
      expect(updated.consumedFraction, isNull);
      final history = updated.adjustmentHistory;
      expect(history, hasLength(meal.adjustmentHistory.length + 1));
      expect(history.last['kind'], 'photo_added');
      expect((history.last['change'] as Map)['changes'], [
        {
          'index': 1,
          'name': 'Almonds',
          'grams': 20.0,
          'nutrients': {
            'kcal': 120.0,
            'proteinG': 4.0,
            'carbsG': 2.0,
            'fatG': 10.0
          },
          'piece': null,
          'weighed': false,
          'reason': 'a smaller handful'
        }
      ]);
      expect((history.last['change'] as Map)['photos'], isEmpty);
    });

    test('replaces a component with matching per-100 nutrients and a correction source',
        () {
      final input = PortionInput(
          unit: 'pieces',
          amount: 80,
          numerator: 1,
          denominator: 1,
          referenceAmount: 1,
          referenceGrams: 1,
          referenceSource: 'user');
      final meal = portionMeal()
          .correctFood(0, manualFoods.first.id, at: portionDate)
          .correctPortion(0, 80, at: portionDate, input: input);
      expect(meal.portionInputs.containsKey(0), isTrue);
      expect(meal.foodOverrides.containsKey(0), isTrue);
      final updated = meal.enrich([
        change(
            index: 0,
            name: 'Apple slices',
            grams: 90,
            nutrients: Tier1Nutrients(
                kcal: 45, proteinG: 0.2, carbsG: 11, fatG: 0.1),
            piece: (one: 'slice', many: 'slices', count: 6),
            weighed: true,
            reason: 'counted slices on the scale')
      ], at: portionDate);
      final component =
          Map<String, dynamic>.from((updated.analysis!['components'] as List)[0] as Map);
      expect(component['name'], 'Apple slices');
      expect(component['massG'], 90.0);
      expect(component['piece'],
          {'one': 'slice', 'many': 'slices', 'count': 6});
      expect(component['nutrients'], {
        'kcal': 45.0,
        'proteinG': 0.2,
        'carbsG': 11.0,
        'fatG': 0.1
      });
      final per100 = component['estimatedPer100'] as Map;
      expect(per100['kcal'], closeTo(50, .000001));
      expect(per100['proteinG'], closeTo(0.2 * 100 / 90, .000001));
      expect(per100['carbsG'], closeTo(11 * 100 / 90, .000001));
      expect(per100['fatG'], closeTo(0.1 * 100 / 90, .000001));
      expect(component['catalogId'], isNull);
      expect(component['source'], {
        'kind': 'correction',
        'recordId': null,
        'sourceUrl': null,
        'version': null,
        'description': null
      });
      expect(component['assumptions'], ['counted slices on the scale']);
      expect(updated.foodOverrides.containsKey(0), isFalse);
      expect(updated.portionOverrides.containsKey(0), isFalse);
      expect(updated.portionInputs.containsKey(0), isFalse);
      expect(updated.isWeighedComponent(0), isTrue);
      expect(updated.componentMassG(0), 90);
    });

    test('grams with null nutrients use the portion path and respect weighed',
        () {
      final meal = portionMeal();
      final original =
          Map<String, dynamic>.from((meal.analysis!['components'] as List)[0] as Map);
      final updated = meal.enrich([
        change(index: 0, name: 'Apple', grams: 70, weighed: true),
        change(index: 1, name: 'Almonds', grams: 0),
      ], at: portionDate);
      expect(updated.componentMassG(0), 70);
      expect(updated.componentMassG(1), 0);
      expect((updated.analysis!['components'] as List)[0], original);
      expect(updated.portionOverrides[0], 70);
      expect(updated.portionOverrides[1], 0);
      expect(updated.isWeighedComponent(0), isTrue);
      expect(updated.isWeighedComponent(1), isFalse);
      expect(updated.served!.kcal, closeTo(80 * 70 / 160 + 17.5, .000001));
      expect(updated.adjustmentHistory.where((e) => e['kind'] == 'portion'),
          isEmpty);
      expect(updated.adjustmentHistory.where((e) => e['kind'] == 'photo_added'),
          hasLength(1));
    });

    test('adds a missing food with the correction shape', () {
      final meal = portionMeal();
      final updated = meal.enrich([
        change(
            index: null,
            name: 'Olive oil',
            grams: 10,
            nutrients: Tier1Nutrients(
                kcal: 88.4, proteinG: 0, carbsG: 0, fatG: 10),
            piece: (one: 'tsp', many: 'tsp', count: 2),
            weighed: false,
            reason: 'label says 10 g oil')
      ], at: portionDate);
      expect((updated.analysis!['components'] as List), hasLength(4));
      final added = Map<String, dynamic>.from(
          (updated.analysis!['components'] as List)[3] as Map);
      expect(added['name'], 'Olive oil');
      expect(added['massG'], 10.0);
      expect(added['nutrients'], {
        'kcal': 88.4,
        'proteinG': 0.0,
        'carbsG': 0.0,
        'fatG': 10.0
      });
      expect(added['estimatedPer100']['kcal'], closeTo(884, .000001));
      expect(added['catalogId'], isNull);
      expect(added['source']['kind'], 'correction');
      expect(added['source']['recordId'], isNull);
      expect(added['assumptions'], ['label says 10 g oil']);
      expect(added['piece'], {'one': 'tsp', 'many': 'tsp', 'count': 2});
      expect(updated.served!.kcal, closeTo(427.50000000000006 + 88.4, .000001));
      expect(updated.isWeighedComponent(3), isFalse);
      expect(updated.analysis!['totals']['kcal'],
          closeTo(427.50000000000006 + 88.4, .000001));
    });

    test('manual meal with known grams keeps manualFood and adds a missing food',
        () {
      final record = manualFoods.first;
      final meal = manualMeal('manual', metadata: {
        manualFoodMetadataKey: manualFoodMetadata(record, 150)
      });
      final updated = meal.enrich([
        change(
            index: null,
            name: 'Olive oil',
            grams: 10,
            nutrients: Tier1Nutrients(
                kcal: 88.4, proteinG: 0, carbsG: 0, fatG: 10),
            reason: 'drizzled')
      ], at: portionDate);
      expect(updated.analysis, isNotNull);
      final components = updated.analysis!['components'] as List;
      expect(components, hasLength(2));
      expect(components[0]['name'], 'Lunch');
      expect(components[0]['massG'], 150.0);
      expect(components[0]['source']['kind'], 'saved_entry');
      expect(components[0]['nutrients'], meal.served!.toJson());
      expect(components[0]['assumptions'], isEmpty);
      expect(updated.metadata[manualFoodMetadataKey],
          manualFoodMetadata(record, 150));
      expect(updated.served!.kcal, closeTo(388.4, .000001));
      expect(updated.canCorrectPortions, isTrue);
    });

    test('barcode and drink meals replace the entry and drop their metadata',
        () {
      final barcode = manualMeal('barcode', metadata: {
        'barcodeLabel': {
          'product': _barcodeProduct().toJson(),
          'quantity':
              const BarcodeQuantity(amount: 200, unit: BarcodeUnit.g).toJson()
        }
      });
      final fromBarcode = barcode.enrich([
        change(
            index: 0,
            name: 'Yogurt',
            grams: 150,
            nutrients: Tier1Nutrients(
                kcal: 90, proteinG: 6, carbsG: 7.5, fatG: 3),
            reason: 'label')
      ], at: portionDate);
      expect(fromBarcode.metadata.containsKey('barcodeLabel'), isFalse);
      expect(fromBarcode.analysis!['components'], hasLength(1));
      expect(fromBarcode.analysis!['components'][0]['massG'], 150.0);
      expect(fromBarcode.served!.kcal, 90);
      expect(Tier1Meal.fromJson(fromBarcode.toJson()).toJson(),
          fromBarcode.toJson());
      final drink = manualMeal('drink', metadata: {
        'packagedDrink': PackagedDrink(
                volumeMl: 330,
                per100Ml: Tier1Nutrients(kcal: 42))
            .toJson()
      });
      final fromDrink = drink.enrich([
        change(
            index: 0,
            name: 'Drink',
            grams: 250,
            nutrients: Tier1Nutrients(
                kcal: 105, proteinG: 0, carbsG: 25, fatG: 0),
            reason: 'screenshot')
      ], at: portionDate);
      expect(fromDrink.metadata.containsKey('packagedDrink'), isFalse);
      expect(fromDrink.served!.kcal, 105);
      expect(Tier1Meal.fromJson(fromDrink.toJson()).toJson(),
          fromDrink.toJson());
    });

    test('unknown grams use a neutral 100 g placeholder only when adding foods',
        () {
      final meal = manualMeal('unknown');
      final updated = meal.enrich([
        change(
            index: null,
            name: 'Olive oil',
            grams: 10,
            nutrients: Tier1Nutrients(
                kcal: 88.4, proteinG: 0, carbsG: 0, fatG: 10),
            reason: 'drizzled')
      ], at: portionDate);
      final components = updated.analysis!['components'] as List;
      expect(components[0]['massG'], 100.0);
      expect(components[0]['assumptions'], ['Amount unknown']);
      expect(components[0]['nutrients'], meal.served!.toJson());
      expect(updated.served!.kcal, closeTo(388.4, .000001));
      expect(updated.canCorrectPortions, isTrue);
      expect(Tier1Meal.fromJson(updated.toJson()).toJson(), updated.toJson());
      final withAmount = meal.enrich([
        change(
            index: 0,
            name: 'Lunch',
            grams: 200,
            nutrients: Tier1Nutrients(
                kcal: 250, proteinG: 15, carbsG: 20, fatG: 8),
            reason: 'on the scale')
      ], at: portionDate);
      expect(withAmount.analysis!['components'][0]['massG'], 200.0);
      expect(withAmount.analysis!['components'][0]['assumptions'], ['on the scale']);
      expect(withAmount.served!.kcal, 250);
      expect(
          () => meal.enrich([
                change(index: 0, name: 'Lunch', grams: 200)
              ], at: portionDate),
          throwsFormatException);
    });

    test('extra photos are sanitized and capped at 12', () {
      final meal = portionMeal().edit('Portion meal', portionMeal().served!,
          extraMetadata: {
            'extraPhotos': ['ok.jpg', 42, '../bad.jpg', '/abs/bad.jpg', 'ok.jpg']
          });
      final updated = meal.enrich([
        change(index: 0, name: 'Apple', grams: 70)
      ], at: portionDate, photos: ['portion-2.jpg']);
      expect(updated.metadata['extraPhotos'], ['ok.jpg', 'portion-2.jpg']);
      expect(updated.extraPhotos, ['ok.jpg', 'portion-2.jpg']);
      final many = portionMeal().enrich([
        change(index: 0, name: 'Apple', grams: 70)
      ], at: portionDate, photos: [
        for (var i = 2; i <= 13; i++) 'portion-$i.jpg'
      ]);
      expect((many.metadata['extraPhotos'] as List), hasLength(12));
    });

    test('two enrichments in a row keep overrides and round-trip each time', () {
      final first = portionMeal().enrich([
        change(index: 0, name: 'Apple', grams: 80)
      ], at: portionDate, photos: ['portion-2.jpg']);
      final firstCopy = Tier1Meal.fromJson(first.toJson());
      expect(firstCopy.toJson(), first.toJson());
      expect(firstCopy.adjustmentHistory.last['kind'], 'photo_added');
      expect(firstCopy.extraPhotos, ['portion-2.jpg']);
      final second = firstCopy.enrich([
        change(
            index: null,
            name: 'Olive oil',
            grams: 5,
            nutrients: Tier1Nutrients(
                kcal: 44.2, proteinG: 0, carbsG: 0, fatG: 5),
            reason: 'oil')
      ], at: portionDate.add(const Duration(minutes: 1)), photos: ['portion-3.jpg']);
      final secondCopy = Tier1Meal.fromJson(second.toJson());
      expect(secondCopy.toJson(), second.toJson());
      expect(secondCopy.adjustmentHistory
              .where((e) => e['kind'] == 'photo_added')
              .length,
          2);
      expect(secondCopy.extraPhotos, ['portion-2.jpg', 'portion-3.jpg']);
      expect(secondCopy.componentMassG(0), 80);
      expect(secondCopy.analysis!['components'], hasLength(4));
      expect(secondCopy.consumedFraction, isNull);
    });

    test('a label read after weighing keeps the scale mark', () {
      final weighed = portionMeal().enrich([
        change(index: 0, name: 'Apple', grams: 132, weighed: true)
      ], at: portionDate);
      final label = Tier1Nutrients(kcal: 70, proteinG: 1, carbsG: 15, fatG: 0);
      final labelled = weighed.enrich([
        change(index: 0, name: 'Apple', grams: 132, nutrients: label)
      ], at: portionDate);
      expect(labelled.isWeighedComponent(0), isTrue);
      final guessed = weighed.enrich([
        change(index: 0, name: 'Apple', grams: 100, nutrients: label)
      ], at: portionDate);
      expect(guessed.isWeighedComponent(0), isFalse);
    });

    test('a food of unknown amount can be set to not eaten', () {
      final meal = Tier1Meal(
          id: 'manual',
          capturedAt: portionDate,
          name: 'Lunch',
          served: Tier1Nutrients(kcal: 300));
      final updated =
          meal.enrich([change(index: 0, name: 'Lunch', grams: 0)], at: portionDate);
      expect(updated.served!.kcal, 0);
      expect(Tier1Meal.fromJson(updated.toJson()).served!.kcal, 0);
    });
  });
}
