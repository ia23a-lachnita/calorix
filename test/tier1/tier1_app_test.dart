import 'support/dashboard_navigation.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/shared/services/camera_service.dart';
import '../scan/support/fake_camera_service.dart';

class _MemoryStore extends Tier1MealStore {
  _MemoryStore() : super(Directory('.'));
  final List<Tier1Meal> records = [];
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
  @override
  Future<void> save(Tier1Meal meal) async {
    records.removeWhere((m) => m.id == meal.id);
    records.add(meal.withRevision(meal.revision + 1));
  }
}

class _ThrowingCamera extends FakeCameraService
    implements CameraLifecycleService {
  @override
  Future<void> resume() async => throw StateError('Camera unavailable');
  @override
  Future<void> pause() async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  testWidgets('manual picker searches real foods and opens the 100 gram form',
      (tester) async {
    final store = _MemoryStore();
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsOneWidget);
    expect(find.text('CAMERA-FREE LOGGING'), findsOneWidget);
    expect(
        find.text(
            'Chicken, broilers or fryers, breast, meat only, cooked, roasted'),
        findsOneWidget);
    final search = find.byKey(const ValueKey('manual-food-search'));
    expect(search, findsOneWidget);
    await tester.enterText(search, 'white rice');
    await tester.pumpAndSettle();
    await tester
        .tap(find.text('Rice, white, long-grain, regular, enriched, cooked'));
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsNothing);
    expect(find.widgetWithText(TextFormField, 'Meal name'), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Calories (kcal)'))
            .controller!
            .text,
        '130');
    expect(
        tester
            .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Protein g (optional)'))
            .controller!
            .text,
        '2.69');
    expect(find.textContaining('100 g'), findsWidgets);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.enterText(search, 'olive oil');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Oil, olive, salad or cooking'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Calories (kcal)'))
            .controller!
            .text,
        '884');
  });
  testWidgets('custom food is one tap from picker and saves explicitly',
      (tester) async {
    final store = _MemoryStore();
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create custom food'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'Meal name'), findsOneWidget);
    expect(
        find.widgetWithText(TextFormField, 'Calories (kcal)'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Meal name'), 'Custom lunch');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Calories (kcal)'), '320');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save meal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save meal').hitTestable());
    await tester.pumpAndSettle();
    expect((await store.load()).single.served!.kcal, 320);
    expect(find.text('KCAL EATEN'), findsOneWidget);
  });
  testWidgets('form back returns to picker and close discards the draft',
      (tester) async {
    final store = _MemoryStore();
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('manual-food-search'));
    await tester.enterText(search, 'white rice');
    await tester.pumpAndSettle();
    await tester
        .tap(find.text('Rice, white, long-grain, regular, enriched, cooked'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Calories (kcal)'))
            .controller!
            .text,
        '130');
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create custom food'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(
                find.widgetWithText(TextFormField, 'Calories (kcal)'))
            .controller!
            .text,
        isEmpty);
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Meal name'), 'Discard me');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsOneWidget);
    expect(find.text('Create custom food'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsNothing);
    expect(store.records, isEmpty);
  });
  testWidgets('close from custom form exits without saving', (tester) async {
    final store = _MemoryStore();
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create custom food'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Meal name'), 'Discarded food');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsNothing);
    expect(store.records, isEmpty);
  });
  testWidgets(
      'offline manual save and history work without cloud initialization',
      (tester) async {
    final store = _MemoryStore();
    var cloudStarts = 0;
    final CameraService camera = FakeCameraService();
    await tester.pumpWidget(Tier1App(
        store: store,
        camera: camera,
        initializeCloud: () async {
          cloudStarts++;
        }));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create custom food'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Meal name'), 'Weighed test');
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Calories (kcal)'), '420');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save meal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save meal').hitTestable());
    await tester.pumpAndSettle();
    // a meal of today lands on the Today tab, counted by the ring
    expect(find.text('KCAL EATEN'), findsOneWidget);
    expect(find.text('420'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Weighed test'), 200,
        scrollable: find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .first);
    expect(find.text('Weighed test'), findsWidgets);
    expect(find.textContaining('420 kcal'), findsWidgets);
    expect(cloudStarts, 0);
    final saved = (await store.load()).single;
    expect(saved.served!.kcal, 420);
    expect(saved.consumedKcal, isNull);
  });
  testWidgets('home counts today and history groups meals under day totals',
      (tester) async {
    final store = _MemoryStore();
    final now = DateTime.now();
    await store.save(Tier1Meal(
        id: 'today-a',
        capturedAt: now,
        name: 'Lunch',
        served: Tier1Nutrients(kcal: 459, proteinG: 44, carbsG: 56, fatG: 5)));
    await store.save(Tier1Meal(
        id: 'today-b',
        capturedAt: now,
        name: 'Breakfast',
        served: Tier1Nutrients(kcal: 380)));
    await store.save(Tier1Meal(
        id: 'old',
        capturedAt: now.subtract(const Duration(days: 3)),
        name: 'Older dinner',
        served: Tier1Nutrients(kcal: 720)));
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    final summary = find.byKey(const ValueKey('scan-today-summary'));
    expect(find.descendant(of: summary, matching: find.text('839')),
        findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('2 meals')),
        findsOneWidget);
    await tester.tap(summary);
    await tester.pumpAndSettle();
    // the Today tab: the ring's figure against the default target
    expect(find.text('KCAL EATEN'), findsOneWidget);
    expect(find.text('839'), findsOneWidget);
    expect(find.text('1561 kcal left'), findsOneWidget);
    expect(find.text('44'), findsOneWidget);
    expect(find.text('/ 170 g'), findsOneWidget);
    // targets are the user's: change the calorie target and the ring follows
    await tester.scrollUntilVisible(find.text('Change targets'), 200,
        scrollable: find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change targets'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Calories (kcal)'), '2000');
    await tester.tap(find.text('Save targets'));
    await tester.pumpAndSettle();
    expect(find.text('1161 kcal left'), findsOneWidget);
    expect(find.text('of 2000'), findsOneWidget);
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    // The current week's day total and the older meal remain available.
    expect(find.text('Day log'), findsOneWidget);
    expect(find.text('839 kcal'), findsOneWidget);
    expect(find.textContaining('720 kcal'), findsWidgets);
    expect(find.text('44 g'), findsOneWidget);
    expect(find.text('Older dinner'), findsOneWidget);
  });

  testWidgets('empty Today action selects Scan without camera side effects',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final camera = FakeCameraService();
    await tester.pumpWidget(Tier1App(store: _MemoryStore(), camera: camera));
    await tester.pumpAndSettle();
    final captures = camera.captureCount;
    final libraryCalls = camera.libraryCount;
    final permissionRequests = camera.requestPermissionCount;
    final permissionChecks = camera.hasPermissionCallCount;

    await tester.tap(find.byKey(const ValueKey('nav-item-today')));
    await tester.pumpAndSettle();
    expect(find.text('Scan your first meal'), findsOneWidget);
    await tester.ensureVisible(find.text('Scan your first meal'));
    await tester.tap(find.text('Scan your first meal'));
    await tester.pumpAndSettle();

    expect(find.text('Scan your first meal'), findsNothing);
    expect(find.text('SCAN'), findsOneWidget);
    expect(camera.captureCount, captures);
    expect(camera.libraryCount, libraryCalls);
    expect(camera.requestPermissionCount, permissionRequests);
    expect(camera.hasPermissionCallCount, permissionChecks);
  });

  testWidgets('camera initialization failure leaves manual entry available',
      (tester) async {
    await tester
        .pumpWidget(Tier1App(store: _MemoryStore(), camera: _ThrowingCamera()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create custom food'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'Meal name'), findsOneWidget);
  });

  testWidgets('repeat confirmation closes cleanly and resets consumption',
      (tester) async {
    final store = _MemoryStore();
    await store.save(Tier1Meal(
            id: 'repeat-source',
            capturedAt: DateTime.utc(2026, 11, 8),
            name: 'Repeat source',
            served: Tier1Nutrients(kcal: 420))
        .confirmConsumption(1));
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Repeat source');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Repeat meal'), 200,
        scrollable: find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .first);
    await tester.tap(find.text('Repeat meal'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '1.5');
    await tester.pump();
    await tester.tap(find.text('Confirm repeat'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final repeated =
        (await store.load()).where((m) => m.repeatOf == 'repeat-source').single;
    expect(repeated.served!.kcal, 630);
    expect(repeated.consumedKcal, isNull);
    expect(find.text('SCAN'), findsOneWidget);
  });

  testWidgets('cancel repeat preserves the source and stays in the editor',
      (tester) async {
    final store = _MemoryStore();
    await store.save(Tier1Meal(
            id: 'cancel-source',
            capturedAt: DateTime.utc(2026, 11, 8),
            name: 'Cancel source',
            served: Tier1Nutrients(kcal: 420))
        .confirmConsumption(1));
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Cancel source');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Repeat meal'), 200,
        scrollable: find
            .byWidgetPredicate((widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down)
            .first);
    await tester.tap(find.text('Repeat meal'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '1.5');
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Meal estimate'), findsOneWidget);
    expect((await store.load()).single.consumedKcal, 420);
  });
}
