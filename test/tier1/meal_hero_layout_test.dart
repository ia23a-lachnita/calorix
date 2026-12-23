import 'dart:io';

import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/meal_photo.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/targets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';

class _Store extends Tier1MealStore {
  _Store(this.meal) : super(Directory('.'));
  final Tier1Meal meal;
  @override
  Future<List<Tier1Meal>> load() async => [meal];
}

const _photoPath =
    'docs/design-handoff/placeholder-app/assets/food/chicken_rice_bowl_square.jpg';

Map<String, dynamic> _analysis() {
  Map<String, dynamic> component(
          String name, double mass, Map<String, dynamic> nutrients) =>
      {
        'name': name,
        'massG': mass,
        'preparation': 'fixture',
        'assumptions': <String>[],
        'nutrients': nutrients,
        'source': {'kind': 'unverified_vlm_estimate', 'recordId': null},
      };
  return {
    'schemaVersion': 1,
    'mealName': 'Chicken rice bowl',
    'totals': {'kcal': 459.0, 'proteinG': 44.4, 'carbsG': 56.1, 'fatG': 5.1},
    'components': [
      component('Chicken breast', 120,
          {'kcal': 198.0, 'proteinG': 37.2, 'carbsG': 0.0, 'fatG': 4.3}),
      component('White rice', 180,
          {'kcal': 234.0, 'proteinG': 4.9, 'carbsG': 50.8, 'fatG': 0.5}),
      component('Broccoli', 80,
          {'kcal': 27.0, 'proteinG': 2.3, 'carbsG': 5.3, 'fatG': 0.3}),
    ],
    'ambiguities': <String>[],
    'question': null,
    'provenance': {
      'model': 'fixture-only',
      'promptSha256': 'fixture-original',
      'catalogVersion': 'fixture',
    },
    'rawInventory': {'fixture': true, 'original': true},
  };
}

Tier1Meal _photoMeal(
        {String name = 'Chicken rice bowl', double? consumedFraction}) =>
    Tier1Meal(
      id: 'photo-layout',
      name: name,
      capturedAt: DateTime(2026, 11, 22),
      photoPath: _photoPath,
      source: 'photo',
      cloudConsent: true,
      analysis: _analysis(),
      served:
          Tier1Nutrients(kcal: 459, proteinG: 44.4, carbsG: 56.1, fatG: 5.1),
      consumedFraction: consumedFraction,
      revision: 1,
    );

