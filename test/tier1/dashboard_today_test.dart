import 'package:calorix/features/tier1/dashboard_today.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/targets.dart';
import 'package:calorix/shared/widgets/macro_ring.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Today shows percentages, over target and consumed meal macros',
      (tester) async {
    final meal = Tier1Meal(
        id: 'a',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15, 12, 30),
        served: Tier1Nutrients(kcal: 600, proteinG: 60, fatG: 20),
        consumedFraction: .5);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardToday(
                meals: [meal],
                now: DateTime(2026, 7, 15),
                targets: const Tier1Targets(
                    kcal: 200, proteinG: 20, carbsG: 0, fatG: 20),
                onOpenMeal: (_) {},
                onEditTargets: () {}))));
    expect(find.text('150%'), findsOneWidget);
    expect(find.byKey(const Key('today-macro-percent-Carbs')), findsNothing);
    expect(find.text('100 kcal over'), findsOneWidget);
    expect(find.text('30g'), findsOneWidget);
    expect(find.text('10g'), findsOneWidget);
    expect(find.text('0g'), findsNothing);
    expect(find.textContaining('confidence'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Protein 30 grams')), findsOneWidget);
    // The amount stays beside its target at the right of the row.
    final name = tester.getRect(find.text('Protein'));
    final value =
        tester.getRect(find.byKey(const Key('today-macro-value-Protein')));
    final target = tester.getRect(find.text('/ 20 g').first);
    expect(target.left - value.right, lessThan(12));
    expect(value.left - name.right, greaterThan(24));
  });

  testWidgets('a meal without nutrition says so', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardToday(
                meals: [
          Tier1Meal(id: 'a', name: 'Lunch', capturedAt: DateTime(2026, 7, 15))
        ],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {},
                onEditTargets: () {}))));
    expect(find.text('Nutrition not available'), findsOneWidget);
  });

  testWidgets('Today fits at 360 pixels with double text scale',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(
                size: Size(360, 800), textScaler: TextScaler.linear(2)),
            child: Scaffold(
                body: DashboardToday(
                    meals: [
                  Tier1Meal(
                      id: 'a',
                      name: 'A long meal name',
                      capturedAt: DateTime(2026, 7, 15),
                      served: Tier1Nutrients(
                          kcal: 600, proteinG: 60, carbsG: 100, fatG: 20))
                ],
                    now: DateTime(2026, 7, 15),
                    targets: Tier1Targets.defaults,
                    onOpenMeal: (_) {},
                    onEditTargets: () {})))));
    await tester.pumpAndSettle();
    await tester.drag(
        find.byType(SingleChildScrollView).first, const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Today moves between dates and opens local meals',
      (tester) async {
    final meals = [
      Tier1Meal(
          id: 'a',
          name: 'Porridge',
          capturedAt: DateTime(2026, 7, 14),
          served: Tier1Nutrients(kcal: 500),
          consumedFraction: .5),
      Tier1Meal(id: 'b', name: 'Photo', capturedAt: DateTime(2026, 7, 15))
    ];
    Tier1Meal? opened;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardToday(
                meals: meals,
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (m) => opened = m,
                onEditTargets: () {}))));
    expect(find.text('Photo'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    expect(find.text('250'), findsOneWidget);
    await tester.ensureVisible(find.text('Porridge'));
    await tester.tap(find.text('Porridge'));
    expect(opened?.id, 'a');
  });
  testWidgets('Today indicates unknown nutrition and tracks a new current day',
      (tester) async {
    final meals = [
      Tier1Meal(id: 'a', name: 'Photo', capturedAt: DateTime(2026, 7, 15))
    ];
    Widget page(DateTime now) => MaterialApp(
        home: Scaffold(
            body: DashboardToday(
                meals: meals,
                now: now,
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {},
                onEditTargets: () {})));
    await tester.pumpWidget(page(DateTime(2026, 7, 15)));
    expect(find.textContaining('Some nutrition values are unavailable'),
        findsOneWidget);
    await tester.pumpWidget(page(DateTime(2026, 7, 16)));
    expect(find.text('Photo'), findsNothing);
    expect(find.text('Nothing logged yet'), findsOneWidget);
    expect(find.text('Scan your first meal'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing logged on this day.'), findsOneWidget);
    expect(find.text('Scan your first meal'), findsNothing);
  });

  testWidgets('Today macro values animate while semantics expose final totals',
      (tester) async {
    final meals = [
      Tier1Meal(
          id: 'prior',
          name: 'Prior meal',
          capturedAt: DateTime(2026, 7, 14),
          served: Tier1Nutrients(kcal: 300, proteinG: 30)),
      Tier1Meal(
          id: 'today',
          name: 'Today meal',
          capturedAt: DateTime(2026, 7, 15),
          served: Tier1Nutrients(kcal: 100, proteinG: 10)),
    ];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardToday(
                meals: meals,
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {},
                onEditTargets: () {}))));
    final value = find.byKey(const Key('today-macro-value-Protein'));
    expect(value, findsOneWidget);
    final initial = tester
        .widget<Text>(find.descendant(of: value, matching: find.byType(Text)));
    expect(initial.data, equals('10'));
    final initialRing =
        tester.widget<MacroRing>(find.byKey(const Key('today-calorie-ring')));
    expect(initialRing.proteinFraction, closeTo(10 / 170, .001));
    final previous = tester.widget<IconButton>(find.byType(IconButton).first);
    previous.onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(
        tester
            .widget<AnimatedSwitcher>(find.descendant(
                of: value, matching: find.byType(AnimatedSwitcher)))
            .duration,
        const Duration(milliseconds: 220));
    expect(find.text('10'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    expect(tester.getSemantics(value).label, startsWith('Protein: 30 of'));
    final ring =
        tester.widget<MacroRing>(find.byKey(const Key('today-calorie-ring')));
    expect(ring.proteinFraction, greaterThan(10 / 170));
    expect(ring.proteinFraction, lessThan(30 / 170));
    final progress = tester.widget<LinearProgressIndicator>(find.descendant(
        of: find.byKey(const Key('today-macro-progress-Protein')),
        matching: find.byType(LinearProgressIndicator)));
    expect(progress.value, greaterThan(10 / 170));
    expect(progress.value, lessThan(30 / 170));
    expect(
        tester.getSemantics(find.byKey(const Key('today-calorie-total'))).label,
        startsWith('300 kilocalories eaten of'));
    await tester.pumpAndSettle();
    final finalValue = tester
        .widget<Text>(find.descendant(of: value, matching: find.byType(Text)));
    expect(finalValue.data, equals('30'));
    final finalRing =
        tester.widget<MacroRing>(find.byKey(const Key('today-calorie-ring')));
    expect(finalRing.proteinFraction, closeTo(30 / 170, .001));
  });
}
