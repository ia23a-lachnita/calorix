import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calorix/features/tier1/dashboard_today.dart';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/food_amount.dart';
import 'package:calorix/features/tier1/food_photos.dart';
import 'package:calorix/features/tier1/food_picture_grid.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/manual_nutrient_catalog.dart';
import 'package:calorix/features/tier1/meal_export.dart';
import 'package:calorix/features/tier1/meal_photo.dart';
import 'package:calorix/features/tier1/targets.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

class _SlowStore extends _MemoryStore {
  final gate = Completer<void>();
  int attempts = 0;
  @override
  Future<void> save(Tier1Meal meal) async {
    attempts++;
    await gate.future;
    await super.save(meal);
  }
}

class _FailingStore extends _MemoryStore {
  int attempts = 0;
  @override
  Future<void> save(Tier1Meal meal) async {
    attempts++;
    throw const FileSystemException('full');
  }
}

const riceId = 'usda:168878';
const eggId = 'usda:173424';
final rice = manualFood(riceId)!;
final egg = manualFood(eggId)!;

Future<void> openAddFood(WidgetTester tester, Tier1MealStore store,
    {double textScale = 1}) async {
  await tester.pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
  await tester.pumpAndSettle();
  await tester.tap(
      textScale > 1.2 ? find.byTooltip('Manual entry') : find.text('Manual entry'));
  await tester.pumpAndSettle();
}

Future<void> pickFood(WidgetTester tester, String query, String name) async {
  await tester.enterText(
      find.byKey(const ValueKey('manual-food-search')), query);
  await tester.pumpAndSettle();
  final tile = find.text(name);
  if (tile.hitTestable().evaluate().isEmpty) {
    await tester.scrollUntilVisible(tile, 100,
        scrollable: find.descendant(
            of: find.byType(FoodPictureGrid),
            matching: find.byType(Scrollable)));
    await tester.pumpAndSettle();
  }
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> pumpStep(WidgetTester tester, ManualFoodRecord record,
    {void Function(Tier1Nutrients nutrients, double grams)? onAdd}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: FoodAmountStep(
        record: record,
        onAdd: (nutrients, grams) => onAdd?.call(nutrients, grams),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

String gramsText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('food-amount-input')))
    .controller!
    .text;

bool chipSelected(WidgetTester tester, String label) => tester
    .widget<ChoiceChip>(find.byKey(ValueKey('food-amount-chip-$label')))
    .selected;

bool addEnabled(WidgetTester tester) =>
    tester
        .widget<FilledButton>(find.byKey(const ValueKey('food-amount-add')))
        .onPressed !=
    null;

class _FakeRecoveryCloud implements RecoveryCloud {
  @override
  Future<Map<String, dynamic>> analyze(String photoPath,
          {required bool consent}) =>
      throw StateError('Legacy call');
  @override
  Future<String?> owner({required bool signIn}) async => 'owner';
  @override
  Future<EstimateDispatch> schedule(String attemptId) async =>
      EstimateDispatch.sendNow;
  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
          {String? photoPath, required Future<bool> Function() stillCurrent}) =>
      throw StateError('Not needed for the dialog');
}

