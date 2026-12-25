import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'support/dashboard_navigation.dart';
import 'dart:async';
import 'package:cloud_functions/cloud_functions.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/tier1_cloud.dart';
import 'package:calorix/features/tier1/workflow_measurements.dart';
import 'package:calorix/features/tier1/workflow_export.dart';
import '../scan/support/fake_camera_service.dart';
import 'support/portion_fixtures.dart';

class _Store extends Tier1MealStore {
  _Store() : super(Directory('.'));
  final records = <Tier1Meal>[];
  bool conflict = false;
  bool failLoadAfterReplace = false;
  Completer<bool>? pendingReplace;
  Completer<void>? pendingConsent;
  int consentWrites = 0;
  bool _failLoad = false;
  @override
  Future<List<Tier1Meal>> load() async {
    if (_failLoad) throw const FileSystemException('synthetic refresh failure');
    return List.of(records);
  }

  @override
  Future<void> save(Tier1Meal value) async {
    final index = records.indexWhere((m) => m.id == value.id);
    if (index >= 0 && !records[index].cloudConsent && value.cloudConsent) {
      consentWrites++;
    }
    final saved =
        value.withRevision(index < 0 ? 1 : records[index].revision + 1);
    if (index < 0) {
      records.add(saved);
    } else {
      records[index] = saved;
    }
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal value, int expected) async {
    if (value.analysisPending && pendingConsent != null) {
      final gate = pendingConsent!;
      pendingConsent = null;
      await gate.future;
    }
    if (pendingReplace != null) {
      await pendingReplace!.future;
    }
    if (conflict) return false;
    final old = records.where((m) => m.id == value.id).firstOrNull;
    if (old == null || old.revision != expected) return false;
    await save(value);
    _failLoad = failLoadAfterReplace;
    return true;
  }

  @override
  Future<void> delete(String id) async => records.removeWhere((m) => m.id == id);
}

class _Sink extends WorkflowSink {
  final events = <Map<String, dynamic>>[];
  bool fail = false;
  @override
  Future<void> append(String id, List<Map<String, dynamic>> values) async {
    if (fail) throw const FileSystemException('synthetic measurement failure');
    events.addAll(values);
  }

  @override
  Future<Map<String, dynamic>> export(
          {required DateTime at, String? mealId}) async =>
      workflowExportData(at: at, meals: []);
}

class _Cloud extends Tier1Cloud {
  final responses = <Completer<Map<String, dynamic>>>[
    Completer<Map<String, dynamic>>()
  ];
  int calls = 0;
  Completer<Map<String, dynamic>> get response => responses.first;
  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) {
    final index = calls++;
    if (index == responses.length) {
      responses.add(Completer<Map<String, dynamic>>());
    }
    return responses[index].future;
  }
}

Future<void> visible(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 150, scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
}

Future<void> _open(
    WidgetTester t, _Store store, _Sink sink, int Function() tick,
    {_Cloud? cloud, Clock? clock}) async {
  await store.save(portionMeal(photo: cloud != null).confirmConsumption(.5));
  await t.pumpWidget(Tier1App(
      store: store,
      camera: FakeCameraService(),
      cloud: cloud,
      workflow: sink,
      clock: clock,
      elapsedMilliseconds: tick));
  await t.pumpAndSettle();
  await t.tap(find.text('History'));
  await t.pumpAndSettle();
  await openSavedMeal(t, 'Portion meal');
  await t.pumpAndSettle();
}

