import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/natural_correction.dart';
import 'support/portion_fixtures.dart';

class Store extends Tier1MealStore {
  Store() : super(Directory('.'));
  late Tier1Meal meal;
  @override
  Future<bool> replaceIfRevision(Tier1Meal value, int expectedRevision) async {
    if (meal.revision != expectedRevision) return false;
    meal = value.withRevision(expectedRevision + 1);
    return true;
  }
}

class Service implements Tier1CorrectionService {
  Service(this.changes);
  final List<Object?> changes;
  @override
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input) async =>
      {'changes': changes};

  @override
  Future<Map<String, dynamic>> proposeWithPhotos(Map<String, dynamic> input) =>
      propose(input);
}

Future<void> open(WidgetTester tester, Store store, Service service) async {
  tester.view.physicalSize = const Size(600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      home: Tier1CorrectionScreen(
          meal: store.meal,
          store: store,
          service: service,
          now: () => portionDate)));
  await tester.enterText(
      find.byKey(const ValueKey('correction-instruction')), 'Only apple');
  await tester.tap(find.text('Send correction'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('platform-style untyped nested maps can be previewed',
      (tester) async {
    final store = Store()..meal = portionMeal().withRevision(1);
    final change = <Object?, Object?>{'index': 1, 'grams': 0};
    await open(tester, store, Service([change]));
    expect(find.text('Apply correction'), findsOneWidget);
    expect(store.meal.revision, 1);
  });
  testWidgets('changing instruction discards old proposal', (tester) async {
    final store = Store()..meal = portionMeal().withRevision(1);
    await open(
        tester,
        store,
        Service([
          {'index': 1, 'grams': 0}
        ]));
    expect(find.text('Apply correction'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('correction-instruction')), 'Actually all');
    await tester.pumpAndSettle();
    expect(find.text('Apply correction'), findsNothing);
    expect(store.meal.revision, 1);
  });
  testWidgets('duplicate and out of range changes are rejected',
      (tester) async {
    final store = Store()..meal = portionMeal().withRevision(1);
    await open(
        tester,
        store,
        Service([
          {'index': 1, 'grams': 0},
          {'index': 1, 'grams': 2}
        ]));
    expect(find.text('Apply correction'), findsNothing);
    expect(store.meal.revision, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(
        tester,
        store,
        Service([
          {'index': 10, 'grams': 0}
        ]));
    expect(find.text('Apply correction'), findsNothing);
    expect(store.meal.revision, 1);
  });
  testWidgets('conflicts prevent stale apply and undo overwriting later edits',
      (tester) async {
    final store = Store()..meal = portionMeal().withRevision(1);
    await open(
        tester,
        store,
        Service([
          {'index': 1, 'grams': 0}
        ]));
    store.meal = store.meal.withRevision(2);
    await tester.tap(find.text('Apply correction'));
    await tester.pumpAndSettle();
    expect(store.meal.componentMassG(1), 55);
    expect(find.textContaining('Meal changed.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await open(
        tester,
        store,
        Service([
          {'index': 1, 'grams': 0}
        ]));
    await tester.tap(find.text('Apply correction'));
    await tester.pumpAndSettle();
    expect(store.meal.componentMassG(1), 0);
    store.meal = store.meal
        .edit('Later edit', store.meal.served!)
        .withRevision(store.meal.revision + 1);
    await tester.tap(find.text('Undo correction'));
    await tester.pumpAndSettle();
    expect(store.meal.name, 'Later edit');
    expect(store.meal.componentMassG(1), 0);
    expect(find.textContaining('Meal changed.'), findsOneWidget);
  });
}
