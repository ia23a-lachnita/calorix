import 'dart:io';
import 'package:calorix/features/tier1/food_picture_grid.dart';
import 'dart:convert';

import 'package:calorix/features/tier1/food_amount.dart';
import 'package:calorix/features/tier1/food_photos.dart';
import 'package:calorix/features/tier1/manual_nutrient_catalog.dart';
import 'package:calorix/features/tier1/swiss_food_photos.dart';
import 'package:calorix/features/tier1/swiss_foods.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _syntheticCatalog({
  Object? protein,
  Object? carbs,
  Object? fat,
  String version = swissFoodCatalogVersion,
}) =>
    jsonEncode({
      'version': version,
      'source': {
        'name': swissFoodCatalogName,
        'version': swissFoodCatalogSourceVersion,
        'url': swissFoodCatalogUrl,
        'sha256': {
          'en': 'a' * 64,
          'de': 'b' * 64,
        },
      },
      'records': [
        {
          'id': 'ch:101',
          'en': 'Test bread',
          'de': 'Testbrot',
          'syn': ['Loaf'],
          'cat': 'Bread',
          'kcal': 250,
          'p': protein,
          'c': carbs,
          'f': fat,
        },
      ],
      'portions': [],
      'mixes': [],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SwissFoodCatalog catalog;
  late AddFoodCatalog foods;

  setUpAll(() async {
    final loaded = await loadSwissFoodCatalog(force: true);
    expect(loaded, isNotNull);
    catalog = loaded!;
    foods = buildAddFoodCatalog(catalog: catalog);
  });

  test('asset loads with the version, count and source hashes', () {
    expect(catalog.version, 'swiss-fcdb-7.1-v1');
    expect(catalog.sourceName, 'Swiss Food Composition Database');
    expect(catalog.sourceVersion, '7.1');
    expect(catalog.sourceUrl, 'https://naehrwertdaten.ch');
    expect(catalog.records, hasLength(1216));
    expect(catalog.portionRows, hasLength(255));
    expect(
        catalog.sha256En,
        '323bae2eecd639d2c3b3bf3797d30b1426ccb0253fb62810f522778b38089196');
    expect(
        catalog.sha256De,
        'f4bb854944ef811f9b8463984389f8121e73278c4fd24fc3e8d16336cb711270');
    // Records stay in numeric id order.
    var previous = 0;
    for (final record in catalog.records) {
      final number = int.parse(record.id.substring(3));
      expect(number, greaterThan(previous));
      previous = number;
    }
  });

  test('every portion row is valid and hides its listed ids', () {
    final hidden = <String>{};
    final seen = <String>{};
    for (final row in catalog.portionRows) {
      expect(seen.add(row.id), isTrue, reason: row.id);
      expect(row.en.trim(), isNotEmpty);
      expect(row.de.trim(), isNotEmpty);
      expect(row.portions, isNotEmpty, reason: row.id);
      expect(row.first, inInclusiveRange(0, row.portions.length - 1));
      for (final portion in row.portions) {
        expect(portion.label.trim(), isNotEmpty);
        expect(portion.grams, greaterThan(0));
      }
      expect(['', 'bread', 'topping'], contains(row.role));
      expect(addFoodGroupOrder, contains(row.group));
      if (row.id.startsWith('usda:')) {
        expect(manualFood(row.id), isNotNull, reason: row.id);
      } else {
        expect(catalog.recordsById.containsKey(row.id), isTrue, reason: row.id);
      }
      for (final id in row.hides) {
        expect(catalog.recordsById.containsKey(id), isTrue, reason: id);
        hidden.add(id);
      }
    }
    // Dark bread is the first row; the file order is preserved.
    expect(catalog.portionRows.first.id, 'ch:829');
    expect(catalog.portionRows.last.id, 'usda:171413');
    expect(hidden, contains('ch:821'));
    expect(hidden, contains('ch:49'));
    expect(foods.all.where((food) => hidden.contains(food.id)), isEmpty);
    final emptyIds =
        foods.emptySearchGroups.expand((group) => group.foods).map((f) => f.id);
    expect(emptyIds.where(hidden.contains), isEmpty);
    expect(searchAddFoods('', catalog: catalog).where((f) => hidden.contains(f.id)),
        isEmpty);
  });

  test('the empty search groups built-ins and portion foods in order', () {
    expect(foods.emptySearchGroups.map((group) => group.title).toList(), [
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
    ]);
    // All 73 built-in foods remain available on an empty search.
    final ids = foods.emptySearchGroups
        .expand((group) => group.foods)
        .map((food) => food.id)
        .toSet();
    for (final record in manualFoods) {
      expect(ids, contains(record.id), reason: record.id);
    }
    // The whole Swiss database is not in the empty search.
    expect(ids.contains('ch:1'), isFalse);
  });

  test('searches match English, German, umlauts and built-in names', () {
    List<String> ids(String query) =>
        searchAddFoods(query, catalog: catalog).map((food) => food.id).toList();

    expect(ids('ruchbrot').first, 'ch:829');
    expect(ids('dark bread').first, 'ch:829');
    expect(ids('kebab').first, 'mix:kebab');
    expect(ids('döner').first, 'mix:kebab');
    expect(ids('käsebrot').first, 'mix:cheese');
    expect(ids('schinkensandwich').first, 'mix:baguette-ham');
    expect(ids('nutella'), contains('mix:nutella'));
    expect(ids('nutella').first, 'ch:703');
    expect(ids('aelplermagronen').first, 'ch:1478');
    expect(ids('älplermagronen').first, 'ch:1478');
    expect(ids('alplermagronen').first, 'ch:1478');
    expect(ids('schinken'), contains('ch:691'));
    expect(ids('pommes').first, 'ch:10449');
    expect(ids('gipfeli').first, 'ch:10406');
    expect(ids('gruyere').first, 'ch:530');
    expect(ids('gruyère').first, 'ch:530');
    // Every word must match.
    expect(ids('ruchbrot nonexistentword'), isEmpty);
  });

  test('combinations add up their parts and replace salad-heavy entries', () {
    expect(catalog.mixes, hasLength(31));
    for (final mix in catalog.mixes) {
      final food = foods.byId[mix.id]!;
      final portion = food.defaultPortion!;
      final kcal = food.mix
          .fold<double>(0, (sum, part) => sum + part.nutrients.kcal);
      expect(food.nutrientsForGrams(portion.grams).kcal, closeTo(kcal, 1e-6),
          reason: mix.id);
      expect(food.mix.first.food.isBread, isTrue, reason: mix.id);
      for (final part in food.mix) {
        expect(part.food.portions, isNotEmpty, reason: mix.id);
      }
    }
    expect(addFoodSubtitle(foods.byId['mix:baguette-ham']!),
        '1 sandwich · 432 kcal');
    expect(foods.byId.containsKey('ch:1557'), isFalse);
    expect(foods.byId.containsKey('ch:1572'), isFalse);
  });

  test('meal names read like a sentence and only one German name is shown', () {
    final bread = foods.byId['ch:829']!;
    AddFood food(String id) => foods.byId[id]!;
    expect(addFoodMealName(bread, []), 'Dark bread (Ruchbrot)');
    expect(addFoodMealName(bread, [food('ch:691')]),
        'Dark bread (Ruchbrot) with ham');
    expect(
        addFoodMealName(
            bread, [food('usda:173410'), food('ch:530'), food('usda:170457')]),
        'Dark bread (Ruchbrot) with butter, Gruyère and tomato');
    expect(foods.byId['mix:kebab']!.shownGermanName, 'Kebab');
    expect(foods.toppings.take(5).map((topping) => topping.name),
        ['Butter', 'Ham', 'Emmental', 'Salami', 'Jam']);
  });

  test('every Swiss photo belongs to a food and names creator and licence', () {
    for (final MapEntry(key: id, value: photo) in swissFoodPhotos.entries) {
      expect(foods.byId[id]?.photo, same(photo), reason: id);
      expect(photo.name, foods.byId[id]!.name, reason: id);
      expect(File(photo.asset).existsSync(), isTrue, reason: photo.asset);
      expect(photo.title.trim(), isNotEmpty, reason: id);
      expect(photo.creator.trim(), isNotEmpty, reason: id);
      expect(photo.license, matches(RegExp(r'^(CC0|CC BY \d|Public domain|PD)')),
          reason: id);
      expect(photo.licenseUrl, startsWith('https://'), reason: id);
      expect(photo.page, startsWith('https://commons.wikimedia.org/wiki/File:'),
          reason: id);
    }
  });

  test('apfel returns the built-in apple with its picture first', () {
    final results = searchAddFoods('apfel', catalog: catalog);
    expect(results.first.id, 'usda:171688');
    expect(results.first.name, 'Apple');
    expect(results.first.photo?.asset, foodPhotos['usda:171688']!.asset);
    expect(results.first.isSwiss, isFalse);
  });

  test('built-in foods gain German names and portions from usda rows', () {
    final bread = foods.byId['usda:172688']!;
    expect(bread.germanName, 'Vollkornbrot');
    expect(bread.defaultPortion?.label, '1 slice');
    expect(bread.defaultPortion?.grams, 45);
    expect(bread.inPortionTable, isTrue);
    final butter = foods.byId['usda:173410']!;
    expect(butter.name, 'Butter');
    expect(butter.germanName, 'Butter');
    expect(butter.isTopping, isTrue);
    expect(butter.defaultPortion?.grams, 10);
    final darkBread = foods.byId['ch:829']!;
    expect(darkBread.isBread, isTrue);
    expect(darkBread.photo?.asset, 'assets/images/foods/ch_829.jpg');
    expect(addFoodSubtitle(darkBread), '1 slice · 105 kcal');
    expect(addFoodSubtitle(foods.byId['ch:14'] ?? darkBread),
        isNotEmpty);
  });

  test('missing macros stay null, never zero', () async {
    final parsed =
        parseSwissFoodCatalog(_syntheticCatalog(protein: null, carbs: null, fat: null));
    final record = parsed.records.single;
    expect(record.kcal, 250);
    expect(record.proteinG, isNull);
    expect(record.carbsG, isNull);
    expect(record.fatG, isNull);
    final built = buildAddFoodCatalog(catalog: parsed);
    final food = built.byId['ch:101']!;
    expect(food.per100['kcal'], 250);
    expect(food.per100['proteinG'], isNull);
    expect(food.per100['carbsG'], isNull);
    expect(food.per100['fatG'], isNull);
    final nutrients = food.nutrientsForGrams(100);
    expect(nutrients.kcal, 250);
    expect(nutrients.proteinG, isNull);
    expect(nutrients.carbsG, isNull);
    expect(nutrients.fatG, isNull);
  });

  testWidgets('unknown macros show as a dash on the amount step',
      (tester) async {
    final parsed =
        parseSwissFoodCatalog(_syntheticCatalog(protein: null, carbs: null, fat: null));
    final food = buildAddFoodCatalog(catalog: parsed).byId['ch:101']!;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FoodAmountStep(food: food, toppings: const [], onAdd: (_, __) {}),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('250 kcal'), findsOneWidget);
    expect(find.text('Protein —'), findsOneWidget);
    expect(find.text('Carbs —'), findsOneWidget);
    expect(find.text('Fat —'), findsOneWidget);
  });

  test('malformed catalog is rejected', () {
    expect(() => parseSwissFoodCatalog(_syntheticCatalog(version: 'old')),
        throwsFormatException);
    expect(
        () => parseSwissFoodCatalog(
            _syntheticCatalog(protein: -1)),
        throwsFormatException);
    expect(() => parseSwissFoodCatalog('not json'), throwsFormatException);
  });

  test('portion labels count in proper words', () {
    String? words(String label, [int count = 1]) {
      final piece = pieceForPortion(label, count);
      return piece == null ? null : '${piece.count} ${piece.one}/${piece.many}';
    }

    expect(words('1 slice', 2), '2 slice/slices');
    expect(words('2 slices', 2), '2 slice/slices');
    expect(words('5 cherry tomatoes', 5), '5 cherry tomato/cherry tomatoes');
    expect(words('1 tomato'), '1 tomato/tomatoes');
    expect(words('1 sandwich'), '1 sandwich/sandwiches');
    expect(words('1 glass'), '1 glass/glasses');
    expect(words('1 espresso'), '1 espresso/espressos');
    for (final label in ['1 small', '1 large', '1/2 kebab', 'thin layer']) {
      expect(words(label), isNull, reason: label);
    }
  });

  test('icons follow the group, not parts of other words', () {
    final foods = {for (final food in searchAddFoods('')) food.name: food};
    expect(addFoodIconFor(foods['Pork bratwurst']!), Icons.lunch_dining);
    expect(addFoodIconFor(foods['Red wine']!), Icons.local_cafe);
  });
}
