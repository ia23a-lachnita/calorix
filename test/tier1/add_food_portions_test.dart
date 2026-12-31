import 'dart:io';

import 'package:calorix/features/tier1/food_amount.dart';
import 'package:calorix/features/tier1/food_picture_grid.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/manual_nutrient_catalog.dart';
import 'package:calorix/features/tier1/meal_enrichment.dart';
import 'package:calorix/features/tier1/meal_photo.dart';
import 'package:calorix/features/tier1/swiss_food_photos.dart';
import 'package:calorix/features/tier1/swiss_foods.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../scan/support/fake_camera_service.dart';

class _MemoryStore extends Tier1MealStore {
  _MemoryStore() : super(Directory('.'));
  final List<Tier1Meal> records = [];
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
  @override
  Future<void> save(Tier1Meal meal) async {
    final index = records.indexWhere((m) => m.id == meal.id);
    final saved =
        meal.withRevision(index < 0 ? 1 : records[index].revision + 1);
    if (index < 0) {
      records.add(saved);
    } else {
      records[index] = saved;
    }
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal meal, int expected) async {
    final old = records.where((m) => m.id == meal.id).firstOrNull;
    if (old == null || old.revision != expected) return false;
    await save(meal);
    return true;
  }
}

class _FailingBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      throw FlutterError('Missing asset: $key');
}

String gramsText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('food-amount-input')))
    .controller!
    .text;

bool chipSelected(WidgetTester tester, String label) => tester
    .widget<ChoiceChip>(find.byKey(ValueKey('food-amount-chip-$label')))
    .selected;

