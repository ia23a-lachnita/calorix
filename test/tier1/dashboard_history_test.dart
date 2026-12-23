import 'package:calorix/features/tier1/dashboard_history.dart';
import 'package:calorix/core/theme/app_colors.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/targets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pumpHistory(
  WidgetTester tester, {
  required List<Tier1Meal> meals,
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
              body: DashboardHistory(
                  meals: meals,
                  now: DateTime(2026, 7, 15),
                  targets: targets,
                  onOpenMeal: (_) {})))));
}

void main() {
  testWidgets('History period controls align left in a segmented card toggle',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15),
        served: Tier1Nutrients(kcal: 500, proteinG: 30, carbsG: 60, fatG: 15));
    await _pumpHistory(tester, meals: [meal]);

    final content =
        tester.getRect(find.byKey(const Key('history-calendar-content')));
    final title = tester.getRect(find.text('THIS WEEK'));
    expect(title.left, closeTo(content.left, 0.5));

    final toggle =
        tester.getRect(find.byKey(const Key('history-period-toggle')));
    final week = find.byKey(const Key('history-mode-week'));
    final month = find.byKey(const Key('history-mode-month'));
    expect(tester.getSize(week).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(month).height, greaterThanOrEqualTo(44));
    expect(toggle.contains(tester.getRect(week).center), isTrue);
    expect(toggle.contains(tester.getRect(month).center), isTrue);
    expect(
        tester.getRect(month).left, closeTo(tester.getRect(week).right, 0.5));
  });

  testWidgets('History day log heading aligns with recent meals',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15),
        served: Tier1Nutrients(kcal: 500));
    await _pumpHistory(tester, meals: [meal]);

    final dayLog = tester.getRect(find.text('Day log'));
    final recentMeals = tester.getRect(find.text('Recent meals'));
    expect(dayLog.left, closeTo(recentMeals.left, 0.5));
  });

  testWidgets('History macro averages fill the card as equal-width tiles',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15),
        served: Tier1Nutrients(kcal: 500, proteinG: 30, carbsG: 60, fatG: 15));
    await _pumpHistory(tester, meals: [meal]);

    final content =
        tester.getRect(find.byKey(const Key('history-average-content')));
    final tiles = [
      for (final name in ['Protein', 'Carbs', 'Fat'])
        tester.getRect(find.byKey(Key('history-macro-tile-$name')))
    ];
    for (final tile in tiles) {
      expect(tile.width, closeTo(tiles.first.width, 0.5));
    }
    expect(tiles.first.left, closeTo(content.left, 0.5));
    expect(tiles.last.right, closeTo(content.right, 0.5));

    final label = tester
        .widget<Text>(find.byKey(const Key('history-macro-label-Protein')));
    final amount = tester
        .widget<Text>(find.byKey(const Key('history-macro-text-Protein')));
    final spans = (amount.textSpan! as TextSpan).children!.cast<TextSpan>();
    expect(amount.textSpan!.toPlainText(), '30 g/day');
    expect(label.style!.fontSize, lessThan(amount.style!.fontSize!));
    expect(amount.style!.fontWeight, FontWeight.w600);
    expect(spans.last.style!.fontSize, lessThan(amount.style!.fontSize!));
  });

  testWidgets('History trend preserves gaps and labels the calorie target',
      (tester) async {
    final meals = [
      Tier1Meal(
          id: 'mon',
          name: 'Monday',
          capturedAt: DateTime(2026, 7, 13),
          served: Tier1Nutrients(kcal: 500)),
      Tier1Meal(
          id: 'wed',
          name: 'Wednesday',
          capturedAt: DateTime(2026, 7, 15),
          served: Tier1Nutrients(kcal: 1500)),
    ];
    await _pumpHistory(tester,
        meals: meals,
        targets:
            const Tier1Targets(kcal: 2000, proteinG: 100, carbsG: 200, fatG: 50));

    final chart = tester
        .widget<CustomPaint>(find.byKey(const Key('history-trend-chart')));
    final dynamic painter = chart.painter;
    expect(painter.values, [500.0, null, 1500.0, null, null, null, null]);
    expect(painter.target, 2000.0);
    expect(find.text('2000 kcal'), findsOneWidget);
  });

  testWidgets('History target share pill shows the share and carries semantics',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final meal = Tier1Meal(
        id: 'one',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15),
        served: Tier1Nutrients(kcal: 400));
    await _pumpHistory(tester, meals: [meal]);

    final pill = find.byKey(const Key('history-average-progress'));
    expect(pill, findsOneWidget);
    expect(find.descendant(of: pill, matching: find.text('17% of target')),
        findsOneWidget);
    expect(tester.getSemantics(pill).value, '17%');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    semantics.dispose();
  });

  testWidgets('History hides the target share without nutrition data',
      (tester) async {
    await _pumpHistory(tester, meals: const []);

    expect(find.byKey(const Key('history-average-progress')), findsNothing);
    expect(find.textContaining('% of target'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('History day rows show macros, kcal and ring percentage',
      (tester) async {
    final meals = [
      Tier1Meal(
          id: 'one',
          name: 'Breakfast',
          capturedAt: DateTime(2026, 7, 15, 8),
          served:
              Tier1Nutrients(kcal: 400, proteinG: 20, carbsG: 40, fatG: 10)),
      Tier1Meal(
          id: 'two',
          name: 'Lunch',
          capturedAt: DateTime(2026, 7, 15, 12),
          served: Tier1Nutrients(kcal: 200, proteinG: 10, carbsG: 20, fatG: 5)),
      Tier1Meal(
          id: 'three',
          name: 'Saved photo',
          capturedAt: DateTime(2026, 7, 14, 12)),
    ];
    await _pumpHistory(tester,
        meals: meals,
        targets:
            const Tier1Targets(kcal: 1200, proteinG: 100, carbsG: 100, fatG: 100));

    final row = find.byKey(const Key('history-day-row-2026-07-15'));
    expect(find.descendant(of: row, matching: find.text('2 meals')),
        findsOneWidget);
    expect(
        find.descendant(of: row, matching: find.text('30g')), findsOneWidget);
    expect(
        find.descendant(of: row, matching: find.text('60g')), findsOneWidget);
    expect(
        find.descendant(of: row, matching: find.text('15g')), findsOneWidget);

    for (final (name, color) in [
      ('Protein', AppColors.protein),
      ('Carbs', AppColors.carbs),
      ('Fat', AppColors.fat),
    ]) {
      final dot = tester.widget<Container>(
          find.byKey(Key('history-day-macro-dot-2026-07-15-$name')));
      expect((dot.decoration! as BoxDecoration).color, color);
    }

    final kcal = tester
        .widget<Text>(find.byKey(const Key('history-day-kcal-2026-07-15')));
    expect(kcal.data, '600 kcal');
    expect(kcal.style!.fontWeight, FontWeight.w600);
    final percent = tester
        .widget<Text>(find.byKey(const Key('history-day-percent-2026-07-15')));
    expect(percent.data, '50');
    expect(tester.getSize(row).height, lessThan(68));

    expect(
        tester
            .widget<Text>(find.byKey(const Key('history-day-kcal-2026-07-14')))
            .data,
        '— kcal');
    expect(
        tester
            .widget<Text>(
                find.byKey(const Key('history-day-percent-2026-07-14')))
            .data,
        '—');
  });

  testWidgets('History week strip keeps an empty ring for days without data',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one',
        name: 'Lunch',
        capturedAt: DateTime(2026, 7, 15),
        served: Tier1Nutrients(kcal: 500));
    await _pumpHistory(tester, meals: [meal]);

    final empty = tester.widget<CircularProgressIndicator>(
        find.byKey(const Key('history-week-ring-2026-07-14')));
    expect(empty.value, 0);
    expect(empty.backgroundColor, isNotNull);
    final logged = tester.widget<CircularProgressIndicator>(
        find.byKey(const Key('history-week-ring-2026-07-15')));
    expect(logged.value, greaterThan(0));
    expect(logged.backgroundColor, empty.backgroundColor);
  });

  testWidgets('History shows the real share for a day over the target',
      (tester) async {
    await _pumpHistory(tester,
        meals: [
          Tier1Meal(
              id: 'one',
              name: 'Feast',
              capturedAt: DateTime(2026, 7, 15),
              served: Tier1Nutrients(kcal: 3000))
        ],
        targets:
            const Tier1Targets(kcal: 2000, proteinG: 100, carbsG: 200, fatG: 50));
    final percent = tester.widget<Text>(
        find.byKey(const Key('history-day-percent-2026-07-15')));
    expect(percent.data, '150');
  });

  testWidgets('History names the period buttons and the chosen one',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpHistory(tester, meals: []);
    expect(tester.getSemantics(find.bySemanticsLabel('Week view')),
        isSemantics(isButton: true, isSelected: true, hasTapAction: true));
    expect(tester.getSemantics(find.bySemanticsLabel('Month view')),
        isSemantics(isButton: true, isSelected: false, hasTapAction: true));
    semantics.dispose();
  });

  testWidgets('History month marks a logged day without nutrition',
      (tester) async {
    await _pumpHistory(tester, meals: [
      Tier1Meal(id: 'one', name: 'Snack', capturedAt: DateTime(2026, 7, 15))
    ]);
    await tester.tap(find.byKey(const Key('history-mode-month')));
    await tester.pumpAndSettle();
    final scheme =
        Theme.of(tester.element(find.text('Day log'))).colorScheme;
    final marked = tester.widgetList<Container>(find.byType(Container)).where(
        (c) =>
            c.constraints?.maxWidth == 4 &&
            (c.decoration as BoxDecoration?)?.color == scheme.primary);
    expect(marked, hasLength(1));
  });

  testWidgets('History switches periods and opens a local day and meal',
      (tester) async {
    final meals = [
      Tier1Meal(
          id: 'one',
          name: 'Local porridge',
          capturedAt: DateTime(2026, 7, 15, 10),
          served: Tier1Nutrients(kcal: 500, proteinG: 30),
          consumedFraction: .5),
      Tier1Meal(
          id: 'two',
          name: 'Saved photo',
          capturedAt: DateTime(2026, 7, 15, 12)),
    ];
    Tier1Meal? opened;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: meals,
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (m) => opened = m))));
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('250 kcal'), findsWidgets);
    expect(find.text('—'), findsOneWidget);
    await tester.tap(find.text('M').first);
    await tester.pumpAndSettle();
    expect(find.text('JULY 2026'), findsOneWidget);
    final day = find.byKey(const Key('history-day-row-2026-07-15'));
    await tester.ensureVisible(day);
    await tester.tap(day);
    await tester.pumpAndSettle();
    expect(find.text('Local porridge'), findsOneWidget);
    expect(find.text('Saved photo'), findsOneWidget);
    await tester.tap(find.text('Local porridge'));
    expect(opened?.id, 'one');
  });
  testWidgets('History keeps older local meals directly accessible',
      (tester) async {
    final meal = Tier1Meal(
        id: 'old',
        name: 'Older meal',
        capturedAt: DateTime(2026, 1, 5),
        served: Tier1Nutrients(kcal: 600, proteinG: 20),
        consumedFraction: .5);
    Tier1Meal? opened;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: [meal],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (m) => opened = m))));
    expect(find.text('Older meal'), findsOneWidget);
    await tester.ensureVisible(find.text('Older meal'));
    await tester.tap(find.text('Older meal'));
    expect(opened?.id, 'old');
  });
  testWidgets('Past week is labeled and empty day keeps recent meals visible',
      (tester) async {
    final meal = Tier1Meal(
        id: 'old', name: 'Old meal', capturedAt: DateTime(2026, 1, 5));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: [meal],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {}))));
    await tester.tap(find.byTooltip('Previous period'));
    await tester.pumpAndSettle();
    expect(find.text('THIS WEEK'), findsNothing);
    expect(find.text('Old meal'), findsOneWidget);
    await tester.tap(find.text('6').first);
    await tester.pumpAndSettle();
    expect(find.text('Old meal'), findsOneWidget);
  });

  testWidgets('History day details expand with reduced-motion-aware sizing',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one',
        name: 'Local porridge',
        capturedAt: DateTime(2026, 7, 15, 10),
        served: Tier1Nutrients(kcal: 500));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: [meal],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {}))));

    final detail = find.byKey(const Key('history-day-details-2026-07-15'));
    expect(detail, findsOneWidget);
    expect(tester.getSize(detail).height, 0);
    final row = find.byKey(const Key('history-day-row-2026-07-15'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final midHeight = tester.getSize(detail).height;
    expect(midHeight, greaterThan(0));
    expect(find.text('Local porridge'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.getSize(detail).height, greaterThan(midHeight));

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: DashboardHistory(
                    meals: [meal],
                    now: DateTime(2026, 7, 15),
                    targets: Tier1Targets.defaults,
                    onOpenMeal: (_) {})))));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pump();
    expect(find.text('Local porridge'), findsOneWidget);
    expect(find.byType(AnimatedSize), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('History week and month calendar height transitions smoothly',
      (tester) async {
    final meal = Tier1Meal(
        id: 'one', name: 'Local meal', capturedAt: DateTime(2026, 7, 15));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: [meal],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {}))));
    final calendar = find.byKey(const Key('history-calendar-grid'));
    expect(calendar, findsOneWidget);
    final weekHeight = tester.getSize(calendar).height;
    await tester.tap(find.text('M').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final midHeight = tester.getSize(calendar).height;
    await tester.pumpAndSettle();
    final monthHeight = tester.getSize(calendar).height;
    expect(monthHeight, greaterThan(weekHeight));
    expect(midHeight, greaterThan(weekHeight));
    expect(midHeight, lessThan(monthHeight));
  });

  testWidgets('History period label switches without stale semantics',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
                meals: const [],
                now: DateTime(2026, 7, 15),
                targets: Tier1Targets.defaults,
                onOpenMeal: (_) {}))));
    final title = find.byKey(const Key('history-period-title'));
    expect(tester.getSemantics(title).label, 'THIS WEEK');
    final previous = tester.widget<IconButton>(find.byType(IconButton).first);
    previous.onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('JUL 6 – JUL 12, 2026'), findsOneWidget);
    expect(tester.getSemantics(title).label, 'JUL 6 – JUL 12, 2026');
    await tester.pumpAndSettle();
    expect(find.text('THIS WEEK'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'History period chart and macros transition with current semantics',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final meals = [
      Tier1Meal(
          id: 'week',
          name: 'Week',
          capturedAt: DateTime(2026, 7, 15),
          served: Tier1Nutrients(kcal: 100, proteinG: 0)),
      Tier1Meal(
          id: 'month',
          name: 'Month',
          capturedAt: DateTime(2026, 7, 1),
          served: Tier1Nutrients(kcal: 300, proteinG: 20)),
    ];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DashboardHistory(
      meals: meals,
      now: DateTime(2026, 7, 15),
      targets: Tier1Targets.defaults,
      onOpenMeal: (_) {},
    ))));
    await tester.tap(find.text('M').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final chart = find.byKey(const Key('history-trend-transition'));
    expect(find.descendant(of: chart, matching: find.byType(CustomPaint)),
        findsNWidgets(2));
    final protein = find.byKey(const Key('history-macro-value-Protein'));
    expect(find.descendant(of: protein, matching: find.text('0 g/day')),
        findsOneWidget);
    expect(find.descendant(of: protein, matching: find.text('10 g/day')),
        findsOneWidget);
    expect(tester.getSemantics(protein).label, 'Protein: 10 g/day');
    await tester.pumpAndSettle();
    expect(find.descendant(of: chart, matching: find.byType(CustomPaint)),
        findsOneWidget);
    expect(find.descendant(of: protein, matching: find.text('0 g/day')),
        findsNothing);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets(
      'History chart and missing macros switch immediately with reduced motion',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: DashboardHistory(
          meals: const [],
          now: DateTime(2026, 7, 15),
          targets: Tier1Targets.defaults,
          onOpenMeal: (_) {}),
    ))));
    await tester.tap(find.text('M').first);
    await tester.pump();
    await tester.pump();
    final chart = find.byKey(const Key('history-trend-transition'));
    expect(find.descendant(of: chart, matching: find.byType(CustomPaint)),
        findsOneWidget);
    final protein = find.byKey(const Key('history-macro-value-Protein'));
    expect(find.descendant(of: protein, matching: find.text('— g/day')),
        findsOneWidget);
    expect(tester.getSemantics(protein).label, 'Protein: — g/day');
    expect(tester.takeException(), isNull);
  });
  testWidgets('History target share follows the selected period',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final meals = [
      Tier1Meal(
          id: 'week',
          name: 'Week',
          capturedAt: DateTime(2026, 7, 15),
          served: Tier1Nutrients(kcal: 100)),
      Tier1Meal(
          id: 'month',
          name: 'Month',
          capturedAt: DateTime(2026, 7, 1),
          served: Tier1Nutrients(kcal: 300)),
    ];
    await _pumpHistory(tester, meals: meals);

    final pill = find.byKey(const Key('history-average-progress'));
    expect(find.descendant(of: pill, matching: find.text('4% of target')),
        findsOneWidget);
    expect(tester.getSemantics(pill).value, '4%');
    await tester.tap(find.text('M').first);
    await tester.pumpAndSettle();
    expect(find.descendant(of: pill, matching: find.text('8% of target')),
        findsOneWidget);
    expect(tester.getSemantics(pill).value, '8%');
    expect(find.byType(LinearProgressIndicator), findsNothing);
    semantics.dispose();
  });
}