Future<void> _openPhotoMeal(WidgetTester tester, Tier1Meal meal,
    {Size size = const Size(402, 874), double textScale = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester
      .pumpWidget(Tier1App(store: _Store(meal), camera: FakeCameraService()));
  await tester.pumpAndSettle();
  await tester.tap(find.text('History'));
  await tester.pumpAndSettle();
  await openSavedMeal(tester, meal.name);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'scrolled photo controls become an opaque page-coloured bar with the meal name',
      (tester) async {
    final meal = _photoMeal();
    await _openPhotoMeal(tester, meal);
    const barKey = ValueKey('meal-scroll-bar');
    expect(find.byKey(barKey), findsNothing);

    // The bar arrives just before the details reach the round buttons.
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    position.jumpTo(160);
    await tester.pumpAndSettle();
    expect(find.byKey(barKey), findsNothing);
    position.jumpTo(166);
    await tester.pumpAndSettle();
    expect(find.byKey(barKey), findsOneWidget);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byKey(barKey), findsNothing);

    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pumpAndSettle();

    final bar = find.byKey(barKey);
    expect(bar, findsOneWidget);
    final material = tester.widget<Material>(bar);
    expect(
        material.color, Theme.of(tester.element(bar)).scaffoldBackgroundColor);
    expect(material.color!.a, 1);
    expect(tester.getRect(bar).top, 0);
    expect(tester.getSize(bar).width, 402);
    expect(tester.getSize(bar).height, greaterThanOrEqualTo(44));
    expect(find.descendant(of: bar, matching: find.text(meal.name)),
        findsOneWidget);
    for (final label in ['Back', 'Export meal', 'Delete meal']) {
      expect(find.descendant(of: bar, matching: find.byTooltip(label)),
          findsOneWidget);
    }
  });

  testWidgets('the solid bar clears when the page no longer scrolls',
      (tester) async {
    await _openPhotoMeal(tester, _photoMeal());
    const barKey = ValueKey('meal-scroll-bar');
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.byKey(barKey), findsOneWidget);
    tester.view.physicalSize = const Size(402, 6000);
    await tester.pumpAndSettle();
    expect(find.byKey(barKey), findsNothing);
    expect(find.byTooltip('Delete meal'), findsOneWidget);
  });

  testWidgets('a half-eaten meal keeps the eaten amount in the captions',
      (tester) async {
    await _openPhotoMeal(tester, _photoMeal(consumedFraction: .5));
    final percent = (22.2 / Tier1Targets.defaults.proteinG * 100).round();
    expect(find.text('22 g eaten · $percent% of protein target'),
        findsOneWidget);
  });

  testWidgets(
      'summary uses a compact outlined Edit button with totals semantics',
      (tester) async {
    await _openPhotoMeal(tester, _photoMeal());
    final tooltip = find.byTooltip('Edit totals');
    expect(tooltip, findsOneWidget);
    expect(find.text('Edit totals'), findsNothing);
    expect(find.text('Edit'), findsOneWidget);
    final button =
        find.descendant(of: tooltip, matching: find.byType(OutlinedButton));
    expect(button, findsOneWidget);
    expect(tester.getSize(button).width, lessThan(120));

    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(
        tester.getSemantics(find.bySemanticsLabel('Edit totals')),
        isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true));
    semantics.dispose();

    final name = tester.widget<Text>(find.text('Chicken rice bowl'));
    expect(name.maxLines, 4);
    expect(name.overflow, TextOverflow.ellipsis);
  });

  testWidgets('macro captions show only the share and align with their bars',
      (tester) async {
    await _openPhotoMeal(tester, _photoMeal());
    final proteinPercent =
        (44.4 / Tier1Targets.defaults.proteinG * 100).round();
    final caption = find.text('$proteinPercent% of protein target');
    expect(caption, findsOneWidget);
    expect(find.textContaining('g eaten'), findsNothing);
    expect(
        tester.getTopLeft(caption).dx,
        closeTo(
            tester
                .getTopLeft(
                    find.byKey(const ValueKey('meal-summary-progress-Protein')))
                .dx,
            .1));
  });

  testWidgets('summary keeps distinct spacing around the estimate group',
      (tester) async {
    await _openPhotoMeal(tester, _photoMeal());
    final macros = find.byKey(const ValueKey('meal-summary-macros'));
    expect(macros, findsOneWidget);
    expect(tester.getTopLeft(find.text('Meal estimate')).dy,
        closeTo(tester.getBottomLeft(macros).dy + 24, .1));

    final estimateButton = find.ancestor(
        of: find.text('Estimate photo'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton));
    final done = find.widgetWithText(OutlinedButton, 'Done');
    expect(estimateButton, findsOneWidget);
    expect(done, findsOneWidget);
    expect(tester.getTopLeft(done).dy,
        closeTo(tester.getBottomLeft(estimateButton).dy + 16, .1));
  });

  testWidgets(
      'saved meal stays usable at 360 px with 2x text and correction targets align',
      (tester) async {
    final meal = _photoMeal(
        name: 'Teriyaki Chicken with White Rice and Steamed Broccoli');
    await _openPhotoMeal(tester, meal,
        size: const Size(360, 800), textScale: 2);
    final name = tester.widget<Text>(find.text(meal.name));
    expect(name.maxLines, 4);
    expect(name.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Edit totals'), findsOneWidget);

    await tester.scrollUntilVisible(
        find.byTooltip('Edit portion for Chicken breast'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final foodText = find.byWidgetPredicate((widget) =>
        widget is Text &&
        (widget.data ?? widget.textSpan?.toPlainText() ?? '')
            .startsWith('Chicken breast · 120 g ·'));
    expect(foodText, findsOneWidget);
    final foodLeft = tester.getTopLeft(foodText).dx;
    const controls = {
      'Edit portion for Chicken breast': 'Edit portion',
      'Change food for Chicken breast': 'Change food',
    };
    for (final entry in controls.entries) {
      final button = find.descendant(
          of: find.byTooltip(entry.key), matching: find.byType(TextButton));
      expect(button, findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      expect(
          tester
              .getTopLeft(
                  find.descendant(of: button, matching: find.text(entry.value)))
              .dx,
          closeTo(foodLeft, .1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'photo detail uses a full-width hero and preserves the entire image',
      (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final meal = Tier1Meal(
        id: 'hero',
        name: 'Meal',
        capturedAt: DateTime(2026, 11, 22),
        photoPath:
            'docs/design-handoff/placeholder-app/assets/food/chicken_rice_bowl_square.jpg',
        served: Tier1Nutrients(kcal: 200, proteinG: 40, carbsG: 30, fatG: 10),
        consumedFraction: .5,
        revision: 1);
    await tester
        .pumpWidget(Tier1App(store: _Store(meal), camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Meal');
    await tester.pumpAndSettle();
    final hero = find.byType(MealPhotoPreview);
    expect(tester.getRect(hero).left, 0);
    expect(tester.getSize(hero).width, 402);
    for (final label in ['Back', 'Export meal', 'Delete meal']) {
      final control = find.byTooltip(label);
      expect(control, findsOneWidget);
      expect(tester.getRect(hero).contains(tester.getCenter(control)), isTrue,
          reason: '$label should overlay the photo');
    }
    final proteinPercent = (20 / Tier1Targets.defaults.proteinG * 100).round();
    expect(find.text('Calories in serving'), findsOneWidget);
    expect(find.text('40 g served'), findsOneWidget);
    expect(find.text('20 g eaten · $proteinPercent% of protein target'),
        findsOneWidget);
    expect(tester.getTopLeft(find.text('Meal').last).dy,
        lessThan(tester.getTopLeft(find.text('Estimate photo')).dy));
    expect(
        tester
            .getSemantics(find.text('Meal estimate'))
            .getSemanticsData()
            .flagsCollection
            .isHeader,
        isTrue);
    final image = tester
        .widget<Image>(find.descendant(of: hero, matching: find.byType(Image)));
    expect(image.fit, BoxFit.contain);
    await tester.tap(find.byTooltip('View full photo'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(MealPhotoPreview), findsNothing);
    expect(find.byTooltip('Back'), findsNothing);
  });
  testWidgets(
      'detail uses changed daily target and stays usable with large text',
      (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final meal = Tier1Meal(
        id: 'target',
        name: 'Target meal',
        capturedAt: DateTime(2026, 11, 22),
        photoPath:
            'docs/design-handoff/placeholder-app/assets/food/chicken_rice_bowl_square.jpg',
        served: Tier1Nutrients(kcal: 200, proteinG: 40),
        consumedFraction: .5,
        revision: 1);
    await tester
        .pumpWidget(Tier1App(store: _Store(meal), camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    final change = find.text('Change targets');
    await tester.scrollUntilVisible(change, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(change);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Protein (g)'), '100');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save targets'));
    await tester.tap(find.text('Save targets'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Target meal');
    await tester.pumpAndSettle();
    expect(find.text('20 g eaten · 20% of protein target'), findsOneWidget);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
    expect(find.byTooltip('Delete meal').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