void main() {
  test('quick amounts follow food type', () {
    List<String> labels(ManualFoodRecord record) =>
        foodAmountChoices(record).map((choice) => choice.label).toList();
    expect(labels(rice), ['50 g', '100 g', '150 g', '200 g']);
    expect(labels(egg), ['1 piece', '2 pieces', '3 pieces']);
    for (final id in [
      'usda:171413', // Olive oil
      'usda:173410', // Butter
      'usda:172470', // Peanut butter
      'usda:171019', // Italian dressing
      'usda:169055', // Caesar dressing
      'usda:171009', // Mayonnaise
    ]) {
      expect(labels(manualFood(id)!), ['5 g', '10 g', '15 g', '30 g'],
          reason: id);
      expect(initialFoodAmountGrams(manualFood(id)!), 10, reason: id);
    }
    // "boiled" is no oil.
    for (final food in searchManualFoods('boiled')) {
      expect(isSmallAmountFood(food), isFalse, reason: food.id);
    }
  });

  testWidgets(
      '150 g of white rice scales with full precision and rounds on screen',
      (tester) async {
    Tier1Nutrients? captured;
    double? capturedGrams;
    await pumpStep(tester, rice, onAdd: (nutrients, grams) {
      captured = nutrients;
      capturedGrams = grams;
    });

    expect(gramsText(tester), '100');
    expect(chipSelected(tester, '100 g'), isTrue);
    expect(find.text('130 kcal'), findsOneWidget);
    expect(find.text('Protein 3 g'), findsOneWidget);
    expect(find.text('Carbs 28 g'), findsOneWidget);
    expect(find.text('Fat 0 g'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '150');
    await tester.pump();

    expect(find.text('195 kcal'), findsOneWidget);
    expect(find.text('Protein 4 g'), findsOneWidget);
    expect(find.text('Carbs 42 g'), findsOneWidget);
    expect(find.text('Fat 0 g'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pump();

    expect(capturedGrams, 150);
    expect(captured!.kcal, closeTo(195.0, 1e-9));
    expect(captured!.proteinG, closeTo(4.035, 1e-9));
    expect(captured!.carbsG, closeTo(42.255, 1e-9));
    expect(captured!.fatG, closeTo(0.42, 1e-9));
  });

  testWidgets('2 boiled eggs are 100 g', (tester) async {
    Tier1Nutrients? captured;
    double? capturedGrams;
    await pumpStep(tester, egg, onAdd: (nutrients, grams) {
      captured = nutrients;
      capturedGrams = grams;
    });

    expect(gramsText(tester), '50');
    expect(chipSelected(tester, '1 piece'), isTrue);

    await tester.tap(find.byKey(const ValueKey('food-amount-chip-2 pieces')));
    await tester.pump();

    expect(gramsText(tester), '100');
    expect(chipSelected(tester, '2 pieces'), isTrue);
    expect(find.text('155 kcal'), findsOneWidget);
    expect(find.text('Protein 13 g'), findsOneWidget);
    expect(find.text('Carbs 1 g'), findsOneWidget);
    expect(find.text('Fat 11 g'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pump();

    expect(capturedGrams, 100);
    expect(captured!.kcal, closeTo(155.0, 1e-9));
    expect(captured!.proteinG, closeTo(12.58, 1e-9));
    expect(captured!.carbsG, closeTo(1.12, 1e-9));
    expect(captured!.fatG, closeTo(10.61, 1e-9));
  });

  testWidgets('chips fill grams and typing only selects a matching chip',
      (tester) async {
    await pumpStep(tester, rice);

    expect(chipSelected(tester, '100 g'), isTrue);
    await tester.tap(find.byKey(const ValueKey('food-amount-chip-150 g')));
    await tester.pump();
    expect(gramsText(tester), '150');
    expect(chipSelected(tester, '150 g'), isTrue);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '120');
    await tester.pump();
    expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .every((chip) => !chip.selected),
        isTrue);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '50');
    await tester.pump();
    expect(chipSelected(tester, '50 g'), isTrue);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '12,5');
    await tester.pump();
    expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .every((chip) => !chip.selected),
        isTrue);
    expect(find.text('16 kcal'), findsOneWidget);
    expect(find.text('Carbs 4 g'), findsOneWidget);
  });

  testWidgets('invalid amounts disable Add meal and show the limit',
      (tester) async {
    var added = 0;
    await pumpStep(tester, rice, onAdd: (_, __) => added++);
    expect(addEnabled(tester), isTrue);
    expect(find.text('Enter 1 to 5000 g.'), findsNothing);

    for (final invalid in ['0', '', '5001', '0,0']) {
      await tester.enterText(
          find.byKey(const ValueKey('food-amount-input')), invalid);
      await tester.pump();
      expect(addEnabled(tester), isFalse, reason: invalid);
      expect(find.text('Enter 1 to 5000 g.'), findsOneWidget, reason: invalid);
    }
    expect(added, 0);

    for (final valid in ['0,5', '0.25', '5000']) {
      await tester.enterText(
          find.byKey(const ValueKey('food-amount-input')), valid);
      await tester.pump();
      expect(addEnabled(tester), isTrue, reason: valid);
      expect(find.text('Enter 1 to 5000 g.'), findsNothing, reason: valid);
    }
  });

  testWidgets('Add meal saves the short name, full values and metadata',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'white rice', 'White rice');

    expect(find.text('Add meal'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Meal name'), findsNothing);
    expect(find.textContaining('Values are for 100 g'), findsNothing);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '150');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();

    final saved = store.records.single;
    expect(saved.name, 'White rice');
    expect(saved.source, 'manual_correction');
    expect(saved.capturedAt.year, DateTime.now().year);
    expect(saved.capturedAt.month, DateTime.now().month);
    expect(saved.capturedAt.day, DateTime.now().day);
    expect(saved.served!.kcal, closeTo(195.0, 1e-9));
    expect(saved.served!.proteinG, closeTo(4.035, 1e-9));
    expect(saved.served!.carbsG, closeTo(42.255, 1e-9));
    expect(saved.served!.fatG, closeTo(0.42, 1e-9));
    expect(saved.metadata['manualFood'], {
      'id': riceId,
      'grams': 150.0,
      'catalog': manualFoodCatalogVersion,
    });
  });

  testWidgets('Done only closes the keyboard; a failed save says so',
      (tester) async {
    final store = _FailingStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'white rice', 'White rice');
    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '150');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(store.attempts, 0);
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();
    expect(store.attempts, 1);
    expect(find.text('Could not save. Existing history was preserved.'),
        findsOneWidget);
    expect(gramsText(tester), '150');
    expect(addEnabled(tester), isTrue);
  });

  testWidgets('a double tap saves once and closes only Add food',
      (tester) async {
    final store = _SlowStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'white rice', 'White rice');
    final add = find.byKey(const ValueKey('food-amount-add'));
    await tester.tap(add);
    await tester.tap(add, warnIfMissed: false);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(FoodAmountStep), findsOneWidget);
    store.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // The closing page does not turn into the saved meal's page.
    expect(find.text('Meal estimate'), findsNothing);
    expect(find.byTooltip('Delete meal'), findsNothing);
    expect(find.byTooltip('Export measurements'), findsNothing);
    await tester.pumpAndSettle();
    expect(store.attempts, 1);
    expect(store.records, hasLength(1));
    expect(find.text('Manual entry'), findsOneWidget);
  });

  test('reopening the store reads the saved metadata', () async {
    final root = await Directory.systemTemp.createTemp('food-amount-reopen-');
    addTearDown(() => root.delete(recursive: true));
    final at = DateTime.utc(2026, 12, 25, 9);
    await Tier1MealStore(root).save(Tier1Meal(
      id: 'manual-rice',
      capturedAt: at,
      name: 'White rice',
      served: foodAmountNutrients(rice, 150),
      source: 'manual_correction',
      metadata: {
        manualFoodMetadataKey: manualFoodMetadata(rice, 150),
      },
    ));

    final reopened = (await Tier1MealStore(root).load()).single;
    expect(savedManualFood(reopened.metadata)?.id, riceId);
    expect(mealFoodPhoto(reopened)?.asset, foodPhotos[riceId]!.asset);
    expect(reopened.metadata['manualFood'], {
      'id': riceId,
      'grams': 150.0,
      'catalog': manualFoodCatalogVersion,
    });
    expect(reopened.served!.kcal, closeTo(195.0, 1e-9));
  });

  test('manualFood metadata survives load, save, export and editing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final root =
        await Directory.systemTemp.createTemp('food-amount-roundtrip-');
    addTearDown(() => root.delete(recursive: true));
    final photo = File('${root.path}/photo.jpg');
    await photo.writeAsBytes([255, 216, 1, 2, 3, 255, 217]);
    final at = DateTime.utc(2026, 12, 25, 9);
    final meal = Tier1Meal(
      id: 'manual-rice',
      capturedAt: at,
      name: 'White rice',
      served: foodAmountNutrients(rice, 150),
      photoPath: photo.path,
      source: 'manual_correction',
      metadata: {
        manualFoodMetadataKey: manualFoodMetadata(rice, 150),
      },
    );

    final store = Tier1MealStore(root);
    await store.save(meal);
    final loaded = (await Tier1MealStore(root).load()).single;
    expect(loaded.metadata['manualFood'], {
      'id': riceId,
      'grams': 150.0,
      'catalog': manualFoodCatalogVersion,
    });
    expect(loaded.served!.kcal, closeTo(195.0, 1e-9));

    final exported = await prepareMealCopy(loaded, exportedAt: at);
    final record =
        jsonDecode(utf8.decode(exported['record'] as List<int>)) as Map;
    expect((record['meal'] as Map)['metadata']['manualFood'], {
      'id': riceId,
      'grams': 150.0,
      'catalog': manualFoodCatalogVersion,
    });

    // Other totals keep the food and its photo, but not the grams.
    final edited = loaded.edit('White rice', Tier1Nutrients(kcal: 200), at: at);
    expect(edited.metadata['manualFood'],
        {'id': riceId, 'catalog': manualFoodCatalogVersion});
    expect(savedManualFood(edited.metadata)!.id, riceId);
    // Another name may be another food: no rice photo beside a pizza.
    final renamed = edited.edit('Pizza', edited.served!, at: at);
    expect(renamed.metadata.containsKey('manualFood'), isFalse);
  });

  test('malformed manualFood metadata is ignored', () {
    expect(savedManualFood(const {}), isNull);
    expect(savedManualFood(const {'manualFood': 'damaged'}), isNull);
    expect(
        savedManualFood(const {
          'manualFood': {'id': 'usda:missing', 'grams': 100}
        }),
        isNull);
    expect(
        savedManualFood(const {
          'manualFood': {'id': 7}
        }),
        isNull);

    final at = DateTime.utc(2026, 12, 25, 9);
    final older = Tier1Meal(
        id: 'older',
        capturedAt: at,
        name: 'Older meal',
        served: Tier1Nutrients(kcal: 100));
    final olderLoaded = Tier1Meal.fromJson(older.toJson());
    expect(olderLoaded.metadata, isEmpty);
    expect(mealFoodPhoto(olderLoaded), isNull);

    final damaged = Tier1Meal(
        id: 'damaged',
        capturedAt: at,
        name: 'Damaged meal',
        served: Tier1Nutrients(kcal: 100),
        metadata: const {
          'manualFood': {'id': 'usda:missing', 'grams': 'lots'}
        });
    final damagedLoaded = Tier1Meal.fromJson(damaged.toJson());
    expect(mealFoodPhoto(damagedLoaded), isNull);
  });

  testWidgets('a saved built-in meal can still be edited',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'white rice', 'White rice');
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('White rice').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('White rice').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit totals'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Calories (kcal)'), '200');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Save meal'), 200,
        scrollable: find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save meal').hitTestable());
    await tester.pumpAndSettle();

    final saved = store.records.single;
    expect(saved.name, 'White rice');
    expect(saved.served!.kcal, 200);
    expect(savedManualFood(saved.metadata)?.id, riceId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('back from the amount step keeps the search text and scroll',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _MemoryStore();
    await openAddFood(tester, store);
    final search = find.byKey(const ValueKey('manual-food-search'));
    await tester.enterText(search, 'egg');
    await tester.pumpAndSettle();

    final scrollable = find.descendant(
        of: find.byType(FoodPictureGrid), matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('Egg, fried'), 60,
        scrollable: scrollable);
    await tester.pumpAndSettle();
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.pixels, greaterThan(0));
    final pixelsBefore = position.pixels;

    await tester.tap(find.text('Egg, fried'));
    await tester.pumpAndSettle();
    expect(find.byType(FoodAmountStep), findsOneWidget);
    expect(find.text('Egg, fried'), findsOneWidget);
    expect(find.text('Add food'), findsNothing);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Add food'), findsOneWidget);
    expect(find.text('Add meal'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    final field = tester.widget<EditableText>(
        find.descendant(of: search, matching: find.byType(EditableText)));
    expect(field.controller.text, 'egg');
    expect(
        tester
            .state<ScrollableState>(find.descendant(
                of: find.byType(FoodPictureGrid),
                matching: find.byType(Scrollable)))
            .position
            .pixels,
        pixelsBefore);
  });

  testWidgets('amount step does not overflow at 320 px with text scale 2',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final store = _MemoryStore();
    await openAddFood(tester, store, textScale: 2);
    await pickFood(tester, 'white rice', 'White rice');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(
        find.byKey(const ValueKey('food-amount-input')), '5000');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(find.text('Add meal'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Add meal'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Today and History show the food photo as the meal thumbnail',
      (tester) async {
    final store = _MemoryStore();
    await openAddFood(tester, store);
    await pickFood(tester, 'white rice', 'White rice');
    await tester.tap(find.byKey(const ValueKey('food-amount-add')));
    await tester.pumpAndSettle();

    final todayThumb = find.byType(MealThumb);
    expect(todayThumb, findsOneWidget);
    expect(tester.widget<MealThumb>(todayThumb).foodPhoto?.asset,
        foodPhotos[riceId]!.asset);
    expect(tester.widget<MealThumb>(todayThumb).photoPath, isNull);
    expect(tester.getSize(todayThumb), const Size(48, 48));

    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    final historyThumb = find.byType(MealThumb);
    expect(historyThumb, findsWidgets);
    expect(tester.widget<MealThumb>(historyThumb.first).foodPhoto?.asset,
        foodPhotos[riceId]!.asset);
    expect(tester.getSize(historyThumb.first), const Size(48, 48));
  });

  testWidgets('malformed metadata leaves the Today thumbnail as the plain tile',
      (tester) async {
    final meal = Tier1Meal(
      id: 'damaged',
      capturedAt: DateTime.now(),
      name: 'Damaged meal',
      served: Tier1Nutrients(kcal: 100),
      metadata: const {
        'manualFood': {'id': 'usda:missing', 'grams': 'lots'}
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DashboardToday(
          meals: [meal],
          now: DateTime.now(),
          targets: Tier1Targets.defaults,
          onOpenMeal: null,
          onEditTargets: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<MealThumb>(find.byType(MealThumb)).foodPhoto, isNull);
    expect(find.byIcon(Icons.restaurant), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('RecoveryCloud consent is short and Details shows every fact',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = _MemoryStore();
    await store.save(Tier1Meal(
      id: 'photo-meal',
      capturedAt: DateTime.now(),
      name: 'Photo meal',
      photoPath: 'assets/images/coffee-oatmeal.jpg',
      source: 'photo',
    ));
    await tester.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: _FakeRecoveryCloud()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Photo meal').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photo meal').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Estimate photo'));
    await tester.pumpAndSettle();

    expect(find.text('Send this photo for analysis?'), findsOneWidget);
    expect(
        find.text(
            '$recoveryConsentSummary Ravlo asks this once. You can change it in Profile.'),
        findsOneWidget);
    expect(find.text('Details'), findsOneWidget);
    expect(find.text(recoveryConsentDetails), findsNothing);

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();

    expect(find.text(recoveryConsentDetails), findsOneWidget);
    expect(
        find.text(
            'Ravlo sends this photo without metadata to Google Cloud in the United States. You can close the app. If the upload fails, Ravlo may retry for 10 minutes. Your private estimate is available for 24 hours, then queued for deletion. Google may retain requests under its terms. Your meal and original photo stay on this phone.'),
        findsOneWidget);
    expect(find.text('Keep local'), findsOneWidget);
    expect(find.text('Send photo'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Keep local'));
    await tester.pumpAndSettle();
    expect(find.text('Send this photo for analysis?'), findsNothing);
  });
}
