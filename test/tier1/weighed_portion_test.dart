import 'dart:convert';
import 'dart:io';

import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/portion_input.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';
import 'support/portion_dialog.dart';
import 'support/portion_fixtures.dart';

class _Store extends Tier1MealStore {
  _Store() : super(Directory('.'));
  final records = <Tier1Meal>[];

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
    final index = records.indexWhere((m) => m.id == meal.id);
    if (index < 0 || records[index].revision != expected) return false;
    await save(meal);
    return true;
  }
}

Finder _editAlmond() => find.byTooltip('Edit portion for Almonds');
Finder _grams() => find.widgetWithText(TextFormField, 'Portion (g)');
Finder _weighedCheckbox() =>
    find.widgetWithText(CheckboxListTile, 'Weighed on a scale');

Future<void> _visible(WidgetTester tester, Finder target,
    {double delta = 160}) async {
  await tester.scrollUntilVisible(target, delta,
      scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
}

Future<_Store> _openMeal(WidgetTester tester, Tier1Meal meal) async {
  final store = _Store();
  await store.save(meal);
  await tester.pumpWidget(Tier1App(
      store: store,
      camera: FakeCameraService(),
      clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
  await tester.pumpAndSettle();
  await tester.tap(find.text('History'));
  await tester.pumpAndSettle();
  await openSavedMeal(tester, 'Portion meal');
  await tester.pumpAndSettle();
  return store;
}

Future<void> _dialog(WidgetTester tester) async {
  await _visible(tester, _editAlmond());
  await tester.tap(_editAlmond());
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
  await openPortionGrams(tester);
  expect(_grams(), findsOneWidget);
}

void main() {
  test('a scale reading replaces counted pieces, also at the same grams', () {
    final pieces = PortionInput(
        unit: 'pieces',
        amount: 2,
        numerator: 1,
        denominator: 1,
        referenceAmount: 1,
        referenceGrams: 15,
        referenceSource: 'user');
    final counted = portionMeal()
        .correctPortion(1, pieces.grams, at: DateTime(2026), input: pieces);
    expect(counted.portionInputs, contains(1));

    final weighed = counted.correctPortion(1, pieces.grams,
        at: DateTime(2026), input: pieces, weighed: true);

    expect(weighed.isWeighedComponent(1), isTrue);
    expect(weighed.portionInputs, isNot(contains(1)));
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('weighed component saves even at the estimated grams and survives JSON',
      () {
    final original = portionMeal();
    final sameGrams0 = original.correctPortion(0, original.componentMassG(0),
        at: portionDate, weighed: true);
    expect(sameGrams0.metadata['weighedComponents'], [0]);
    expect(sameGrams0.served!.toJson(), original.served!.toJson());
    expect(sameGrams0.toJson().containsKey('portionOverrides'), isFalse);

    final both = sameGrams0.correctPortion(2, original.componentMassG(2),
        at: portionDate, weighed: true);
    expect(both.metadata['weighedComponents'], [0, 2]);
    expect(both.isWeighedComponent(0), isTrue);
    expect(both.isWeighedComponent(1), isFalse);
    expect(both.isWeighedComponent(2), isTrue);

    final decoded = Tier1Meal.fromJson(Map<String, dynamic>.from(
        jsonDecode(jsonEncode(both.toJson())) as Map));
    expect(decoded.weighedComponents, [0, 2]);
    expect(decoded.metadata['weighedComponents'], [0, 2]);
  });

  test('changing grams without weighed, replacing food, or restoring drops it',
      () {
    final original = portionMeal();
    final weighed = original
        .correctPortion(0, original.componentMassG(0),
            at: portionDate, weighed: true)
        .correctPortion(2, original.componentMassG(2),
            at: portionDate, weighed: true);
    expect(weighed.weighedComponents, [0, 2]);

    final changed = weighed.correctPortion(2, 86, at: portionDate);
    expect(changed.weighedComponents, [0]);
    expect(changed.metadata['weighedComponents'], [0]);

    final kept = changed.correctPortion(2, 90, at: portionDate, weighed: true);
    expect(kept.weighedComponents, [0, 2]);

    final replaced = weighed.correctFood(2, 'usda:168878', at: portionDate);
    expect(replaced.weighedComponents, [0]);

    final restored = weighed.correctPortion(2, original.componentMassG(2),
        at: portionDate, weighed: false);
    expect(restored.weighedComponents, [0]);

    final fresh = weighed.withAnalysis(portionAnalysis(), at: portionDate);
    expect(fresh.weighedComponents, isEmpty);
    expect(fresh.metadata.containsKey('weighedComponents'), isFalse);

    final unchanged =
        original.correctPortion(1, original.componentMassG(1), at: portionDate);
    expect(identical(unchanged, original), isTrue);
  });

  test('malformed weighed metadata is ignored leniently', () {
    final value = portionMeal().toJson();
    value['metadata'] = {
      'weighedComponents': ['bad', -1, 99, 1, 1.0, 1]
    };
    final loaded = Tier1Meal.fromJson(value);
    expect(loaded.weighedComponents, [1]);
    expect(loaded.isWeighedComponent(1), isTrue);
    expect(loaded.isWeighedComponent(99), isFalse);

    value['metadata'] = {'weighedComponents': 'not a list'};
    expect(Tier1Meal.fromJson(value).weighedComponents, isEmpty);
  });

  testWidgets(
      'portion dialog saves weighing at 320 px and 2x text, then shows its saved state',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final original = portionMeal().confirmConsumption(.5);
    final store = await _openMeal(tester, original);

    await _dialog(tester);
    expect(find.text('Weighed on a scale'), findsOneWidget);
    // Opening the grams section by hand marks the food as weighed.
    expect(tester.widget<CheckboxListTile>(_weighedCheckbox()).value, isTrue);
    expect(find.byIcon(Icons.scale_outlined), findsNothing);

    await tester.ensureVisible(_weighedCheckbox());
    await tester.pumpAndSettle();
    await tester.tap(_weighedCheckbox());
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(_weighedCheckbox()).value, isFalse);
    await tester.tap(_weighedCheckbox());
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(_weighedCheckbox()).value, isTrue);
    await tester.tap(find.text('Apply portion'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final saved = store.records.single;
    expect(saved.metadata['weighedComponents'], [1]);
    expect(saved.served!.toJson(), original.served!.toJson());
    expect(find.byIcon(Icons.scale_outlined), findsOneWidget);
    expect(find.byTooltip('Weighed on a scale'), findsOneWidget);

    await _dialog(tester);
    expect(tester.widget<CheckboxListTile>(_weighedCheckbox()).value, isTrue);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('unchecking the box while changing grams drops the weighed mark',
      (tester) async {
    final weighed =
        portionMeal().correctPortion(1, 55, at: portionDate, weighed: true);
    final store = await _openMeal(tester, weighed);

    await _dialog(tester);
    expect(tester.widget<CheckboxListTile>(_weighedCheckbox()).value, isTrue);
    await tester.enterText(_grams(), '86');
    await tester.ensureVisible(_weighedCheckbox());
    await tester.pumpAndSettle();
    await tester.tap(_weighedCheckbox());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply portion'));
    await tester.pumpAndSettle();

    final saved = store.records.single;
    expect(saved.componentMassG(1), 86);
    expect(saved.weighedComponents, isEmpty);
    expect(saved.metadata.containsKey('weighedComponents'), isFalse);
    expect(tester.takeException(), isNull);
  });
}
