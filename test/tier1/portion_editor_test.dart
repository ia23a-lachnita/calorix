import 'support/dashboard_navigation.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/tier1_cloud.dart';
import '../scan/support/fake_camera_service.dart';
import 'support/portion_dialog.dart';
import 'support/portion_fixtures.dart';

class _Store extends Tier1MealStore {
  _Store() : super(Directory('.'));
  final records = <Tier1Meal>[];
  bool conflict = false, fail = false, failAfterCommit = false;
  int failuresAfterCommit = 1, _failedLoads = 0;
  @override
  Future<List<Tier1Meal>> load() async {
    if (_failedLoads > 0) {
      _failedLoads--;
      throw const FileSystemException('fixture reload refused');
    }
    return List.of(records);
  }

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
    if (fail) {
      fail = false;
      throw const FileSystemException('fixture write refused');
    }
    final index = records.indexWhere((m) => m.id == meal.id);
    if (index < 0) return false;
    if (conflict) {
      conflict = false;
      records[index] = records[index]
          .edit('Concurrent', Tier1Nutrients(kcal: 777))
          .withRevision(records[index].revision + 1);
      return false;
    }
    if (records[index].revision != expected) return false;
    await save(meal);
    if (failAfterCommit) {
      failAfterCommit = false;
      _failedLoads = failuresAfterCommit;
    }
    return true;
  }
}

class _Cloud extends Tier1Cloud {
  int calls = 0;
  @override
  Future<Map<String, dynamic>> analyze(String path,
      {required bool consent}) async {
    assert(consent);
    calls++;
    return portionAnalysis()..['mealName'] = 'Refreshed meal';
  }
}

