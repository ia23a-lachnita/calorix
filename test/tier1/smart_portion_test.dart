import 'dart:convert';
import 'dart:io';

import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/portion_input.dart';
import 'package:calorix/features/tier1/portion_input_dialog.dart';
import 'package:calorix/features/tier1/portion_sheet.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';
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

Map<String, dynamic> pieceAnalysis() {
  final analysis = portionAnalysis();
  (analysis['components'] as List)[0] = <String, dynamic>{
    'name': 'Sliced cucumber',
    'massG': 180,
    'preparation': 'raw sliced',
    'assumptions': <String>[],
    'nutrients': {'kcal': 22.0, 'proteinG': 1.0, 'carbsG': 4.0, 'fatG': .2},
    'source': {'kind': 'unverified_vlm_estimate', 'recordId': null},
    'piece': {'one': 'slice', 'many': 'slices', 'count': 20},
  };
  analysis['totals'] = {
    'kcal': 369.5,
    'proteinG': 13.4,
    'carbsG': 13.0,
    'fatG': 27.91,
  };
  return analysis;
}

Tier1Meal pieceMeal({Map<String, dynamic>? analysis}) {
  final value = analysis ?? pieceAnalysis();
  return Tier1Meal(
      id: 'portion',
      capturedAt: portionDate,
      name: 'Portion meal',
      served: Tier1Nutrients.fromJson(
          Map<String, dynamic>.from(value['totals'] as Map)),
      analysis: value,
      metadata: {'fixture': true, 'referenceIsWeighed': false},
      source: 'A1');
}

Tier1Meal pieceMealWithPiece(dynamic piece) {
  final analysis = pieceAnalysis();
  (analysis['components'] as List)[0]['piece'] = piece;
  return pieceMeal(analysis: analysis);
}

PortionInput slices(double count, {double pieces = 20, double mass = 180}) =>
    PortionInput(
        unit: 'pieces',
        amount: count,
        numerator: 1,
        denominator: 1,
        referenceAmount: pieces,
        referenceGrams: mass,
        referenceSource: 'photo');

Finder _editFood(String name) => find.byTooltip('Edit portion for $name');
Finder _countField() => find.byKey(const ValueKey('portion-count'));
Finder _gramsField() => find.widgetWithText(TextFormField, 'Portion (g)');

String _liveLine(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('portion-live'))).data!;

String _countText(WidgetTester tester) =>
    tester.widget<TextFormField>(_countField()).controller!.text;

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
      clock: FakeClock(tz.TZDateTime.utc(2026, 12, 30, 12))));
  await tester.pumpAndSettle();
  await tester.tap(find.text('History'));
  await tester.pumpAndSettle();
  await openSavedMeal(tester, 'Portion meal');
  await tester.pumpAndSettle();
  return store;
}

