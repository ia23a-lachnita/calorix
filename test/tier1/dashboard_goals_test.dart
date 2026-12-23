import 'package:calorix/features/tier1/dashboard_goals.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/targets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pumpGoals(
  WidgetTester tester, {
  Tier1Targets targets = Tier1Targets.defaults,
  double width = 402,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width * 2, 874 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
          data: MediaQueryData(
              size: Size(width, 874), textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
              body: DashboardGoals(
                  targets: targets,
                  now: DateTime(2026, 7, 15),
                  onEdit: () {})))));
}

void main() {
  testWidgets('Goals macro target tiles fill the card equally', (tester) async {
    await _pumpGoals(tester);

    final content =
        tester.getRect(find.byKey(const Key('tier1-goals-macros-content')));
    final tiles = [
      for (final name in ['Protein', 'Carbs', 'Fat'])
        tester.getRect(find.byKey(Key('tier1-goals-tile-$name')))
    ];
    for (final tile in tiles) {
      expect(tile.width, closeTo(tiles.first.width, 0.5));
    }
    expect(tiles.first.left, closeTo(content.left, 0.5));
    expect(tiles.last.right, closeTo(content.right, 0.5));
  });

  testWidgets('Goals macro split uses calorie weights and totals 100 percent',
      (tester) async {
    await _pumpGoals(tester,
        targets:
            const Tier1Targets(kcal: 2000, proteinG: 25, carbsG: 50, fatG: 25));

    expect(find.byKey(const Key('tier1-goals-macro-split')), findsOneWidget);
    final percentages = tester
        .widget<Text>(find.byKey(const Key('tier1-goals-macro-percentages')));
    expect(percentages.data, '19% / 38% / 43%');
    final values = RegExp(r'(\d+)%')
        .allMatches(percentages.data!)
        .map((match) => int.parse(match.group(1)!));
    expect(values.reduce((a, b) => a + b), 100);
  });

  testWidgets('Goals hides the macro split when all targets are zero',
      (tester) async {
    await _pumpGoals(tester,
        targets: const Tier1Targets(kcal: 0, proteinG: 0, carbsG: 0, fatG: 0));

    expect(find.byKey(const Key('tier1-goals-macro-split')), findsNothing);
    expect(
        find.byKey(const Key('tier1-goals-macro-percentages')), findsNothing);
    expect(find.textContaining('% /'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Goals calorie action aligns left and redundant copy is removed',
      (tester) async {
    await _pumpGoals(tester);

    final calories =
        tester.getRect(find.byKey(const Key('tier1-goals-kcal-target')));
    final adjust = find.byKey(const Key('tier1-goals-adjust-calories'));
    expect(tester.getRect(adjust).left, closeTo(calories.left, 0.5));
    expect(
        tester
            .getRect(
                find.descendant(of: adjust, matching: find.byIcon(Icons.tune)))
            .left,
        closeTo(calories.left, 0.5));
    expect(find.text('Your daily target'), findsNothing);

    final heading = tester.getRect(find.text('MACRO TARGETS'));
    final split =
        tester.getRect(find.byKey(const Key('tier1-goals-macro-split')));
    expect(split.top - heading.bottom, lessThanOrEqualTo(12));
  });

  testWidgets('Goals shows saved targets and opens the existing editor',
      (tester) async {
    var edits = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardGoals(
                targets: Tier1Targets.defaults,
                now: DateTime(2026, 7, 15),
                onEdit: () => edits++))));
    expect(find.text('Goals'), findsOneWidget);
    expect(find.text('2400'), findsOneWidget);
    await tester.tap(find.text('Adjust'));
    expect(edits, 1);
    await tester.tap(find.text('Daily targets'));
    await tester.pumpAndSettle();
    expect(find.text('Daily targets'), findsNWidgets(2));
    await tester.tap(find.text('Daily targets').last);
    await tester.pumpAndSettle();
  });

  testWidgets('Goals period summary resizes without duplicate period content',
      (tester) async {
    final meal = Tier1Meal(
        id: 'meal',
        name: 'Lunch',
        capturedAt: DateTime(2026, 6, 15),
        served: Tier1Nutrients(kcal: 400));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardGoals(
                targets: Tier1Targets.defaults,
                meals: [meal],
                now: DateTime(2026, 7, 15),
                onEdit: () {}))));
    expect(find.textContaining('Today:'), findsOneWidget);
    final summary = find.byKey(const Key('tier1-goals-period-summary'));
    expect(summary, findsOneWidget);
    final dailyHeight = tester.getSize(summary).height;
    await tester.tap(find.text('Daily targets'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('June 2026').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final midHeight = tester.getSize(summary).height;
    expect(find.text('LOGGED IN THIS PERIOD'), findsOneWidget);
    await tester.pumpAndSettle();
    final monthHeight = tester.getSize(summary).height;
    expect(monthHeight, greaterThan(dailyHeight));
    expect(midHeight, greaterThan(dailyHeight));
    expect(midHeight, lessThan(monthHeight));
  });

  testWidgets('Goals target values switch with one final semantics value',
      (tester) async {
    Widget page(Tier1Targets targets) => MaterialApp(
        home: Scaffold(
            body: DashboardGoals(
                targets: targets, now: DateTime(2026, 7, 15), onEdit: () {})));
    await tester.pumpWidget(page(Tier1Targets.defaults));
    final kcal = find.byKey(const Key('tier1-goals-kcal-target'));
    expect(tester.getSemantics(kcal).label, '2400 kilocalorie daily target');
    final changed = Tier1Targets(
        kcal: Tier1Targets.defaults.kcal + 100,
        proteinG: Tier1Targets.defaults.proteinG + 10,
        carbsG: Tier1Targets.defaults.carbsG,
        fatG: Tier1Targets.defaults.fatG);
    await tester.pumpWidget(page(changed));
    await tester.pump(const Duration(milliseconds: 60));
    expect(
        tester.widgetList<Text>(
            find.descendant(of: kcal, matching: find.byType(Text))),
        hasLength(2));
    expect(tester.getSemantics(kcal).label, '2500 kilocalorie daily target');
    await tester.pumpAndSettle();
    expect(
        tester.widgetList<Text>(
            find.descendant(of: kcal, matching: find.byType(Text))),
        hasLength(1));
  });
}