Future<void> _reopenFromHistory(WidgetTester t, String name) async {
  final day = find.byKey(const Key('history-day-row-2026-11-08'));
  await t.ensureVisible(day);
  await t.pumpAndSettle();
  expect(day.hitTestable(), findsOneWidget);
  await t.tap(day);
  await t.pumpAndSettle();
  final meal = find
      .ancestor(of: find.text(name), matching: find.byType(ListTile))
      .first;
  await t.ensureVisible(meal);
  await t.pumpAndSettle();
  await t.tap(meal.hitTestable());
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

class _RecoveryCloud extends _Cloud implements RecoveryCloud {
  final statuses = <String>[];
  final reply = Completer<Map<String, dynamic>>();
  String? scheduled;
  @override
  Future<String?> owner({required bool signIn}) async {
    if (signIn && firstOffline) throw const SocketException('offline');
    return firstOffline ? null : 'owner';
  }

  bool firstOffline = false, queueOffline = false;
  @override
  Future<EstimateDispatch> schedule(String attemptId) async {
    scheduled = attemptId;
    return firstOffline || queueOffline
        ? EstimateDispatch.queuedOffline
        : EstimateDispatch.sendNow;
  }
  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath, required Future<bool> Function() stillCurrent}) {
    statuses.add(photoPath == null ? 'status' : 'submit');
    return reply.future;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final change in ['none', 'edit', 'delete']) {
    testWidgets('cold recovery after $change checks status without another photo', (t) async {
      final store = _Store(), cloud = _RecoveryCloud();
      final prior = portionMeal(photo: true).withConsent().withAttempt(
          PhotoAttempt.create('owner', portionDate, 1));
      await store.save(Tier1Meal.fromJson(prior.toJson()));
      await t.pumpWidget(Tier1App(
          store: store,
          camera: FakeCameraService(),
          cloud: cloud,
          clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
      await t.pumpAndSettle();
      expect(cloud.statuses, ['status']);
      if (change == 'edit') await store.save(prior.confirmConsumption(.5));
      if (change == 'delete') await store.delete(prior.id);
      cloud.reply.complete({'state':'ready','estimate':portionAnalysis()..['mealName']='Recovered bowl'});
      await t.pumpAndSettle();
      expect(cloud.calls, 0);
      expect(cloud.statuses, ['status']);
      if (change == 'delete') {
        expect(store.records, isEmpty);
      } else {
        final saved = store.records.single;
        expect(saved.attempt, isNull);
        expect(saved.analysisPending, isFalse);
        expect(saved.name, change == 'edit' ? 'Portion meal' : 'Recovered bowl');
        if (change == 'edit') expect(saved.consumedFraction, .5);
      }
    });
  }

  for (final scenario in ['ready', 'dirty', 'missing', 'list']) {
    testWidgets('worker completion while the app stays open: $scenario',
        (t) async {
      final store = _Store(), cloud = _RecoveryCloud()..queueOffline = true;
      final ready = StreamController<String>.broadcast();
      addTearDown(ready.close);
      await store.save(Tier1Meal(
          id: 'portion', capturedAt: portionDate, name: 'Portion meal',
          photoPath: '/portion-widget-missing-photo.jpg'));
      await t.pumpWidget(Tier1App(
          store: store, camera: FakeCameraService(), cloud: cloud,
          estimateReady: ready.stream,
          clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
      await t.pumpAndSettle();
      await t.tap(find.text('History'));
      await t.pumpAndSettle();
      await openSavedMeal(t, 'Portion meal');
      await t.pumpAndSettle();
      await visible(t, find.text('Estimate photo'));
      await t.tap(find.text('Estimate photo'));
      await t.pumpAndSettle();
      await t.tap(find.text('Send photo'));
      await t.pumpAndSettle();
      final id = store.records.single.attempt!.id;
      expect(find.text('Check estimate'), findsOneWidget);
      ready.add(PhotoAttempt.create('owner', portionDate, 1).id);
      await t.pump();
      expect(cloud.statuses, isEmpty);
      if (scenario == 'dirty') {
        final name = find.byKey(const ValueKey('meal-name-input'));
        await t.ensureVisible(name);
        await t.enterText(name, 'Keep my edit');
      } else if (scenario == 'list') {
        await t.tap(find.byTooltip('Back'));
        await t.pumpAndSettle();
      }
      ready..add(id)..add(id);
      await t.pump();
      if (scenario == 'dirty') {
        expect(cloud.statuses, isEmpty);
        expect(find.text('Keep my edit'), findsOneWidget);
        return;
      }
      expect(cloud.statuses, ['status']);
      cloud.reply.complete(scenario == 'missing'
          ? {'state': 'missing'}
          : {'state': 'ready', 'estimate': portionAnalysis()..['mealName'] = 'Recovered bowl'});
      await t.pumpAndSettle();
      expect(cloud.statuses, ['status']);
      if (scenario == 'missing') {
        expect(store.records.single.attempt?.id, id);
        expect(find.text('Check estimate'), findsOneWidget);
      } else {
        expect(store.records.single.name, 'Recovered bowl');
        expect(find.text('Check estimate'), findsNothing);
        expect(find.byTooltip('Delete meal'),
            scenario == 'list' ? findsNothing : findsOneWidget);
        expect(find.text('Recovered bowl'), findsWidgets);
        ready.add(id);
        await t.pump();
        expect(cloud.statuses, ['status']);
      }
    });
  }

  for (final firstOffline in [true, false]) {
    testWidgets(firstOffline
        ? 'first offline consent is saved and scheduled without signing in'
        : 'consent queues one durable ID before sending and a lost reply keeps it',
        (t) async {
      final store = _Store(), cloud = _RecoveryCloud()..firstOffline = firstOffline;
      await store.save(portionMeal(photo: true));
      await t.pumpWidget(Tier1App(store: store, camera: FakeCameraService(),
          cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
      await t.pumpAndSettle();
      await t.tap(find.text('History'));
      await t.pumpAndSettle();
      await openSavedMeal(t, 'Portion meal');
      await t.pumpAndSettle();
      await visible(t, find.text('Estimate photo'));
      await t.tap(find.text('Estimate photo'));
      await t.pumpAndSettle();
      expect(cloud.scheduled, isNull);
      expect(find.textContaining('Google Cloud in the United States'),
          findsOneWidget);
      await t.tap(find.text('Details'));
      await t.pumpAndSettle();
      expect(find.textContaining('24 hours'), findsOneWidget);
      await t.tap(find.text('Send photo'));
      await t.pump();
      final attempt = store.records.single.attempt;
      expect(attempt, isNotNull);
      final id = attempt!.id;
      expect(cloud.scheduled, id);
      if (firstOffline) {
        expect(attempt.owner, PhotoAttempt.pendingAnonymous);
        expect(cloud.statuses, isEmpty);
      } else {
        expect(cloud.statuses, ['submit']);
        cloud.reply.completeError(FirebaseFunctionsException(
            code: 'unavailable', message: 'lost reply'));
      }
      await t.pumpAndSettle();
      expect(store.records.single.attempt?.id, id);
      expect(find.text('Check estimate'), findsOneWidget);
      expect(find.textContaining('interrupted'), findsNothing);
    });
  }

  testWidgets(
      'an unestimated serving shows the server reference and preserves the meal',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0, cloud: cloud);
    expect(find.textContaining('previous estimate was interrupted'), findsNothing);
    final before = store.records.single.served?.kcal;
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(find.text('You can close the app'), findsOneWidget);
    expect(
        find.text('Your estimate will be here when you come back.'),
        findsOneWidget);
    expect(find.text("We'll alert you when your estimate is ready."),
        findsNothing);
    expect(find.text('ANALYZING IN CLOUD'), findsOneWidget);
    expect(find.text('PROTEIN'), findsOneWidget);
    expect(find.text('CARBS'), findsOneWidget);
    expect(find.text('FAT'), findsOneWidget);
    expect(find.textContaining('remains saved on this device'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('EST.'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('3 / 4'), findsNothing);
    expect(find.byType(Image), findsWidgets);
    final status = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        (widget.properties.label?.startsWith('Analyzing your photo.') ??
            false) &&
        (widget.properties.label?.contains('You can close the app.') ??
            false) &&
        (widget.properties.label?.contains(
                'Your estimate will be here when you come back.') ??
            false) &&
        (widget.properties.label?.contains('remains saved on this device') ??
            false));
    expect(status, findsOneWidget);
    expect(cloud.calls, 1);
    const ref = '268ba27c-b44a-41c5-aa8f-8c8f7ffaa7be';
    cloud.response.completeError(FirebaseFunctionsException(
      code: 'failed-precondition',
      message: 'private provider payload',
      details: const {'failureCategory': 'no_food', 'reference': ref},
    ));
    await t.pumpAndSettle();
    expect(find.textContaining('identify a serving'), findsOneWidget);
    expect(find.textContaining(ref), findsOneWidget);
    final failed =
        sink.events.singleWhere((e) => e['kind'] == 'analysis_failed');
    expect(failed['failureCategory'], 'no_food');
    expect(failed['reference'], ref);
    expect(failed.toString(), isNot(contains('private provider payload')));
    expect(store.records.single.served?.kcal, before);
  });
  testWidgets(
      'portion save logs before/after and a foreground proxy without changing original analysis',
      (t) async {
    var tick = 0;
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => tick);
    final original = store.records.single;
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    tick = 100;
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    tick = 1100;
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    final saved = sink.events.where((e) => e['kind'] == 'portion_saved').single;
    expect(saved['beforeKcal'], original.served!.kcal);
    expect(saved['afterKcal'], store.records.single.served!.kcal);
    expect(saved['dialogForegroundMs'], 1000);
    expect(saved['beforeFromOriginalAnalysis'], true);
    expect(saved['priorPortionAdjustmentCount'], 0);
    expect(store.records.single.analysis, original.analysis);
    expect(store.records.single.consumedFraction, isNull);
  });
  testWidgets(
      'cancel and no-change preserve meal bytes and do not record a saved correction',
      (t) async {
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => 0);
    final before = store.records.single.toJson();
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    expect(store.records.single.toJson(), before);
    expect(sink.events.where((e) => e['kind'] == 'portion_saved'), isEmpty);
    expect(sink.events.any((e) => e['kind'] == 'portion_cancelled'), true);
    expect(sink.events.any((e) => e['kind'] == 'portion_unchanged'), true);
  });
  testWidgets('measurement write failure cannot prevent a portion save',
      (t) async {
    final store = _Store(), sink = _Sink()..fail = true;
    await _open(t, store, sink, () => 0);
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    expect(store.records.single.portionOverrides, {1: 86.0});
    expect(t.takeException(), isNull);
  });
  testWidgets('revision conflict never records a successful portion correction',
      (t) async {
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => 0);
    store.conflict = true;
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    expect(sink.events.where((e) => e['kind'] == 'portion_saved'), isEmpty);
    expect(sink.events.any((e) => e['kind'] == 'portion_conflict'), true);
  });
  testWidgets(
      'analysis wait is excluded and a reopened meal has unknown shutter timing',
      (t) async {
    var tick = 0;
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => tick, cloud: cloud);
    tick = 1000;
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    tick = 2000;
    await t.tap(find.text('Send photo'));
    await t.pump();
    tick = 12000;
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();
    final saved =
        sink.events.where((e) => e['kind'] == 'analysis_saved').single;
    expect(saved['waitingMs'], 10000);
    expect(saved['foregroundMs'] - saved['waitingMs'], 2000);
    expect(saved['shutterToSavedMs'], isNull);
    final frame = sink.events.where((e) => e['kind'] == 'result_frame').single;
    expect(frame['shutterToFrameMs'], isNull);
  });
  testWidgets(
      'background time is excluded from a portion-dialog foreground proxy',
      (t) async {
    var tick = 0;
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => tick);
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    tick = 100;
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    tick = 5100;
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    tick = 5300;
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    expect(
        sink.events
            .where((e) => e['kind'] == 'portion_saved')
            .single['dialogForegroundMs'],
        300);
  });
  testWidgets('unsaved manual cancel produces no measurement journal',
      (t) async {
    final store = _Store(), sink = _Sink();
    await t.pumpWidget(
        Tier1App(store: store, camera: FakeCameraService(), workflow: sink));
    await t.pumpAndSettle();
    await t.tap(find.text('Manual entry'));
    await t.pumpAndSettle();
    await t.tap(find.text('Create custom food'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Close'));
    await t.pumpAndSettle();
    expect(store.records, isEmpty);
    expect(sink.events, isEmpty);
  });
  testWidgets(
      'pending analysis uses static accessible feedback when reduced motion is enabled',
      (t) async {
    final semantics = t.ensureSemantics();
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0, cloud: cloud);
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(find.text('You can close the app'), findsOneWidget);
    expect(find.text('Waiting for the estimate'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    // Let the consent dialog close; nothing may keep moving after that.
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(t.binding.hasScheduledFrame, isFalse);
    final status = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        (widget.properties.label?.startsWith('Analyzing your photo.') ??
            false) &&
        (widget.properties.label?.contains('You can close the app.') ??
            false) &&
        (widget.properties.label?.contains('remains saved on this device') ??
            false) &&
        (widget.properties.label?.contains('Waiting for the estimate.') ??
            false));
    expect(status, findsOneWidget);
    expect(t.widget<Semantics>(status).properties.liveRegion, isTrue);
    expect(t.widget<Semantics>(status).properties.header, isTrue);
    final traversalOrders = find
        .byType(Semantics)
        .evaluate()
        .map((element) => (element.widget as Semantics).properties.sortKey)
        .whereType<OrdinalSortKey>()
        .map((key) => key.order)
        .toSet();
    expect(traversalOrders, containsAll([0.0, 1.0]));
    semantics.dispose();
    cloud.response.completeError(FirebaseFunctionsException(
        code: 'unavailable', message: 'synthetic service failure'));
    await t.pumpAndSettle();
    expect(find.textContaining('retry'), findsOneWidget);
    expect(store.records.single.served, isNotNull);
  });

  testWidgets('failed estimate returns to a retryable saved meal', (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0, cloud: cloud);
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    cloud.response.completeError(FirebaseFunctionsException(
        code: 'unavailable', message: 'synthetic service failure'));
    await t.pumpAndSettle();
    expect(
        find.textContaining('The estimate didn’t come back'), findsOneWidget);

    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    // The first send was the one question; this one goes without asking.
    await t.pump();
    expect(find.text('Send this photo for analysis?'), findsNothing);
    cloud.responses[1].complete(portionAnalysis());
    await t.pumpAndSettle();
    expect(cloud.calls, 2);
    expect(store.records.single.analysis, isNotNull);
    expect(t.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    for (final reduceMotion in [false, true]) {
      testWidgets(
          'pending analysis remains usable at 360x640 and large text (${brightness.name}, reduced motion: $reduceMotion)',
          (t) async {
        t.view.physicalSize = const Size(720, 1280);
        t.view.devicePixelRatio = 2;
        addTearDown(t.view.reset);
        t.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        if (reduceMotion) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        final store = _Store(), sink = _Sink(), cloud = _Cloud();
        await _open(t, store, sink, () => 0, cloud: cloud);
        await visible(t, find.text('Estimate photo'));
        await t.tap(find.text('Estimate photo'));
        await t.pumpAndSettle();
        await t.tap(find.text('Send photo'));
        await t.pump();
        expect(find.text('You can close the app'), findsOneWidget);
        expect(find.text('ANALYZING IN CLOUD'), findsOneWidget);
        if (reduceMotion) {
          expect(find.text('Waiting for the estimate'), findsOneWidget);
        }
        expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
        expect(find.byTooltip('Export meal'), findsOneWidget);
        expect(find.byTooltip('Delete meal'), findsOneWidget);
        expect(t.takeException(), isNull);
        cloud.response.completeError(FirebaseFunctionsException(
            code: 'unavailable', message: 'synthetic service failure'));
        await t.pumpAndSettle();
      });
    }
  }

  testWidgets(
      'committed analysis with failed refresh stays saved rather than failed',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0, cloud: cloud);
    store.failLoadAfterReplace = true;
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();
    expect(
        sink.events.where((e) => e['kind'] == 'analysis_saved'), hasLength(1));
    expect(sink.events.where((e) => e['kind'] == 'analysis_failed'), isEmpty);
    expect(sink.events.where((e) => e['kind'] == 'analysis_refresh_failed'),
        hasLength(1));
    expect(store.records.single.source, 'A1');
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'analysis completing after navigation records success without disposed refresh',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0, cloud: cloud);
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    cloud.response
        .complete({...portionAnalysis(), 'mealName': 'Changed prediction'});
    await t.pumpAndSettle();
    expect(
        sink.events
            .where((e) => e['kind'] == 'analysis_saved')
            .single['afterNavigation'],
        true);
    expect(
        sink.events.where((e) =>
            e['kind'] == 'analysis_failed' ||
            e['kind'] == 'analysis_refresh_failed' ||
            e['kind'] == 'result_frame'),
        isEmpty);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'reopening a meal joins its in-flight estimate and receives the one result',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0,
        cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)));
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(cloud.calls, 1);
    final consentRevision = store.records.single.revision;

    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    await _reopenFromHistory(t, 'Portion meal');

    expect(find.text('ANALYZING IN CLOUD'), findsOneWidget);
    expect(cloud.calls, 1);
    expect(store.records.single.revision, consentRevision);
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();

    expect(find.textContaining('Approximate estimate saved'), findsOneWidget);
    expect(cloud.calls, 1);
    expect(store.records.single.revision, consentRevision + 1);
    expect(store.records.single.analysis, isNotNull);
    expect(
        sink.events.where((e) => e['kind'] == 'analysis_saved'), hasLength(1));
    expect(sink.events.where((e) => e['kind'] == 'analysis_started'),
        hasLength(1));
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'failure after closing keeps its reference on reopen and retry is explicit',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0,
        cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)));
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    cloud.response.completeError(FirebaseFunctionsException(
      code: 'failed-precondition',
      message: 'private provider payload',
      details: const {
        'failureCategory': 'no_food',
        'reference': '8ca4c95f-7b1d-4df4-9d24-435c8c7a677e'
      },
    ));
    await t.pumpAndSettle();
    expect(cloud.calls, 1);
    expect(store.records.single.analysisPending, isFalse);
    await _reopenFromHistory(t, 'Portion meal');

    expect(find.textContaining('identify a serving'), findsOneWidget);
    expect(find.textContaining('8ca4c95f-7b1d-4df4-9d24-435c8c7a677e'),
        findsOneWidget);
    expect(cloud.calls, 1);
    expect(store.consentWrites, 1);
    final revisionAfterFailure = store.records.single.revision;
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    // The first send was the one question; this one goes without asking.
    await t.pump();
    expect(find.text('Send this photo for analysis?'), findsNothing);
    expect(cloud.calls, 2);
    expect(store.records.single.revision, revisionAfterFailure + 1);
    expect(store.consentWrites, 1);
    cloud.responses[1].complete(portionAnalysis());
    await t.pumpAndSettle();

    expect(store.records.single.analysisPending, isFalse);
    expect(store.records.single.analysis, isNotNull);
    expect(sink.events.where((e) => e['kind'] == 'analysis_started'), hasLength(2));
    expect(sink.events.where((e) => e['kind'] == 'analysis_failed'), hasLength(1));
    expect(sink.events.where((e) => e['kind'] == 'analysis_saved'), hasLength(1));
    expect(t.takeException(), isNull);
  });
  testWidgets('cold reopen explains only a persisted in-flight attempt', (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    final prior = portionMeal(photo: true).withConsent().withAnalysisPending();
    await store.save(prior);
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: cloud,
        workflow: sink,
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)),
        elapsedMilliseconds: () => 0));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();

    expect(cloud.calls, 0);
    expect(find.textContaining('no saved request ID'), findsOneWidget);
    expect(store.records.single.analysis, prior.analysis);
    expect(store.records.single.served?.kcal, prior.served?.kcal);

    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(cloud.calls, 1);
    expect(store.records.single.analysisPending, isTrue);
    cloud.response.completeError(FirebaseFunctionsException(
        code: 'failed-precondition',
        message: 'provider text stays private',
        details: const {'failureCategory': 'no_food'}));
    await t.pumpAndSettle();

    expect(store.records.single.analysisPending, isFalse);
    expect(store.records.single.analysis, prior.analysis);
    expect(find.textContaining('identify a serving'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('closing during consent persistence completes without disposed UI writes',
      (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    final consentGate = Completer<void>();
    store.pendingConsent = consentGate;
    await _open(t, store, sink, () => 0,
        cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)));
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(cloud.calls, 0);

    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    consentGate.complete();
    await t.pump();
    await t.pump();
    expect(cloud.calls, 1);
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();

    expect(store.records.single.analysis, isNotNull);
    expect(store.records.single.analysisPending, isFalse);
    expect(sink.events.where((e) => e['kind'] == 'analysis_saved'), hasLength(1));
    expect(t.takeException(), isNull);
  });
  testWidgets('deleting a meal while its request runs never recreates it', (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0,
        cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)));
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    await store.delete('portion');
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();

    expect(store.records, isEmpty);
    expect(sink.events.where((e) => e['kind'] == 'analysis_saved'), isEmpty);
    expect(sink.events.where((e) => e['kind'] == 'analysis_discarded'), hasLength(1));
    expect(t.takeException(), isNull);
  });
  testWidgets('concurrent meal edits win over a late estimate', (t) async {
    final store = _Store(), sink = _Sink(), cloud = _Cloud();
    await _open(t, store, sink, () => 0,
        cloud: cloud, clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12)));
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    final current = store.records.single;
    await store.save(current.edit(
        'Manual edit during request',
        Tier1Nutrients(kcal: 500, proteinG: 8, carbsG: 9, fatG: 10)));
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();

    expect(store.records.single.name, 'Manual edit during request');
    expect(store.records.single.served?.kcal, 500);
    expect(store.records.single.source, 'manual_correction');
    expect(store.records.single.analysisPending, isFalse);
    expect(sink.events.where((e) => e['kind'] == 'analysis_saved'), isEmpty);
    expect(sink.events.where((e) => e['kind'] == 'analysis_discarded'), hasLength(1));
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'portion failure after navigation retains a terminal failure event',
      (t) async {
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => 0);
    final before = store.records.single.toJson();
    store.pendingReplace = Completer<bool>();
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    store.pendingReplace!
        .completeError(const FileSystemException('synthetic save failure'));
    await t.pumpAndSettle();
    expect(
        sink.events
            .where((e) => e['kind'] == 'portion_failed')
            .single['afterNavigation'],
        true);
    expect(sink.events.where((e) => e['kind'] == 'portion_saved'), isEmpty);
    expect(store.records.single.toJson(), before);
    expect(t.takeException(), isNull);
  });
  testWidgets('portion dialog timing ends before delayed persistence',
      (t) async {
    var tick = 0;
    final store = _Store(), sink = _Sink();
    await _open(t, store, sink, () => tick);
    store.pendingReplace = Completer<bool>();
    await visible(t, find.byTooltip('Edit portion for Almonds'));
    tick = 100;
    await t.tap(find.byTooltip('Edit portion for Almonds'));
    await t.pumpAndSettle();
    tick = 1100;
    await t.enterText(find.widgetWithText(TextFormField, 'Portion (g)'), '86');
    await t.tap(find.text('Apply portion'));
    await t.pumpAndSettle();
    tick = 11100;
    store.pendingReplace!.complete(true);
    await t.pumpAndSettle();
    expect(
        sink.events
            .where((e) => e['kind'] == 'portion_saved')
            .single['dialogForegroundMs'],
        1000);
  });
  testWidgets('export does not copy until the explicit copy action', (t) async {
    var copied = 0;
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied++;
      }
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showWorkflowExport(context,
                        load: () async => workflowExportData(
                            at: DateTime.utc(2026), meals: [])),
                    child: const Text('Export'))))));
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    expect(copied, 0);
    await t.tap(find.text('Copy JSON'));
    await t.pumpAndSettle();
    expect(copied, 1);
  });
  testWidgets(
      'dismissal while export is loading prevents a late clipboard write',
      (t) async {
    var copied = 0;
    final pending = Completer<Map<String, dynamic>>();
    t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied++;
      }
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () =>
                        showWorkflowExport(context, load: () => pending.future),
                    child: const Text('Export'))))));
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    await t.tap(find.text('Copy JSON'));
    await t.pump();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    pending.complete(workflowExportData(at: DateTime.utc(2026), meals: []));
    await t.pumpAndSettle();
    expect(copied, 0);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'switching automatic sending off asks again and switching it on sends',
      (t) async {
    SharedPreferences.setMockInitialValues({'tier1.sendPhotos.v1': true});
    final store = _Store(), cloud = _Cloud();
    await store.save(portionMeal(photo: true));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: cloud,
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    expect(
        find.text('New photos are sent to Google Cloud for an estimate.'),
        findsOneWidget);

    await t.tap(find.byTooltip('Profile'));
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect((await SharedPreferences.getInstance()).getBool('tier1.sendPhotos.v1'),
        isFalse);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(
        find.text(
            'Photos stay on this phone until you choose cloud analysis.'),
        findsOneWidget);

    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    expect(find.text('Send this photo for analysis?'), findsOneWidget);
    expect(cloud.calls, 0);
    await t.tap(find.text('Keep local'));
    await t.pumpAndSettle();

    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Profile'));
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect((await SharedPreferences.getInstance()).getBool('tier1.sendPhotos.v1'),
        isTrue);
    await t.pageBack();
    await t.pumpAndSettle();

    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    final waiting = Stopwatch()..start();
    while (cloud.calls < 1 && waiting.elapsed < const Duration(seconds: 10)) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Send this photo for analysis?'), findsNothing);
    expect(cloud.calls, 1);
    cloud.response.complete(portionAnalysis());
    await t.pumpAndSettle();
  });
}