Future<void> _openDialog(WidgetTester tester, String food) async {
  final button = _editFood(food);
  await _visible(tester, button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Future<void> _tapInDialog(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('componentPiece parsing', () {
    test('reads a valid named unit', () {
      expect(
          pieceMeal().componentPiece(0), (one: 'slice', many: 'slices', count: 20));
    });

    test('old meals without pieces return null', () {
      expect(portionMeal().componentPiece(0), isNull);
      expect(portionMeal().componentPiece(1), isNull);
      expect(pieceMeal().componentPiece(1), isNull);
    });

    test('malformed pieces are ignored without throwing', () {
      for (final piece in <dynamic>[
        'slice',
        4,
        <String, dynamic>{},
        {'one': '   ', 'many': 'slices', 'count': 20},
        {'one': 'slice', 'many': '', 'count': 20},
        {'one': 's' * 41, 'many': 'slices', 'count': 20},
        {'one': 'slice', 'many': 's' * 41, 'count': 20},
        {'one': 'slice', 'many': 'slices', 'count': 0},
        {'one': 'slice', 'many': 'slices', 'count': 501},
        {'one': 'slice', 'many': 'slices', 'count': '20'},
        {'one': 'slice', 'many': 'slices', 'count': 20.0},
      ]) {
        final meal = pieceMealWithPiece(piece);
        expect(meal.componentPiece(0), isNull, reason: 'piece: $piece');
      }
    });

    test('a missing piece key and a null piece are both absent', () {
      final missing = pieceMealWithPiece(null);
      expect(missing.componentPiece(0), isNull);
      final analysis = pieceAnalysis();
      ((analysis['components'] as List)[0] as Map).remove('piece');
      expect(pieceMeal(analysis: analysis).componentPiece(0), isNull);
    });

    test('out-of-range indexes and meals without an estimate never throw', () {
      expect(pieceMeal().componentPiece(-1), isNull);
      expect(pieceMeal().componentPiece(99), isNull);
      final manual =
          Tier1Meal(id: 'manual', capturedAt: portionDate, name: 'Manual');
      expect(manual.componentPiece(0), isNull);
    });

    test('eggs use the household piece weight', () {
      final meal = portionMeal().correctFood(0, 'usda:173424', at: portionDate);
      // 160 g of 50 g eggs rounds to 3 pieces.
      expect(meal.componentPiece(0), (one: 'piece', many: 'pieces', count: 3));
    });

    test('the piece count is bound to 1 through 500', () {
      final one = pieceAnalysis();
      ((one['components'] as List)[0] as Map)['piece'] =
          {'one': 'slice', 'many': 'slices', 'count': 1};
      expect(pieceMeal(analysis: one).componentPiece(0)?.count, 1);
      final many = pieceAnalysis();
      ((many['components'] as List)[0] as Map)['piece'] =
          {'one': 'slice', 'many': 'slices', 'count': 500};
      expect(pieceMeal(analysis: many).componentPiece(0)?.count, 500);
    });
  });

  group('portion input', () {
    test('accepts counted pieces of the photographed food', () {
      final input = slices(10);
      expect(input.grams, 90);
      expect(input.unit, 'pieces');
      expect(input.referenceSource, 'photo');
    });

    test('rejects a photo piece count below one', () {
      expect(
          () => PortionInput(
              unit: 'pieces',
              amount: 10,
              numerator: 1,
              denominator: 1,
              referenceAmount: .5,
              referenceGrams: 180,
              referenceSource: 'photo'),
          throwsArgumentError);
    });

    test('keeps loading saved batch and user inputs', () {
      final batch = PortionInput(
          unit: 'batch',
          amount: 1,
          numerator: 1,
          denominator: 2,
          referenceAmount: 1,
          referenceGrams: 180,
          referenceSource: 'photo');
      expect(batch.grams, 90);
      final user = PortionInput(
          unit: 'pieces',
          amount: 2,
          numerator: 1,
          denominator: 1,
          referenceAmount: 1,
          referenceGrams: 50,
          referenceSource: 'user');
      expect(user.grams, 100);
    });
  });

  group('10 of 20 slices', () {
    test('halves grams and kcal and survives a JSON round trip', () {
      final meal = pieceMeal();
      final input = slices(10);
      final updated =
          meal.correctPortion(0, input.grams, at: portionDate, input: input);
      expect(updated.componentMassG(0), 90);
      expect(updated.componentKcal(0), closeTo(11, 1e-9));
      expect(updated.served!.kcal, closeTo(11 + 330 + 17.5, 1e-9));
      expect(updated.componentMassG(1), 55);

      final json = jsonDecode(jsonEncode(updated.toJson())) as Map<String, dynamic>;
      final decoded =
          Tier1Meal.fromJson(Map<String, dynamic>.from(json));
      expect(decoded.componentMassG(0), 90);
      expect(decoded.componentKcal(0), closeTo(11, 1e-9));
      expect(decoded.served!.kcal, closeTo(358.5, 1e-9));
      expect(decoded.portionInputs[0]!.unit, 'pieces');
      expect(decoded.portionInputs[0]!.referenceSource, 'photo');
      expect(decoded.portionInputs[0]!.amount, 10);
      expect(decoded.componentPiece(0),
          (one: 'slice', many: 'slices', count: 20));
    });

    test('a photo pieces input must still match the photo mass', () {
      final updated = pieceMeal()
          .correctPortion(0, 90, at: portionDate, input: slices(10));
      final json = updated.toJson();
      (json['portionInputs'] as Map)['0']['referenceGrams'] = 200.0;
      expect(() => Tier1Meal.fromJson(json), throwsFormatException);
    });

    test('starts at the current count, halving below three', () {
      expect(startingPieceCount(20), 20);
      expect(startingPieceCount(10), 10);
      expect(startingPieceCount(2.5), 2.5);
      expect(startingPieceCount(2.4), 2.5);
      expect(startingPieceCount(2.2), 2);
      expect(startingPieceCount(0), 0);
    });
  });

  testWidgets('untouched apply changes nothing for slices', (tester) async {
    final store = await _openMeal(tester, pieceMeal());
    final before = store.records.single.toJson();
    await _openDialog(tester, 'Sliced cucumber');
    expect(find.text('How many slices?'), findsOneWidget);
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.records.single.toJson(), before);
  });

  testWidgets('untouched apply changes nothing for a share', (tester) async {
    final store = await _openMeal(tester, portionMeal());
    final before = store.records.single.toJson();
    await _openDialog(tester, 'Almonds');
    expect(find.text('How much of it?'), findsOneWidget);
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.records.single.toJson(), before);
  });

  testWidgets('the food list shows the estimated slice count',
      (tester) async {
    await _openMeal(tester, pieceMeal());
    final line = find.textContaining(
        'Sliced cucumber · about 20 slices · 180 g · raw sliced');
    await _visible(tester, line);
    expect(line, findsOneWidget);
    expect(find.textContaining('of 20 pieces'), findsNothing);
  });

  testWidgets('stepper, typing and chips update the live line and save slices',
      (tester) async {
    final store = await _openMeal(tester, pieceMeal());
    await _openDialog(tester, 'Sliced cucumber');
    expect(find.text('How many slices?'), findsOneWidget);
    expect(find.text('about 9 g per slice'), findsOneWidget);
    expect(find.text('180 g · 22 kcal'), findsOneWidget);
    expect(_countText(tester), '20');
    expect(find.byTooltip('One slice less'), findsOneWidget);
    expect(find.byTooltip('One slice more'), findsOneWidget);

    await _tapInDialog(tester, find.byTooltip('One slice less'));
    expect(_countText(tester), '19');
    expect(_liveLine(tester), '171 g · 21 kcal');

    await _tapInDialog(tester, find.byTooltip('One slice more'));
    expect(_countText(tester), '20');
    expect(_liveLine(tester), '180 g · 22 kcal');

    await _tapInDialog(tester, find.byTooltip('One slice more'));
    expect(_countText(tester), '21');
    expect(_liveLine(tester), '189 g · 23 kcal');

    await _enterInField(tester, _countField(), '2,5');
    expect(_countText(tester), '2,5');
    expect(_liveLine(tester), '22.5 g · 3 kcal');

    await _tapInDialog(tester, find.byTooltip('One slice more'));
    expect(_countText(tester), '3');
    await _tapInDialog(tester, find.byTooltip('One slice less'));
    expect(_countText(tester), '2');

    await _tapInDialog(tester, find.text('Half'));
    expect(_countText(tester), '10');
    expect(_liveLine(tester), '90 g · 11 kcal');

    await _tapInDialog(tester, find.text('None'));
    expect(_countText(tester), '0');
    expect(_liveLine(tester), '0 g · 0 kcal');
    await _tapInDialog(tester, find.byTooltip('One slice less'));
    expect(_countText(tester), '0');

    await _enterInField(tester, _countField(), '500');
    await _tapInDialog(tester, find.byTooltip('One slice more'));
    expect(_countText(tester), '500');

    await _tapInDialog(tester, find.text('All'));
    expect(_countText(tester), '20');
    expect(_liveLine(tester), '180 g · 22 kcal');

    await _tapInDialog(tester, find.text('Half'));
    await _tapInDialog(tester, find.text('Apply portion'));

    final saved = store.records.single;
    expect(saved.componentMassG(0), closeTo(90, 1e-9));
    expect(saved.served!.kcal, closeTo(358.5, 1e-9));
    final input = saved.portionInputs[0]!;
    expect(input.unit, 'pieces');
    expect(input.referenceSource, 'photo');
    expect(input.amount, 10);
    expect(input.referenceAmount, 20);
    expect(input.referenceGrams, 180);
    expect(input.numerator, 1);
    expect(input.denominator, 1);
    expect(saved.componentKcal(0), closeTo(11, 1e-9));

    final line = find.textContaining(
        'Sliced cucumber · 10 slices · 90 g · raw sliced');
    await _visible(tester, line);
    expect(line, findsOneWidget);
    expect(find.textContaining('of 10 pieces'), findsNothing);
  });

  testWidgets('a current count under three shows halves', (tester) async {
    final meal = pieceMeal().correctPortion(0, 22.5, at: portionDate);
    await _openMeal(tester, meal);
    await _openDialog(tester, 'Sliced cucumber');
    expect(_countText(tester), '2.5');
    expect(_liveLine(tester), '22.5 g · 3 kcal');
  });

  testWidgets('exactly one slice uses the singular unit', (tester) async {
    final analysis = pieceAnalysis();
    ((analysis['components'] as List)[0] as Map)['piece'] =
        {'one': 'slice', 'many': 'slices', 'count': 1};
    ((analysis['components'] as List)[0] as Map)['nutrients'] = {
      'kcal': 22.0,
      'proteinG': 1.0,
      'carbsG': 4.0,
      'fatG': .2
    };
    final meal = pieceMeal(analysis: analysis);
    await _openMeal(tester, meal);
    final line =
        find.textContaining('Sliced cucumber · about 1 slice · 180 g · raw sliced');
    await _visible(tester, line);
    expect(line, findsOneWidget);
    await _openDialog(tester, 'Sliced cucumber');
    expect(find.text('about 180 g per slice'), findsOneWidget);
  });

  testWidgets('share chips pick parts of the food and match the saved grams',
      (tester) async {
    final store = await _openMeal(tester, portionMeal());
    await _openDialog(tester, 'Almonds');
    expect(find.text('How much of it?'), findsOneWidget);
    for (final label in ['None', '¼', 'Half', '¾', 'All']) {
      expect(find.widgetWithText(ChoiceChip, label), findsOneWidget);
    }
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All'))
            .selected,
        isTrue);
    expect(_liveLine(tester), '55 g · 330 kcal');

    await _tapInDialog(tester, find.text('Half'));
    expect(_liveLine(tester), '27.5 g · 165 kcal');
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Half'))
            .selected,
        isTrue);
    await _tapInDialog(tester, find.text('Apply portion'));

    final saved = store.records.single;
    expect(saved.componentMassG(1), closeTo(27.5, 1e-9));
    expect(saved.componentKcal(1), closeTo(165, 1e-9));
    final input = saved.portionInputs[1]!;
    expect(input.unit, 'batch');
    expect(input.referenceSource, 'photo');
    expect(input.numerator, 1);
    expect(input.denominator, 2);
    expect(input.referenceGrams, 55);
    expect(find.textContaining('1/2 of the photographed food'), findsOneWidget);

    await _openDialog(tester, 'Almonds');
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Half'))
            .selected,
        isTrue);
  });

  testWidgets('weighed section opens by hand, ticks the box and saves grams',
      (tester) async {
    final store = await _openMeal(tester, pieceMeal());
    await _openDialog(tester, 'Sliced cucumber');
    expect(find.text('Portion (g)'), findsNothing);
    expect(find.text('Weighed it? Enter grams'), findsOneWidget);
    expect(find.byTooltip('One slice less'), findsOneWidget);

    await _tapInDialog(tester, find.text('Weighed it? Enter grams'));
    expect(find.text('Portion (g)'), findsOneWidget);
    expect(find.text('Weighed on a scale'), findsOneWidget);
    final checkbox = find.widgetWithText(CheckboxListTile, 'Weighed on a scale');
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    expect(find.text('Count slices instead'), findsOneWidget);
    expect(find.byTooltip('One slice less'), findsNothing);
    expect(find.text('How many slices?'), findsNothing);

    await _enterInField(tester, _gramsField(), '90');
    expect(_liveLine(tester), '90 g · 11 kcal');
    await _tapInDialog(tester, find.text('Apply portion'));

    final saved = store.records.single;
    expect(saved.componentMassG(0), 90);
    expect(saved.isWeighedComponent(0), isTrue);
    expect(saved.portionInputs, isEmpty);
    expect(find.byTooltip('Weighed on a scale'), findsOneWidget);

    // A weighed food opens with its grams section already showing.
    await _openDialog(tester, 'Sliced cucumber');
    expect(find.text('Portion (g)'), findsOneWidget);
    final reopened = find.widgetWithText(CheckboxListTile, 'Weighed on a scale');
    expect(tester.widget<CheckboxListTile>(reopened).value, isTrue);
    expect(find.text('Other measures'), findsOneWidget);
    await _tapInDialog(tester, find.text('Other measures'));
    expect(find.text('Food quantity'), findsOneWidget);
    await _tapInDialog(
        tester,
        find.descendant(
            of: find.byType(PortionInputDialog), matching: find.text('Cancel')));
    expect(find.text('Food quantity'), findsNothing);
  });

  testWidgets('too many heavy pieces show a message and leave the dialog usable',
      (tester) async {
    final analysis = pieceAnalysis();
    ((analysis['components'] as List)[0] as Map)['piece'] = {
      'one': 'loaf',
      'many': 'loaves',
      'count': 1
    };
    final store = await _openMeal(tester,
        pieceMeal(analysis: analysis).correctPortion(0, 100000, at: portionDate));
    await _openDialog(tester, 'Sliced cucumber');
    // Opens above 500 pieces; applying it untouched still closes.
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(find.byKey(const ValueKey('portion-count')), findsNothing);
    expect(store.records.single.componentMassG(0), 100000);

    await _openDialog(tester, 'Sliced cucumber');
    await _enterInField(tester, _countField(), '501');
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(find.text('Enter a number up to 500.'), findsOneWidget);
    await _enterInField(tester, _countField(), '2');
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(store.records.single.componentMassG(0), 360);
  });

  testWidgets('an untouched amount between two slices shows its saved weight',
      (tester) async {
    await _openMeal(tester, pieceMeal().correctPortion(0, 75, at: portionDate));
    await _openDialog(tester, 'Sliced cucumber');
    expect(_countText(tester), '8');
    expect(_liveLine(tester), startsWith('75 g'));
  });

  testWidgets('looking at the slices does not drop the scale mark',
      (tester) async {
    final store = await _openMeal(tester,
        pieceMeal().correctPortion(0, 90, at: portionDate, weighed: true));
    final revision = store.records.single.revision;
    await _openDialog(tester, 'Sliced cucumber');
    await _tapInDialog(tester, find.text('Count slices instead'));
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(store.records.single.isWeighedComponent(0), isTrue);
    expect(store.records.single.revision, revision);
  });

  testWidgets('grams accept a decimal comma', (tester) async {
    final store = await _openMeal(tester, pieceMeal());
    await _openDialog(tester, 'Sliced cucumber');
    await _tapInDialog(tester, find.text('Weighed it? Enter grams'));
    await _enterInField(tester, _gramsField(), '72,5');
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(store.records.single.componentMassG(0), 72.5);
  });

  testWidgets('all of an uneven count restores the exact estimate',
      (tester) async {
    final analysis = pieceAnalysis();
    ((analysis['components'] as List)[0] as Map)['piece'] = {
      'one': 'slice',
      'many': 'slices',
      'count': 49
    };
    final store = await _openMeal(tester,
        pieceMeal(analysis: analysis).correctPortion(0, 70, at: portionDate));
    expect(find.textContaining('· about 19 slices · 70 g'), findsOneWidget);
    await _openDialog(tester, 'Sliced cucumber');
    await _tapInDialog(tester, find.text('All'));
    await _tapInDialog(tester, find.text('Apply portion'));
    expect(store.records.single.componentMassG(0), 180);
    expect(store.records.single.portionOverrides, isEmpty);
  });

  testWidgets('weighed section animates and respects disabled animations',
      (tester) async {
    await _openMeal(tester, pieceMeal());
    await _openDialog(tester, 'Sliced cucumber');
    final size =
        find.byKey(const ValueKey('portion-grams-size'));
    expect(size, findsOneWidget);
    expect(tester.widget<AnimatedSize>(size).duration,
        const Duration(milliseconds: 200));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    expect(size, findsNothing);
  });

  testWidgets('restore photo estimate brings back the original totals',
      (tester) async {
    final original = pieceMeal();
    final edited =
        original.correctPortion(0, 90, at: portionDate, input: slices(10));
    final store = await _openMeal(tester, edited);
    await _openDialog(tester, 'Sliced cucumber');
    await _tapInDialog(tester, find.text('Use original'));
    expect(store.records.single.served!.toJson(), original.served!.toJson());
    expect(store.records.single.portionOverrides, isEmpty);
    expect(store.records.single.portionInputs, isEmpty);
  });

  testWidgets('eggs open as pieces using the photographed weight per piece',
      (tester) async {
    final meal = portionMeal().correctFood(0, 'usda:173424', at: portionDate);
    expect(meal.componentPiece(0), (one: 'piece', many: 'pieces', count: 3));
    await _openMeal(tester, meal);
    final line = find.textContaining(
        'Egg, whole, cooked, hard-boiled · about 3 pieces · 160 g');
    await _visible(tester, line);
    expect(line, findsOneWidget);
    await _openDialog(tester, 'Egg, whole, cooked, hard-boiled');
    expect(find.text('How many pieces?'), findsOneWidget);
    expect(find.byTooltip('One piece less'), findsOneWidget);
    expect(find.byTooltip('One piece more'), findsOneWidget);
    expect(find.text('About 3 pieces in the photo'), findsOneWidget);
    expect(_countText(tester), '3');
    expect(find.text('about 53 g per piece'), findsOneWidget);
  });

  testWidgets('live kcal for a replaced food matches the saved kcal',
      (tester) async {
    final replaced =
        pieceMeal().correctFood(1, 'usda:168878', at: portionDate);
    final store = await _openMeal(tester, replaced);
    final name = replaced.componentName(1);
    await _tapInDialog(tester, _editFood(name));
    expect(_liveLine(tester), '55 g · 72 kcal');
    await _tapInDialog(tester, find.text('Apply portion'));
    final saved = store.records.single;
    expect(saved.componentKcal(1), closeTo(71.5, 1e-9));
    expect(saved.componentKcal(1)!.round(), 72);
  });

  testWidgets('switching back from grams shows the share chips again',
      (tester) async {
    await _openMeal(tester, portionMeal());
    await _openDialog(tester, 'Almonds');
    expect(find.text('How much of it?'), findsOneWidget);
    await _tapInDialog(tester, find.text('Weighed it? Enter grams'));
    expect(find.text('Use a share instead'), findsOneWidget);
    expect(find.text('How much of it?'), findsNothing);
    expect(find.text('All'), findsNothing);
    await _tapInDialog(tester, find.text('Use a share instead'));
    expect(find.text('How much of it?'), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
  });

  testWidgets('fits 320 x 640 at text scale 2.0 without overflow',
      (tester) async {
    await _openMeal(tester, pieceMeal());
    _useSmallScreen(tester);
    await tester.pumpAndSettle();
    await _openDialog(tester, 'Sliced cucumber');
    expect(tester.takeException(), isNull);
    expect(find.text('How many slices?'), findsOneWidget);

    await tester.ensureVisible(find.text('Apply portion'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Weighed it? Enter grams'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weighed it? Enter grams'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Portion (g)'), findsOneWidget);
    expect(find.text('Weighed on a scale'), findsOneWidget);
  });

  testWidgets('no-piece dialog fits 320 x 640 at text scale 2.0',
      (tester) async {
    await _openMeal(tester, portionMeal());
    _useSmallScreen(tester);
    await tester.pumpAndSettle();
    await _openDialog(tester, 'Almonds');
    expect(tester.takeException(), isNull);
    expect(find.text('How much of it?'), findsOneWidget);
    await tester.ensureVisible(find.text('Apply portion'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

void _useSmallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 2;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _enterInField(
    WidgetTester tester, Finder field, String value) async {
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}

