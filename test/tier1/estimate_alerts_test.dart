import 'dart:convert';
import 'dart:io';

import 'package:calorix/features/tier1/estimate_alerts.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/meal_export.dart';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import '../scan/support/fake_camera_service.dart';
import 'support/portion_fixtures.dart';

class _Saved extends Tier1MealStore {
  _Saved(this.meal) : super(Directory('.'));
  Tier1Meal meal;
  @override
  Future<bool> replaceIfRevision(Tier1Meal next, int expected) async {
    if (meal.revision != expected) return false;
    meal = next.withRevision(expected + 1);
    return true;
  }

  @override
  Future<List<Tier1Meal>> load() async => [meal];
}

class _ColdCloud implements RecoveryCloud {
  _ColdCloud(this.state);
  final String state;
  final requests = <String>[];
  int starts = 0;

  @override
  Future<String> owner({required bool signIn}) async {
    if (++starts == 1) throw StateError('initialization failed');
    return 'uid';
  }

  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath,
      required Future<bool> Function() stillCurrent}) async {
    requests.add(photoPath == null ? 'status' : 'upload');
    return {'state': state, 'estimate': portionAnalysis()};
  }

  @override
  Future<EstimateDispatch> schedule(String id) =>
      throw StateError('unexpected schedule');
  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) =>
      throw StateError('unexpected analysis');
}

class _Device implements AlertDevice {
  bool optedIn = false, permission = false, unavailable = false;
  int requests = 0, tokens = 0, cancellations = 0;
  void Function(String)? tap;
  String? launch;
  @override
  Future<bool> read() async => optedIn;
  @override
  Future<void> write(bool value) async {
    optedIn = value;
  }

  @override
  Future<bool> allowed({bool request = false}) async {
    if (request) requests++;
    return permission;
  }

  @override
  Future<String?> register() async {
    tokens++;
    if (unavailable) throw StateError('unavailable');
    return 'device';
  }

  @override
  Future<void> cancel() async {
    cancellations++;
  }

  @override
  Future<String?> listen(void Function(String) onTap) async {
    tap = onTap;
    return launch;
  }
}

class _Display implements EstimateAlertDisplayDevice {
  bool optedIn = true, permission = true;
  int shown = 0;
  String? title, body, id;
  @override
  Future<bool> read() async => optedIn;
  @override
  Future<bool> allowed() async => permission;
  @override
  Future<void> show(String nextTitle, String nextBody, String attemptId) async {
    shown++;
    title = nextTitle;
    body = nextBody;
    id = attemptId;
  }
}

