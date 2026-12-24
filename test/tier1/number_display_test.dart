import 'support/dashboard_navigation.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/tier1_cloud.dart';
import '../scan/support/fake_camera_service.dart';

const artifact = 6.720000000000001;
Finder field(String label) => find.widgetWithText(TextFormField, label);
Future<void> visible(WidgetTester tester, Finder target,
    {double delta = 180}) async {
  await tester.scrollUntilVisible(target, delta,
      scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
}

class _DisplayStore extends Tier1MealStore {
  _DisplayStore() : super(Directory('.'));
  final records = <Tier1Meal>[];
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
  @override
  Future<void> save(Tier1Meal meal) async {
    final index = records.indexWhere((r) => r.id == meal.id);
    final saved =
        meal.withRevision(index < 0 ? 1 : records[index].revision + 1);
    if (index < 0) {
      records.add(saved);
    } else {
      records[index] = saved;
    }
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal meal, int revision) async {
    final index = records.indexWhere((r) => r.id == meal.id);
    if (index < 0 || records[index].revision != revision) return false;
    await save(meal);
    return true;
  }
}

Future<Tier1MealStore> store() async => _DisplayStore();
Tier1Nutrients nutrients({double fat = artifact}) =>
    Tier1Nutrients(kcal: 232, proteinG: 9.28, carbsG: 33.6, fatG: fat);
Map<String, dynamic> analysis({double fat = artifact}) => {
      'schemaVersion': 1,
      'mealName': 'Floating meal',
      'totals': nutrients(fat: fat).toJson(),
      'components': <dynamic>[],
      'ambiguities': <dynamic>[],
      'question': null,
      'provenance': {'model': 'pinned-test'}
    };
Future<void> open(WidgetTester tester, Tier1MealStore data,
    {Tier1Cloud? cloud, bool editTotals = true}) async {
  await tester.pumpWidget(
      Tier1App(store: data, camera: FakeCameraService(), cloud: cloud));
  await tester.pumpAndSettle();
  await tester.tap(find.text('History'));
  await tester.pumpAndSettle();
  await openSavedMeal(tester, 'Floating meal');
  await tester.pumpAndSettle();
  if (!editTotals) return;
  await tester.tap(find.byTooltip('Edit totals'));
  await tester.pumpAndSettle();
}

class _Cloud extends Tier1Cloud {
  int calls = 0;
  @override
  Future<Map<String, dynamic>> analyze(String photoPath,
      {required bool consent}) async {
    assert(consent);
    calls++;
    return analysis();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('meal detail shows stored calories and macro rows',
      (tester) async {
    final data = await store();
    await data.save(Tier1Meal(
        id: 'detail',
        capturedAt: DateTime.utc(2026, 11, 8),
        name: 'Floating meal',
        served: nutrients(),
        analysis: analysis(),
        source: 'A1',
        cloudConsent: true,
        metadata: {}));
    await open(tester, data, editTotals: false);
    expect(find.text('Calories in serving'), findsOneWidget);
    expect(find.text('Protein'), findsOneWidget);
    expect(find.text('Carbs'), findsOneWidget);
    expect(find.text('Fat'), findsOneWidget);
    expect(find.text('9 g served'), findsOneWidget);
    expect(find.text('5% of protein target'), findsOneWidget);
    expect(find.text('34 g served'), findsOneWidget);
    expect(find.text('13% of carbs target'), findsOneWidget);
    expect(find.text('7 g served'), findsOneWidget);
    expect(find.text('10% of fat target'), findsOneWidget);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel('Protein 9 grams served'), findsOneWidget);
    expect(find.bySemanticsLabel('Carbs 34 grams served'), findsOneWidget);
    expect(find.bySemanticsLabel('Fat 7 grams served'), findsOneWidget);
    semantics.dispose();
  });
  testWidgets('sub-gram summary values use <1 g without changing stored values',
      (tester) async {
    final data = await store();
    await data.save(Tier1Meal(
        id: 'subgram',
        capturedAt: DateTime.utc(2026, 11, 8),
        name: 'Floating meal',
        served: Tier1Nutrients(
            kcal: 12.4, proteinG: .6, carbsG: 1.4, fatG: .4),
        consumedFraction: .5,
        source: 'A1',
        cloudConsent: true,
        metadata: {}));
    await open(tester, data, editTotals: false);
    expect(find.text('<1 g served'), findsNWidgets(2));
    expect(find.text('1 g served'), findsOneWidget);
    expect(find.textContaining('<1 g eaten'), findsNWidgets(3));
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel('Protein <1 grams served'), findsOneWidget);
    final eatenSemantics = tester
        .getSemantics(
            find.byKey(const ValueKey('meal-summary-eaten-Protein')))
        .label;
    expect(eatenSemantics, '<1 grams eaten, 0 percent of protein target');
    semantics.dispose();
    expect((await data.load()).single.served!.proteinG, .6);
  });
  for (final action in ['untouched', 'rename', 'change kcal', 'clear fat']) {
    testWidgets(
        'readable floating nutrients preserve exact originals on $action',
        (tester) async {
      final data = await store();
      final original = Tier1Meal(
          id: 'floating',
          capturedAt: DateTime.utc(2026, 11, 8),
          name: 'Floating meal',
          served: nutrients(),
          analysis: analysis(),
          source: 'A1',
          cloudConsent: true,
          metadata: {'fixture': true}).confirmConsumption(.5);
      await data.save(original);
      await open(tester, data);
      await visible(tester, field('Fat g (optional)'));
      expect(
          tester
              .widget<TextFormField>(field('Fat g (optional)'))
              .controller!
              .text,
          '6.72');
      if (action == 'rename') {
        await visible(tester, field('Meal name'), delta: -180);
        await tester.enterText(field('Meal name'), 'Renamed meal');
      } else if (action == 'change kcal') {
        await visible(tester, field('Calories (kcal)'), delta: -180);
        await tester.enterText(field('Calories (kcal)'), '300');
      } else if (action == 'clear fat') {
        await tester.enterText(field('Fat g (optional)'), '');
      }
      await visible(tester, find.text('Save meal'));
      await tester.tap(find.text('Save meal'));
      await tester.pumpAndSettle();
      expect(find.text('SCAN'), findsOneWidget);
      expect(find.text('Meal estimate'), findsNothing);
      expect(tester.takeException(), isNull);
      final saved = (await data.load()).single;
      expect(saved.served!.fatG, action == 'clear fat' ? isNull : artifact);
      expect(saved.served!.proteinG, 9.28);
      expect(saved.served!.carbsG, 33.6);
      expect(saved.analysis, original.analysis);
      expect(saved.metadata, original.metadata);
      expect(saved.cloudConsent, isTrue);
      expect(saved.source, action == 'untouched' ? 'A1' : 'manual_correction');
      expect(saved.consumedFraction,
          action == 'change kcal' || action == 'clear fat' ? isNull : .5);
      expect(saved.served!.kcal, action == 'change kcal' ? 300 : 232);
    });
  }
  for (final entry
      in <double, String>{.0035: '0.0035', 1e-10: '1.0e-10'}.entries) {
    testWidgets(
        'tiny positive ${entry.key} retains magnitude and exact saved value',
        (tester) async {
      final data = await store();
      await data.save(Tier1Meal(
              id: 'tiny',
              capturedAt: DateTime.utc(2026, 11, 8),
              name: 'Floating meal',
              served: nutrients(fat: entry.key),
              source: 'A1')
          .confirmConsumption(1));
      await open(tester, data);
      await visible(tester, field('Fat g (optional)'));
      expect(
          tester
              .widget<TextFormField>(field('Fat g (optional)'))
              .controller!
              .text,
          entry.value);
      await visible(tester, find.text('Save meal'));
      await tester.tap(find.text('Save meal'));
      await tester.pumpAndSettle();
      expect(find.text('SCAN'), findsOneWidget);
      expect(find.text('Meal estimate'), findsNothing);
      final saved = (await data.load()).single;
      expect(saved.served!.fatG, entry.key);
      expect(saved.consumedFraction, 1);
      expect(saved.source, 'A1');
    });
  }
  testWidgets(
      'fresh cloud fill is readable and unchanged save keeps original analysis',
      (tester) async {
    final data = await store();
    await data.save(Tier1Meal(
        id: 'cloud',
        capturedAt: DateTime.utc(2026, 11, 8),
        name: 'Floating meal',
        photoPath: '/tier1-widget-only-missing-photo.jpg',
        source: 'photo'));
    final cloud = _Cloud();
    await open(tester, data, cloud: cloud, editTotals: false);
    await visible(tester, find.text('Estimate photo'));
    await tester.tap(find.text('Estimate photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send photo'));
    await tester.pumpAndSettle();
    expect(cloud.calls, 1);
    await tester.tap(find.byTooltip('Edit totals'));
    await tester.pumpAndSettle();
    await visible(tester, field('Fat g (optional)'));
    expect(
        tester
            .widget<TextFormField>(field('Fat g (optional)'))
            .controller!
            .text,
        '6.72');
    await visible(tester, find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(find.text('SCAN'), findsOneWidget);
    expect(find.text('Meal estimate'), findsNothing);
    final saved = (await data.load()).single;
    expect(saved.served!.fatG, artifact);
    expect(saved.source, 'A1');
    expect(saved.analysis, analysis());
  });
}
