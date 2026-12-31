import 'dart:io';
import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/natural_correction.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';
import 'support/portion_fixtures.dart';

class MemoryStore extends Tier1MealStore {
  MemoryStore() : super(Directory('.'));
  late Tier1Meal meal;
  int writes = 0;
  @override
  Future<List<Tier1Meal>> load() async => [meal];
  @override
  Future<bool> replaceIfRevision(Tier1Meal value, int expectedRevision) async {
    if (meal.id != value.id || meal.revision != expectedRevision) return false;
    meal = value.withRevision(expectedRevision + 1);
    writes++;
    return true;
  }
}

class FakeCorrection implements Tier1CorrectionService {
  FakeCorrection([this.answer]);
  final Map<String, dynamic>? answer;
  Map<String, dynamic>? request;
  @override
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input) async {
    request = input;
    if (answer != null) return answer!;
    return {
      'changes': [
        {'index': 1, 'grams': 0},
        {'index': 2, 'grams': 0}
      ]
    };
  }

  @override
  Future<Map<String, dynamic>> proposeWithPhotos(Map<String, dynamic> input) =>
      propose(input);
}

void main() {
  test('callable errors expose only a validated support reference', () {
    expect(
        correctionFailureMessage(FirebaseFunctionsException(
            code: 'resource-exhausted',
            message: 'private details',
            details: const {'reference': '123e4567-e89b-42d3-a456-426614174000'})),
        'Too many correction requests. Please try again later.\nSupport reference 123e4567-e89b-42d3-a456-426614174000');
    expect(
        correctionFailureMessage(FirebaseFunctionsException(
            code: 'unavailable',
            message: 'private details',
            details: const {'reference': 'private text'})),
        'Could not prepare a correction. Try again or edit the portions manually.');
  });
  testWidgets('review, apply and undo a local correction', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = MemoryStore()
      ..meal = portionMeal().confirmConsumption(.5).withRevision(1);
    final before = store.meal.toJson();
    final fake = FakeCorrection();
    await tester.pumpWidget(
        Tier1App(store: store, camera: FakeCameraService(), correction: fake));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Portion meal');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Describe a correction'), 180,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Describe a correction'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Describe a correction'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('correction-instruction')),
        'I only ate the apple');
    await tester.tap(find.text('Send correction'));
    await tester.pumpAndSettle();
    expect(fake.request, {
      'consent': 'tier1-correction-v1',
      'instruction': 'I only ate the apple',
      'components': [
        {'index': 0, 'name': 'Apple', 'grams': 160.0},
        {'index': 1, 'name': 'Almonds', 'grams': 55.0},
        {'index': 2, 'name': 'Cauliflower', 'grams': 70.0},
      ],
      'explain': true
    });
    expect(store.writes, 0);
    expect(find.textContaining('Almonds'), findsWidgets);
    await tester.tap(find.text('Apply correction'));
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    expect(store.meal.componentMassG(1), 0);
    expect(store.meal.componentMassG(2), 0);
    expect(store.meal.consumedFraction, isNull);
    await tester.tap(find.text('Undo correction'));
    await tester.pumpAndSettle();
    expect(store.writes, 2);
    expect(store.meal.toJson()..['revision'] = 1, before);
  });

  Future<void> ask(WidgetTester tester, Map<String, dynamic> answer) async {
    await tester.pumpWidget(MaterialApp(
        home: Tier1CorrectionScreen(
            meal: portionMeal(),
            store: MemoryStore()..meal = portionMeal(),
            service: FakeCorrection(answer),
            now: DateTime.now)));
    await tester.enterText(
        find.byKey(const ValueKey('correction-instruction')), '10 slices');
    await tester.tap(find.text('Send correction'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the weight assumed for counted pieces', (tester) async {
    await ask(tester, {
      'changes': [
        {'index': 0, 'grams': 70}
      ],
      'note': '10 slices at about 7 g each'
    });
    expect(find.text('Assumed: 10 slices at about 7 g each'), findsOneWidget);
    expect(find.text('Apple: 160 g → 70 g'), findsOneWidget);
    // Foods that stay the same are not listed.
    expect(find.textContaining('Almonds: '), findsNothing);
  });

  testWidgets('sends what one piece weighs in this meal', (tester) async {
    final json = portionMeal().toJson();
    final parts = (json['analysis'] as Map)['components'] as List;
    (parts[0] as Map)['piece'] = {
      'one': 'slice',
      'many': 'slices',
      'count': 8
    };
    final meal = Tier1Meal.fromJson(json);
    final service = FakeCorrection({'changes': [], 'note': ''});
    await tester.pumpWidget(MaterialApp(
        home: Tier1CorrectionScreen(
            meal: meal,
            store: MemoryStore()..meal = meal,
            service: service,
            now: DateTime.now)));
    await tester.enterText(
        find.byKey(const ValueKey('correction-instruction')), 'two slices');
    await tester.tap(find.text('Send correction'));
    await tester.pumpAndSettle();
    final first = (service.request!['components'] as List).first as Map;
    expect(first['name'], 'Apple, 1 slice = 20 g');
    expect(first['grams'], 160);
  });

  testWidgets('says what to write when nothing changes', (tester) async {
    await ask(tester, {'changes': <dynamic>[], 'note': ''});
    expect(find.textContaining('for example "10 slices"'), findsOneWidget);
    expect(find.text('Apply correction'), findsNothing);
  });
}