void main() {
  final attempt = PhotoAttempt.create('uid', portionDate, 1);
  final pending = Tier1Meal(
          id: 'meal',
          capturedAt: portionDate,
          name: 'Meal',
          photoPath: 'food.jpg',
          cloudConsent: true,
          revision: 1)
      .withAttempt(attempt);
  test('only current local attempts or their unedited result match alerts', () {
    expect(alertMeal([pending], attempt.id), pending);
    expect(alertMeal([], attempt.id), isNull);
    expect(alertMeal([pending.withRevision(2)], attempt.id), isNull);
    expect(alertMeal([pending], 'invalid'), isNull);
    expect(alertMeal([pending.withAnalysisPending(false)], attempt.id), isNull);
    final saved = Tier1Meal.fromJson(
        pending.withAnalysis(portionAnalysis()).withRevision(2).toJson());
    expect(alertMeal([saved], attempt.id), saved);
    expect(alertMeal([saved.confirmConsumption(1)], attempt.id), isNull);
    expect(
        alertMeal(
            [saved.withAttempt(PhotoAttempt.create('uid', portionDate, 3))],
            attempt.id),
        isNull);
    expect(
        estimateAlertKind({'kind': 'other', 'attemptId': attempt.id}), isNull);
    for (final kind in ['tier1_ready', 'tier1_failed']) {
      expect(estimateAlertKind({'kind': kind}), kind);
    }
    expect(estimateAlertKind({'kind': 'unknown', 'attemptId': attempt.id}),
        isNull);
  });
  test('display rechecks opt-in, permission and a pending failed meal',
      () async {
    final device = _Display();
    final store = _Saved(pending);
    final message = {'kind': 'tier1_failed', 'attemptId': attempt.id};
    expect(await displayEstimateAlert(message, store, device), isTrue);
    expect(device.shown, 1);
    expect(device.title, 'Estimate not finished');
    expect(device.body, 'Open Ravlo to try again or enter the meal yourself.');
    expect(device.id, attempt.id);

    expect(
        await displayEstimateAlert(
            {'kind': 'tier1_failed', 'attemptId': 1}, store, device),
        isFalse);
    device.optedIn = false;
    expect(await displayEstimateAlert(message, store, device), isFalse);
    device.optedIn = true;
    device.permission = false;
    expect(await displayEstimateAlert(message, store, device), isFalse);
    device.permission = true;
    store.meal = pending.withAnalysisPending(false);
    expect(await displayEstimateAlert(message, store, device), isFalse);
    expect(device.shown, 1);
  });
  test('completed attempt IDs stay out of portable records', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final photo =
        await File('${root.path}/food.jpg').writeAsBytes([255, 216, 255, 217]);
    final saved =
        Tier1Meal.fromJson({...pending.toJson(), 'photoPath': photo.path})
            .withAnalysis(portionAnalysis());
    expect(saved.completedAttemptId, attempt.id);
    final copy = await prepareMealCopy(saved, exportedAt: portionDate);
    expect(
        utf8.decode(copy['record']! as List<int>), isNot(contains(attempt.id)));
  });
  test(
      'no automatic prompts. Denial, failure, revoked permission and opt-out suppress delivery',
      () async {
    final device = _Device();
    final alerts = EstimateAlerts(device);
    await alerts.listen((_) => fail('unexpected navigation'));
    expect(await alerts.tokenForSubmit(), isNull);
    expect(device.requests, 0);
    expect(await alerts.setEnabled(true), isFalse);
    expect(device.tokens, 0);
    device.permission = true;
    device.unavailable = true;
    expect(await alerts.setEnabled(true), isFalse);
    expect(device.optedIn, isFalse);
    device.unavailable = false;
    expect(await alerts.setEnabled(true), isTrue);
    expect(await alerts.tokenForSubmit(), 'device');
    device.permission = false;
    expect(await alerts.tokenForSubmit(), isNull);
    device.permission = true;
    expect(await alerts.setEnabled(false), isFalse);
    expect(device.cancellations, 1);
    expect(await alerts.tokenForSubmit(), isNull);
    expect(device.requests, 3);
  });
  test('launch and warm taps respect opt-out and disposal', () async {
    final device = _Device()
      ..permission = true
      ..optedIn = true
      ..launch = attempt.id;
    final alerts = EstimateAlerts(device);
    final opened = <String>[];
    await alerts.listen(opened.add);
    expect(opened, [attempt.id]);
    device.tap!(attempt.id);
    await pumpEventQueue();
    expect(opened, hasLength(2));
    device.optedIn = false;
    device.tap!(attempt.id);
    await pumpEventQueue();
    device.optedIn = true;
    alerts.dispose();
    device.tap!(attempt.id);
    await pumpEventQueue();
    expect(opened, hasLength(2));
  });
  for (final (state, minutes) in [('ready', 0), ('missing', 0), ('missing', 11)]) {
    testWidgets(
        'tap after startup failure checks status only: $state, $minutes min old',
        (t) async {
      final live = PhotoAttempt.create(
          'uid', DateTime.now().subtract(Duration(minutes: minutes)), 1);
      final store = _Saved(pending.withAttempt(live));
      final cloud = _ColdCloud(state);
      final device = _Device()
        ..permission = true
        ..optedIn = true;
      await t.pumpWidget(Tier1App(
          store: store,
          camera: FakeCameraService(),
          cloud: cloud,
          alerts: EstimateAlerts(device)));
      await t.pumpAndSettle();
      expect(cloud.starts, 1);
      expect(cloud.requests, isEmpty);
      device.tap!(live.id);
      await t.pumpAndSettle();
      expect(cloud.requests, ['status']);
      if (state == 'ready') {
        expect(store.meal.completedAttemptId, live.id);
        expect(find.text('Check estimate'), findsNothing);
      } else if (minutes > 10) {
        // Never sent and too late to send: offer a fresh estimate.
        expect(store.meal.attempt, isNull);
        expect(find.text('Check estimate'), findsNothing);
        expect(find.text('Estimate photo'), findsOneWidget);
      } else {
        expect(store.meal.attempt?.id, live.id);
        expect(find.text('Check estimate'), findsOneWidget);
      }
    });
  }
  for (final cold in [true, false]) {
    testWidgets('alert opens matching saved meal once (cold: $cold)',
        (t) async {
      final saved = pending.withAnalysis(portionAnalysis()).withRevision(2);
      final device = _Device()
        ..permission = true
        ..optedIn = true;
      if (cold) device.launch = attempt.id;
      await t.pumpWidget(Tier1App(
          store: _Saved(saved),
          camera: FakeCameraService(),
          alerts: EstimateAlerts(device)));
      await t.pumpAndSettle();
      final nav = t.state<NavigatorState>(find.byType(Navigator));
      if (!cold) {
        device.tap!(PhotoAttempt.create('uid', portionDate, 1).id);
        await t.pumpAndSettle();
        expect(nav.canPop(), isFalse);
        device.tap!(attempt.id);
        await t.pumpAndSettle();
      }
      expect(nav.canPop(), isTrue);
      device.tap!(attempt.id);
      await t.pumpAndSettle();
      nav.pop();
      await t.pumpAndSettle();
      expect(nav.canPop(), isFalse);
    });
  }
  testWidgets('Profile shows permission help only after explicit opt-in fails',
      (tester) async {
    final device = _Device();
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            alerts: EstimateAlerts(device))));
    await tester.pumpAndSettle();
    expect(device.requests, 0);
    await tester.ensureVisible(find.text('Estimate alerts'));
    await tester.tap(find.text('Estimate alerts'));
    await tester.pumpAndSettle();
    expect(device.requests, 1);
    expect(find.textContaining('Android settings'), findsOneWidget);
    expect(device.optedIn, isFalse);
  });
}