Finder editAlmond() => find.byTooltip('Edit portion for Almonds');
Finder grams() => find.widgetWithText(TextFormField, 'Portion (g)');
Future<void> visible(WidgetTester tester, Finder target,
    {double delta = 160}) async {
  await tester.scrollUntilVisible(target, delta,
      scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
}

Future<_Store> _openMeal(WidgetTester tester, {_Cloud? cloud}) async {
  final store = _Store();
  await store.save(portionMeal(photo: cloud != null).confirmConsumption(.5));
  await tester.pumpWidget(Tier1App(
      store: store,
      camera: FakeCameraService(),
      cloud: cloud,
      clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
  await tester.pumpAndSettle();
  await tester.tap(find.text('History'));
  await tester.pumpAndSettle();
  await openSavedMeal(tester, 'Portion meal');
  await tester.pumpAndSettle();
  return store;
}

Future<void> dialog(WidgetTester tester) async {
  await visible(tester, editAlmond());
  await tester.tap(editAlmond());
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsOneWidget);
}

Future<void> apply(WidgetTester tester, String value) async {
  await enterPortionGrams(tester, value);
  await tester.tap(find.text('Apply portion'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'a third of one photographed food adjusts that food in the saved meal',
      (tester) async {
    final store = await _openMeal(tester);
    final otherFood = store.records.single.componentMassG(0);
    await dialog(tester);
    await openPortionGrams(tester);
    await tester.tap(find.text('Other measures'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, 'Share to log (e.g. 1/3)'), '1/3');
    await tester.tap(find.text('Use quantity'));
    await tester.pumpAndSettle();
    expect(store.records.single.portionInputs[1]!.denominator, 3);
    expect(store.records.single.componentMassG(1), closeTo(55 / 3, 1e-8));
    expect(store.records.single.componentMassG(0), otherFood);
    expect(store.records.single.consumedFraction, isNull);
    expect(find.text('1/3 of the photographed food'), findsOneWidget);
  });

  testWidgets('a custom whole-meal share counts each food once',
      (tester) async {
    final store = await _openMeal(tester);
    await visible(tester, find.text('Other share'));
    await tester.tap(find.text('Other share'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Fraction eaten (e.g. 1/3)'), '1/3');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(store.records.single.consumedFraction, 1 / 3);
    expect(store.records.single.consumedKcal, closeTo(427.5 / 3, 1e-8));
    expect(store.records.single.portionInputs, isEmpty);
    expect(store.records.single.componentMassG(1), 55);
  });

  testWidgets('invalid portion explains the full range on a narrow screen',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = await _openMeal(tester);
    final before = store.records.single.toJson();
    await dialog(tester);
    await apply(tester, '100001');
    final error = find.text('Enter a finite weight from 0 to 100000 g');
    expect(error, findsOneWidget);
    expect(
        tester.renderObject<RenderParagraph>(error).didExceedMaxLines, isFalse,
        reason:
            'The allowed range must be readable, not ellipsized on a phone.');
    expect(store.records.single.toJson(), before);
  });
  testWidgets(
      'invalid portion releases the keyboard and retains input for correction',
      (tester) async {
    final store = await _openMeal(tester);
    final before = store.records.single.toJson();
    await dialog(tester);
    await enterPortionGrams(tester, '100001');
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Apply portion'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(
        find.text('Enter a finite weight from 0 to 100000 g'), findsOneWidget);
    final input =
        find.descendant(of: grams(), matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(input).controller.text, '100001');
    expect(store.records.single.toJson(), before);
    await apply(tester, '86');
    expect(find.byType(AlertDialog), findsNothing);
    expect(store.records.single.served!.kcal, closeTo(613.5, 1e-9));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'edit grams recalculates totals locally and retains original analysis',
      (tester) async {
    final cloud = _Cloud(), store = await _openMeal(tester, cloud: cloud);
    final original = store.records.single;
    await dialog(tester);
    await openPortionGrams(tester);
    expect(
        tester.widget<TextFormField>(grams()).controller?.text ??
            tester.widget<TextFormField>(grams()).initialValue,
        '55');
    await apply(tester, '86');
    expect(find.byType(AlertDialog), findsNothing);
    final saved = store.records.single;
    expect(saved.served!.kcal, closeTo(613.5, 1e-9));
    expect(saved.consumedFraction, isNull);
    expect(saved.analysis, original.analysis);
    expect(saved.toJson()['portionOverrides'], {'1': 86.0});
    expect(saved.source, 'portion_correction');
    expect(cloud.calls, 0);
    expect(find.text('Meal estimate'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await visible(tester, find.text('Ate half'));
    await tester.tap(find.text('Ate half'));
    await tester.pumpAndSettle();
    expect(store.records.single.consumedKcal, closeTo(306.75, 1e-9));
  });

  testWidgets('saved meal summary animates consumption values, not semantics',
      (tester) async {
    final store = await _openMeal(tester);
    await visible(tester, find.text('Ate all'));
    final eaten = find.byKey(const Key('meal-summary-eaten-Protein'));
    final initialLabel = tester.getSemantics(eaten).label;
    final progress = find.byKey(const Key('meal-summary-progress-Protein'));
    final initialProgress = tester
        .widget<LinearProgressIndicator>(find.descendant(
            of: progress, matching: find.byType(LinearProgressIndicator)))
        .value!;
    await tester.tap(find.text('Ate all'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final text = tester.widgetList<Text>(
        find.descendant(of: eaten, matching: find.byType(Text)));
    expect(text, hasLength(2));
    final currentLabel = tester.getSemantics(eaten).label;
    expect(currentLabel, isNot(initialLabel));
    final currentProgress = tester
        .widget<LinearProgressIndicator>(find.descendant(
            of: progress, matching: find.byType(LinearProgressIndicator)))
        .value!;
    expect(currentProgress, greaterThan(initialProgress));
    await tester.pumpAndSettle();
    expect(store.records.single.consumedFraction, 1);
    expect(
        tester.widgetList<Text>(
            find.descendant(of: eaten, matching: find.byType(Text))),
        hasLength(1));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'cancel with focused keyboard and unchanged apply preserve intake and history',
      (tester) async {
    final store = await _openMeal(tester);
    final before = store.records.single.toJson();
    await dialog(tester);
    await enterPortionGrams(tester, '86');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(store.records.single.toJson(), before);
    expect(tester.takeException(), isNull);
    await dialog(tester);
    await tester.tap(find.text('Apply portion'));
    await tester.pumpAndSettle();
    expect(store.records.single.toJson(), before);
    expect(tester.takeException(), isNull);
  });
  testWidgets('invalid grams stay in dialog without changing the saved meal',
      (tester) async {
    final store = await _openMeal(tester);
    final before = store.records.single.toJson();
    await dialog(tester);
    for (final value in ['', '-1', 'NaN', '100001']) {
      await apply(tester, value);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('finite weight'), findsOneWidget);
      expect(store.records.single.toJson(), before);
    }
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'restore uses exact original totals and survives editor save/reopen',
      (tester) async {
    final store = await _openMeal(tester);
    final original = store.records.single;
    await dialog(tester);
    await apply(tester, '86');
    await dialog(tester);
    await tester.tap(find.text('Use original'));
    await tester.pumpAndSettle();
    expect(store.records.single.served!.toJson(), original.served!.toJson());
    expect(
        store.records.single.toJson().containsKey('portionOverrides'), isFalse);
    await visible(tester, find.text('Done'), delta: -160);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Meal estimate'), findsNothing);
    await openSavedMeal(tester, 'Portion meal');
    await tester.pumpAndSettle();
    expect(find.text('Meal estimate'), findsOneWidget);
    expect(store.records.single.served!.toJson(), original.served!.toJson());
    expect(tester.takeException(), isNull);
  });
  testWidgets('summary enters the editable form without duplicating it', (tester) async {
    await _openMeal(tester);
    final offset = Scrollable.of(tester.element(find.byTooltip('Edit totals'))).position.pixels;
    await tester.tap(find.byTooltip('Edit totals'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final input = find.widgetWithText(TextFormField, 'Meal name');
    expect(input, findsOneWidget);
    expect(Scrollable.of(tester.element(input)).position.pixels, offset);
    expect(find.byType(Form, skipOffstage: false), findsOneWidget);
    final fades = find.ancestor(of: input, matching: find.byType(FadeTransition));
    expect(tester.widgetList<FadeTransition>(fades).any((f) => f.opacity.value > 0 && f.opacity.value < 1), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(input);
    expect(tester.widget<EditableText>(find.descendant(of: input, matching: find.byType(EditableText))).focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'dirty totals disable portion editing and committed manual totals require disclosure',
      (tester) async {
    final store = await _openMeal(tester);
    await tester.tap(find.byTooltip('Edit totals'));
    await tester.pumpAndSettle();
    final kcal = find.widgetWithText(TextFormField, 'Calories (kcal)');
    await tester.enterText(kcal, '999');
    await visible(tester, editAlmond());
    final button =
        find.descendant(of: editAlmond(), matching: find.byType(TextButton));
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    await visible(tester, find.text('Save meal'), delta: -160);
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(store.records.single.served!.kcal, 999);
    await openSavedMeal(tester, 'Portion meal');
    await tester.pumpAndSettle();
    await dialog(tester);
    expect(find.textContaining('manual totals'), findsOneWidget);
    await apply(tester, '86');
    expect(store.records.single.served!.kcal, closeTo(613.5, 1e-9));
  });
  testWidgets('stale revision cannot overwrite a newer record', (tester) async {
    final store = await _openMeal(tester);
    await dialog(tester);
    store.conflict = true;
    await apply(tester, '86');
    expect(store.records.single.name, 'Concurrent');
    expect(store.records.single.served!.kcal, 777);
    expect(
        store.records.single.toJson().containsKey('portionOverrides'), isFalse);
    expect(find.text('Meal estimate'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('a failed portion save eases in the editor message',
      (tester) async {
    final store = await _openMeal(tester);
    await dialog(tester);
    store.fail = true;
    await enterPortionGrams(tester, '86');
    await tester.tap(find.text('Apply portion'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final banner = find.byKey(const ValueKey('editor-message-motion'));
    expect(banner, findsOneWidget);
    final partialHeight = tester.getSize(banner).height;
    expect(partialHeight, greaterThan(0));
    await tester.pumpAndSettle();
    expect(tester.getSize(banner).height, greaterThan(partialHeight));
    expect(find.textContaining('Reopen the meal'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'save error keeps editor usable and tells user to check saved values',
      (tester) async {
    final store = await _openMeal(tester);
    final before = store.records.single.toJson();
    await dialog(tester);
    store.fail = true;
    await apply(tester, '86');
    expect(store.records.single.toJson(), before);
    expect(find.text('Meal estimate'), findsOneWidget);
    await visible(tester, find.textContaining('Reopen the meal'), delta: -160);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'committed portion survives reload failure without leaving stale write controls',
      (tester) async {
    final store = await _openMeal(tester);
    await dialog(tester);
    store.failAfterCommit = true;
    await apply(tester, '86');
    expect(store.records.single.served!.kcal, closeTo(613.5, 1e-9));
    expect(store.records.single.toJson()['portionOverrides'], {'1': 86.0});
    // Closing the stale editor prevents Save/Ate all overwriting the committed CAS.
    expect(find.text('Meal estimate'), findsNothing);
    await openSavedMeal(tester, 'Portion meal');
    await tester.pumpAndSettle();
    await visible(tester, find.text('Ate all'));
    await tester.tap(find.text('Ate all'));
    await tester.pumpAndSettle();
    expect(store.records.single.consumedKcal, closeTo(613.5, 1e-9));
    expect(store.records.single.toJson()['portionOverrides'], {'1': 86.0});
    expect(
        (store.records.single.toJson()['adjustmentHistory'] as List)
            .last['kind'],
        'portion');
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'repeated read failure blocks stale history until a fresh successful load',
      (tester) async {
    final store = await _openMeal(tester);
    await dialog(tester);
    store.failAfterCommit = true;
    store.failuresAfterCommit = 2;
    await apply(tester, '86');
    expect(find.text('Meal estimate'), findsNothing);
    expect(
        find.textContaining('Could not refresh local history'), findsOneWidget);
    expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Portion meal'))
            .onTap,
        isNull);
    expect(store.records.single.served!.kcal, closeTo(613.5, 1e-9));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Portion meal');
    await tester.pumpAndSettle();
    await visible(tester, find.text('Ate all'));
    await tester.tap(find.text('Ate all'));
    await tester.pumpAndSettle();
    expect(store.records.single.consumedKcal, closeTo(613.5, 1e-9));
    expect(store.records.single.toJson()['portionOverrides'], {'1': 86.0});
    expect(
        (store.records.single.toJson()['adjustmentHistory'] as List)
            .last['kind'],
        'portion');
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'explicit new inference archives corrected baseline without extra portion requests',
      (tester) async {
    final cloud = _Cloud(), store = await _openMeal(tester, cloud: cloud);
    await dialog(tester);
    await apply(tester, '86');
    expect(cloud.calls, 0);
    await visible(tester, find.text('Estimate photo'), delta: -160);
    await tester.tap(find.text('Estimate photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send photo'));
    await tester.pumpAndSettle();
    expect(cloud.calls, 1);
    expect(
        store.records.single.toJson().containsKey('portionOverrides'), isFalse);
    final history = store.records.single.toJson()['adjustmentHistory'] as List;
    final previous = (history.last as Map)['previous'] as Map;
    expect(previous['portionOverrides'], {'1': 86.0});
    expect((previous['served'] as Map)['kcal'], closeTo(613.5, 1e-9));
    expect((history.last as Map)['kind'], 'new_estimate');
    expect(tester.takeException(), isNull);
  });
}