Future<void> openAddFood(WidgetTester tester, Tier1MealStore store,
    {AssetBundle? bundle}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(Tier1App(
    store: store,
    camera: FakeCameraService(),
    swissFoodsBundle: bundle,
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Manual entry'));
  await tester.pumpAndSettle();
  expect(find.text('Add food'), findsOneWidget);
}

Future<void> pickFood(WidgetTester tester, String query, String title) async {
  await tester.enterText(
      find.byKey(const ValueKey('manual-food-search')), query);
  await tester.pumpAndSettle();
  final tile = find.text(title);
  if (tile.hitTestable().evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      tile,
      100,
      scrollable: find.descendant(
          of: find.byType(FoodPictureGrid), matching: find.byType(Scrollable)),
    );
    await tester.pumpAndSettle();
  }
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> addToppingByTile(WidgetTester tester, String id) async {
  final tile = find.byKey(ValueKey('topping-tile-$id'));
  if (tile.evaluate().isEmpty) {
    final horizontal = find.descendant(
      of: find.byWidgetPredicate((widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(tile, 80, scrollable: horizontal);
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await loadSwissFoodCatalog(force: true);
  });

  testWidgets('portion table chips default to the starred portion with a count stepper',
      (tester) async {
    final bread = currentAddFoodCatalog().byId['ch:829']!;
    double? addedGrams;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FoodAmountStep(
          food: bread,
          toppings: const [],
          onAdd: (_, grams) => addedGrams = grams,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 1 slice = 45 g is the starred portion.
    expect(gramsText(tester), '45');
    expect(chipSelected(tester, '1 thin slice'), isFalse);
    expect(chipSelected(tester, '1 slice'), isTrue);
    expect(chipSelected(tester, '1 thick slice'), isFalse);
    expect(find.text('1 ×'), findsOneWidget);
    expect(find.text('105 kcal'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-plus')));
    await tester.pump();
    expect(gramsText(tester), '90');
    expect(find.text('2 ×'), findsOneWidget);
    expect(find.text('211 kcal'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-minus')));
    await tester.pump();
    expect(gramsText(tester), '45');
    expect(find.text('1 ×'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-plus')));
    await tester.pump();
    expect(find.text('2 ×'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '100');
    await tester.pump();
    expect(find.text('1 ×'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-chip-1 thin slice')));
    await tester.pump();
    expect(gramsText(tester), '30');
    expect(chipSelected(tester, '1 thin slice'), isTrue);
    expect(find.text('70 kcal'), findsOneWidget);

    // Typing grams unselects the portion chip and stops the stepper.
    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '50');
    await tester.pump();
    expect(
      tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).every(
            (chip) => !chip.selected,
          ),
      isTrue,
    );
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('food-amount-plus')))
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const ValueKey('food-amount-chip-1 thick slice')));
    await tester.pump();
    expect(gramsText(tester), '65');
    expect(find.text('152 kcal'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pump();
    expect(addedGrams, 65);
  });

  testWidgets('the stepper stops before the largest allowed amount',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FoodAmountStep(
          food: currentAddFoodCatalog().byId['ch:1535']!,
          onAdd: (_, __) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    for (var i = 0; i < 15; i++) {
      await tester.tap(find.byKey(const ValueKey('food-amount-plus')));
      await tester.pump();
    }
    // 12 whole pizzas of 400 g; a thirteenth would pass 5000 g.
    expect(find.text('12 ×'), findsOneWidget);
    expect(gramsText(tester), '4800');
  });

  test('a hand-picked food drops food choices of an earlier estimate', () {
    final catalog = currentAddFoodCatalog();
    AddFoodPart part(String id, double grams) =>
        AddFoodPart(food: catalog.byId[id]!, grams: grams);
    Tier1Meal save(Tier1Meal meal, List<AddFoodPart> parts) =>
        meal.withManualAnalysis(
            name: 'Bread',
            nutrients: sumAddFoodParts(parts),
            analysis: buildAddFoodAnalysis(mealName: 'Bread', parts: parts),
            metadata: const {});
    final first = save(
        Tier1Meal(id: 'm', name: 'Meal', capturedAt: DateTime(2026, 12, 31)),
        [part('ch:829', 45), part('usda:173410', 10), part('ch:691', 20)]);
    final changed =
        first.correctFood(2, manualFoods.first.id, at: DateTime(2026, 12, 31));
    final again = save(changed, [part('ch:829', 45), part('ch:691', 20)]);
    expect(again.foodOverrides, isEmpty);
    expect(again.componentName(1), 'Ham');
  });

  testWidgets('German and umlaut searches work in the Add food picker',
      (tester) async {
    await openAddFood(tester, _MemoryStore());

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'Ruchbrot');
    await tester.pumpAndSettle();
    expect(find.text('Dark bread (Ruchbrot)'), findsOneWidget);
    expect(find.text('1 slice · 105 kcal'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'Gipfeli');
    await tester.pumpAndSettle();
    expect(find.text('Croissant (Gipfeli)'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'Döner');
    await tester.pumpAndSettle();
    expect(find.text('Kebab in bread'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'Apfel');
    await tester.pumpAndSettle();
    expect(find.text('Apple'), findsOneWidget);
    expect(
      tester.widget<AddFoodPictureTile>(find.byType(AddFoodPictureTile).first).food.id,
      'usda:171688',
    );

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'nichtvorhanden');
    await tester.pumpAndSettle();
    expect(find.text('No matching foods'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('add-food-group-Bread')), findsOneWidget);
    expect(find.text('Dark bread (Ruchbrot)'), findsOneWidget);
  });

  testWidgets(
      'bread with butter and ham saves one meal with three parts and the right sum',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'Ruchbrot', 'Dark bread (Ruchbrot)');

    // Bread count 2: toppings are still counted per portion, not doubled.
    await tester.tap(find.byKey(const ValueKey('food-amount-plus')));
    await tester.pump();
    expect(gramsText(tester), '90');

    await addToppingByTile(tester, 'usda:173410');
    await addToppingByTile(tester, 'ch:691');

    expect(find.byKey(const ValueKey('topping-row-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('topping-row-1')), findsOneWidget);
    expect(find.text('1 layer · 10 g'), findsOneWidget);
    expect(find.text('1 slice · 20 g'), findsOneWidget);

    final catalog = currentAddFoodCatalog();
    final expected = catalog.byId['ch:829']!.nutrientsForGrams(90).kcal +
        catalog.byId['usda:173410']!.nutrientsForGrams(10).kcal +
        catalog.byId['ch:691']!.nutrientsForGrams(20).kcal;
    expect(find.text('${expected.round()} kcal'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();

    expect(store.records, hasLength(1));
    final saved = store.records.single;
    expect(saved.name, 'Dark bread (Ruchbrot) with butter and ham');
    expect(saved.served!.kcal, closeTo(expected, 1e-6));
    expect(saved.metadata['manualFood'], {
      'id': 'ch:829',
      'grams': 90.0,
      'catalog': 'swiss-fcdb-7.1-v1',
    });

    final analysis = saved.analysis!;
    final components = analysis['components'] as List;
    expect(components, hasLength(3));
    expect([for (final c in components) (c as Map)['name']],
        ['Dark bread (Ruchbrot)', 'Butter', 'Ham']);
    expect([for (final c in components) (c as Map)['massG']], [90.0, 10.0, 20.0]);
    expect((components[0] as Map)['source'], {
      'kind': 'swiss_fcdb',
      'recordId': 'ch:829',
      'sourceUrl': 'https://naehrwertdaten.ch',
      'version': 'swiss-fcdb-7.1-v1',
      'description': 'Brown bread',
    });
    expect((components[1] as Map)['source'], {
      'kind': 'database_match',
      'recordId': 'usda:173410',
      'sourceUrl': manualFood('usda:173410')!.sourceUrl,
      'version': manualFoodCatalogVersion,
      'description': manualFood('usda:173410')!.description,
    });
    expect(saved.canCorrectPortions, isTrue);
    expect(Tier1Meal.fromJson(saved.toJson()).canCorrectPortions, isTrue);
  });

  testWidgets('a ready-made sandwich opens with its parts and saves one meal',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'schinkensandwich ruch', 'Dark bread sandwich with ham');
    // Two usual slices of bread, one layer of butter, two slices of ham.
    expect(gramsText(tester), '90');
    expect(chipSelected(tester, '1 slice'), isTrue);
    expect(find.text('2 ×'), findsOneWidget);
    expect(find.text('1 layer · 10 g'), findsOneWidget);
    expect(find.text('2 slices · 40 g'), findsOneWidget);
    expect(find.text('324 kcal'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    final saved = store.records.single;
    expect(saved.name, 'Dark bread sandwich with ham');
    expect(saved.analysis!['components'], hasLength(3));
    expect(saved.componentPiece(0)?.count, 2);
    expect(saved.metadata['manualFood'], {
      'id': 'mix:dark-ham',
      'grams': 140.0,
      'catalog': 'swiss-fcdb-7.1-v1',
    });
    expect(mealFoodPhoto(saved), same(swissFoodPhotos['mix:dark-ham']));
  });

  testWidgets('a changed sandwich is named after what is on it',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'baguette ham', 'Baguette with ham');
    await tester.ensureVisible(find.byKey(const ValueKey('topping-remove-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('topping-remove-0')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('food-amount-title')))
            .data,
        'Baguette with ham');
    expect(find.byKey(const ValueKey('food-amount-german-name')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    expect(store.records.single.name, 'Baguette with ham');
    expect((store.records.single.metadata['manualFood'] as Map)['id'], 'ch:845');
  });

  testWidgets('a topping can be changed in the portion sheet and removed',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'Ruchbrot', 'Dark bread (Ruchbrot)');
    await addToppingByTile(tester, 'usda:173410');
    await addToppingByTile(tester, 'ch:691');

    await tester.ensureVisible(find.byKey(const ValueKey('topping-portion-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('topping-portion-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('topping-sheet-grams')), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('topping-sheet-grams')), '25');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('topping-sheet-done')));
    await tester.pumpAndSettle();
    expect(find.text('25 g'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('topping-remove-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('topping-remove-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('topping-row-1')), findsNothing);
    expect(find.text('1 slice · 20 g'), findsOneWidget);

    final catalog = currentAddFoodCatalog();
    final expected = catalog.byId['ch:829']!.nutrientsForGrams(45).kcal +
        catalog.byId['ch:691']!.nutrientsForGrams(20).kcal;
    expect(find.text('${expected.round()} kcal'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    final saved = store.records.single;
    expect(saved.name, 'Dark bread (Ruchbrot) with ham');
    expect((saved.analysis!['components'] as List), hasLength(2));
  });

  testWidgets('a Swiss single food is saved, reopened and shows its picture',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'Ruchbrot', 'Dark bread (Ruchbrot)');
    expect(gramsText(tester), '45');
    await tester.ensureVisible(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();

    final saved = store.records.single;
    expect(saved.name, 'Dark bread (Ruchbrot)');
    expect(saved.served!.kcal, closeTo(105.3, 1e-6));
    expect(saved.analysis, isNull);
    expect(saved.metadata['manualFood'], {
      'id': 'ch:829',
      'grams': 45.0,
      'catalog': 'swiss-fcdb-7.1-v1',
    });
    // Older readers ignore the unknown Swiss id instead of crashing.
    expect(savedManualFood(saved.metadata), isNull);
    final photo = swissFoodPhotos['ch:829']!;
    expect(savedFoodPhoto(saved.metadata), same(photo));
    expect(mealFoodPhoto(saved), same(photo));
    expect(savedFoodPhoto(const {'manualFood': {'id': 'ch:missing'}}), isNull);
    expect(knownMealGrams(saved), 45);
    expect(Tier1Meal.fromJson(saved.toJson()).metadata['manualFood'],
        saved.metadata['manualFood']);

    // Today shows the name and the food picture.
    expect(find.text('Dark bread (Ruchbrot)'), findsWidgets);
    final todayThumb = tester.widget<MealThumb>(find.byType(MealThumb).first);
    expect(todayThumb.photoPath, isNull);
    expect(todayThumb.foodPhoto, same(photo));

    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('Dark bread (Ruchbrot)'), findsWidgets);
    expect(
      tester.widget<MealThumb>(find.byType(MealThumb).first).foodPhoto,
      same(photo),
    );

    // A fresh app reading the saved record shows it again.
    final reopened = Tier1Meal.fromJson(saved.toJson());
    final reopenedStore = _MemoryStore()
      ..records.add(reopened.withRevision(saved.revision));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
        Tier1App(store: reopenedStore, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-item-today')));
    await tester.pumpAndSettle();
    expect(find.text('Dark bread (Ruchbrot)'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('Swiss single food metadata survives the real store', () async {
    final root = await Directory.systemTemp.createTemp('swiss-store-');
    addTearDown(() => root.delete(recursive: true));
    final at = DateTime.utc(2026, 12, 31, 9);
    final meal = Tier1Meal(
      id: 'manual-swiss',
      capturedAt: at,
      name: 'Dark bread (Ruchbrot)',
      served: Tier1Nutrients(kcal: 105.3, proteinG: 4.275),
      source: 'manual_correction',
      metadata: const {
        'manualFood': {
          'id': 'ch:829',
          'grams': 45.0,
          'catalog': 'swiss-fcdb-7.1-v1',
        }
      },
    );
    await Tier1MealStore(root).save(meal);
    final reopened = (await Tier1MealStore(root).load()).single;
    expect(reopened.metadata['manualFood'], meal.metadata['manualFood']);
    expect(knownMealGrams(reopened), 45);
    expect(mealFoodPhoto(reopened), same(swissFoodPhotos['ch:829']));
    expect(savedManualFood(reopened.metadata), isNull);
    expect(reopened.served!.kcal, closeTo(105.3, 1e-6));
  });

  testWidgets('a failed asset load keeps the 73 built-in foods',
      (tester) async {
    resetSwissFoodCatalogForTests();
    final failed =
        await loadSwissFoodCatalog(bundle: _FailingBundle(), force: true);
    expect(failed, isNull);
    expect(manualFoods, hasLength(73));
    expect(currentAddFoodCatalog().all, hasLength(73));
    expect(searchAddFoods('ruchbrot'), isEmpty);
    expect(searchAddFoods('white rice').first.id, 'usda:168878');

    final store = _MemoryStore();
    await openAddFood(tester, store, bundle: _FailingBundle());
    expect(find.text('White rice'), findsOneWidget);
    expect(find.textContaining('Ruchbrot'), findsNothing);

    await pickFood(tester, 'white rice', 'White rice');
    expect(gramsText(tester), '100');
    expect(find.text('130 kcal'), findsOneWidget);
    expect(find.text('50 g'), findsOneWidget);
    expect(find.text('200 g'), findsOneWidget);
  });
}

