import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:calorix/features/tier1/estimate_alerts.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/meal_export.dart';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/core/time/clock.dart';
import 'package:timezone/timezone.dart' as tz;
import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';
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
  bool failRead = false, failAlert = false, failReminder = false;
  int requests = 0, tokens = 0, cancellations = 0;
  void Function(String)? tap;
  String? launch;
  final reminders = <EstimateReminder>[];
  final cleared = <String>[];
  final pending = <int>{};
  final shown = <int>{};
  @override
  Future<bool> read() async {
    if (failRead) throw StateError('read unavailable');
    return optedIn;
  }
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
    pending.clear();
    shown.clear();
  }

  @override
  Future<void> scheduleReminder(EstimateReminder reminder) async {
    if (failReminder) throw StateError('reminder unavailable');
    reminders.add(reminder);
    pending.add(reminder.id);
  }

  @override
  Future<void> clearAlert(String attemptId) async {
    if (failAlert) throw StateError('alert unavailable');
    shown.remove(estimateAlertNotificationId(attemptId));
    shown.remove(estimateReminderNotificationId(attemptId));
  }

  @override
  Future<void> clearReminder(String attemptId) async {
    if (failReminder) throw StateError('reminder unavailable');
    cleared.add(attemptId);
    final id = estimateReminderNotificationId(attemptId);
    pending.remove(id);
    shown.remove(id);
  }

  @override
  Future<String?> listen(void Function(String) onTap) async {
    tap = onTap;
    return launch;
  }
}

class _Display implements EstimateAlertDisplayDevice {
  bool optedIn = true, permission = true, failClear = false;
  int shown = 0;
  String? title, body, id;
  final events = <String>[];
  @override
  Future<bool> read() async => optedIn;
  @override
  Future<bool> allowed() async => permission;
  @override
  Future<void> clearReminder(String attemptId) async {
    if (failClear) throw StateError('reminder unavailable');
    events.add('clear:$attemptId');
  }

  @override
  Future<void> show(String nextTitle, String nextBody, String attemptId) async {
    shown++;
    title = nextTitle;
    body = nextBody;
    id = attemptId;
    events.add('show:$attemptId');
  }
}

class _MemoryStore extends Tier1MealStore {
  _MemoryStore(this.meal) : super(Directory('.'));
  Tier1Meal? meal;
  @override
  Future<List<Tier1Meal>> load() async => meal == null ? [] : [meal!];
  @override
  Future<void> save(Tier1Meal value) async {
    meal = value.withRevision(meal == null ? 1 : meal!.revision + 1);
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal value, int expected) async {
    if (meal == null || meal!.revision != expected) return false;
    meal = value.withRevision(expected + 1);
    return true;
  }

  @override
  Future<void> delete(String id) async => meal = null;
}

class _OfflineCloud implements RecoveryCloud {
  @override
  Future<String?> owner({required bool signIn}) async => 'owner';
  @override
  Future<EstimateDispatch> schedule(String attemptId) async =>
      EstimateDispatch.queuedOffline;
  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
          {String? photoPath, required Future<bool> Function() stillCurrent}) =>
      throw StateError('unexpected request');
  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) =>
      throw StateError('unexpected analysis');
}

class _StatusCloud implements RecoveryCloud {
  final response = Completer<Map<String, dynamic>>();
  int requests = 0;
  @override
  Future<String?> owner({required bool signIn}) async => 'owner';
  @override
  Future<EstimateDispatch> schedule(String attemptId) async =>
      EstimateDispatch.sendNow;
  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath, required Future<bool> Function() stillCurrent}) {
    requests++;
    return response.future;
  }

  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) =>
      throw StateError('unexpected analysis');
}

Tier1Meal _attemptMeal(PhotoAttempt attempt) => Tier1Meal(
        id: 'portion',
        capturedAt: portionDate,
        name: 'Portion meal',
        served: Tier1Nutrients(
            kcal: 427.5, proteinG: 12.88, carbsG: 31.4, fatG: 28.03),
        photoPath: '/portion-widget-missing-photo.jpg',
        cloudConsent: true,
        revision: 1)
    .withAttempt(attempt);

Future<void> _visible(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 150, scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(f), alignment: .5);
  await t.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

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
  test('ready alert prefers the saved meal name and rounded kcal', () async {
    final base = pending.withAnalysis(portionAnalysis()).withRevision(2);
    final record = base.toJson();
    final saved = Tier1Meal.fromJson({
      ...record,
      'name': 'Chicken rice bowl',
      'served': {
        ...(record['served'] as Map<String, dynamic>),
        'kcal': 620.0,
      },
    });
    expect(saved.completedAttemptId, attempt.id);
    final device = _Display();
    expect(
        await displayEstimateAlert({
          'kind': 'tier1_ready',
          'attemptId': attempt.id,
          'name': 'Message name',
          'kcal': '999',
        }, _Saved(saved), device),
        isTrue);
    expect(device.title, 'Estimate ready');
    expect(device.body, '620 kcal · Chicken rice bowl');
    expect(device.id, attempt.id);
  });

  test('ready alert rounds the saved meal served kcal', () async {
    final saved = pending.withAnalysis(portionAnalysis()).withRevision(2);
    final device = _Display();
    expect(
        await displayEstimateAlert({
          'kind': 'tier1_ready',
          'attemptId': attempt.id,
          'name': 'Message name',
          'kcal': '620',
        }, _Saved(saved), device),
        isTrue);
    expect(device.body, '428 kcal · Portion meal');
  });

  test('ready alert uses a valid message name and kcal without a saved estimate',
      () async {
    final device = _Display();
    expect(
        await displayEstimateAlert({
          'kind': 'tier1_ready',
          'attemptId': attempt.id,
          'name': '  Chicken rice bowl  ',
          'kcal': '620',
        }, _Saved(pending), device),
        isTrue);
    expect(device.title, 'Estimate ready');
    expect(device.body, '620 kcal · Chicken rice bowl');
    expect(device.id, attempt.id);
  });

  test('ready alert shows only a valid name when kcal is missing or invalid',
      () async {
    for (final kcal in [null, '', '12.5', '-3', '123456']) {
      final device = _Display();
      expect(
          await displayEstimateAlert({
            'kind': 'tier1_ready',
            'attemptId': attempt.id,
            'name': 'Chicken rice bowl',
            if (kcal != null) 'kcal': kcal,
          }, _Saved(pending), device),
          isTrue);
      expect(device.title, 'Estimate ready');
      expect(device.body, 'Chicken rice bowl');
    }
  });

  test('ready alert rejects missing or control-character names',
      () async {
    for (final name in [
      null,
      '',
      '   ',
      'Chicken\nrice bowl',
      'Chicken\u0000rice bowl',
      42,
    ]) {
      final device = _Display();
      expect(
          await displayEstimateAlert({
            'kind': 'tier1_ready',
            'attemptId': attempt.id,
            if (name != null) 'name': name,
            'kcal': '620',
          }, _Saved(pending), device),
          isTrue);
      expect(device.title, 'Estimate ready');
      expect(device.body, 'Open Ravlo to review your meal.');
    }
  });

  test('ready alert rounds the exact kcal from the background job', () async {
    for (final (kcal, body) in [
      (427.50000000000006, '428 kcal · Portion meal'),
      (0.0, '0 kcal · Portion meal'),
      (-3.0, 'Portion meal'),
      (double.nan, 'Portion meal'),
    ]) {
      final device = _Display();
      expect(
          await displayEstimateAlert({
            'kind': 'tier1_ready',
            'attemptId': attempt.id,
            'name': 'Portion meal',
            'kcal': kcal,
          }, _Saved(pending), device),
          isTrue);
      expect(device.body, body);
    }
  });

  test('ready alert shortens a long name without splitting a character', () {
    expect(estimateReadyBody(name: 'a' * 200, kcal: '620'),
        '620 kcal · ${'a' * 80}');
    expect(estimateReadyBody(name: '${'a' * 79}🍚b', kcal: '620'),
        '620 kcal · ${'a' * 79}🍚');
  });

  test('ready alert keeps an 80-character name', () async {
    final name = 'a' * 80;
    final device = _Display();
    expect(
        await displayEstimateAlert({
          'kind': 'tier1_ready',
          'attemptId': attempt.id,
          'name': name,
          'kcal': '620',
        }, _Saved(pending), device),
        isTrue);
    expect(device.body, '620 kcal · $name');
  });

  test('failed alert ignores ready details and keeps its text', () async {
    final device = _Display();
    expect(
        await displayEstimateAlert({
          'kind': 'tier1_failed',
          'attemptId': attempt.id,
          'name': 'Chicken rice bowl',
          'kcal': '620',
        }, _Saved(pending), device),
        isTrue);
    expect(device.title, 'Estimate not finished');
    expect(device.body, 'Open Ravlo to try again or enter the meal yourself.');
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
  for (final (state, minutes) in [
    ('ready', 0),
    ('missing', 0),
    ('missing', 11)
  ]) {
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
  test('the offline reminder uses the failure text at 10:30 with its own ID',
      () async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final alerts = EstimateAlerts(device);
    expect(await alerts.scheduleReminder(attempt), isTrue);
    final reminder = device.reminders.single;
    expect(reminder.at,
        attempt.started.add(const Duration(minutes: 10, seconds: 30)));
    expect(reminder.title, 'Estimate not finished');
    expect(
        reminder.body, 'Open Ravlo to try again or enter the meal yourself.');
    expect(reminder.payload, attempt.id);
    expect(reminder.id, estimateReminderNotificationId(attempt.id));
    expect(reminder.id, isNot(estimateAlertNotificationId(attempt.id)));
    expect(reminder.id, inInclusiveRange(0, 0x7fffffff));
    expect(device.pending, {reminder.id});
  });

  test('no reminder is scheduled when alerts are off or not allowed', () async {
    final device = _Device();
    final alerts = EstimateAlerts(device);
    expect(await alerts.scheduleReminder(attempt), isFalse);
    expect(device.reminders, isEmpty);
    device.optedIn = true;
    expect(await alerts.scheduleReminder(attempt), isFalse);
    expect(device.reminders, isEmpty);
    device.permission = true;
    expect(await alerts.scheduleReminder(attempt), isTrue);
    expect(device.reminders, hasLength(1));
  });

  test('a failing reminder device returns false and never throws', () async {
    final device = _Device()
      ..optedIn = true
      ..permission = true
      ..failReminder = true;
    final alerts = EstimateAlerts(device);
    expect(await alerts.scheduleReminder(attempt), isFalse);
    await alerts.clearReminder(attempt.id);
    expect(device.reminders, isEmpty);
  });

  test('switching alerts off clears pending and shown notifications', () async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final alerts = EstimateAlerts(device);
    expect(await alerts.scheduleReminder(attempt), isTrue);
    device.shown.add(estimateAlertNotificationId(attempt.id));
    expect(device.pending, isNotEmpty);
    expect(device.shown, isNotEmpty);
    expect(await alerts.setEnabled(false), isFalse);
    expect(device.cancellations, 1);
    expect(device.pending, isEmpty);
    expect(device.shown, isEmpty);
  });

  test('a ready or failed message clears the reminder before showing the alert',
      () async {
    for (final kind in ['tier1_ready', 'tier1_failed']) {
      final device = _Display();
      expect(
          await displayEstimateAlert(
              {'kind': kind, 'attemptId': attempt.id}, _Saved(pending), device),
          isTrue);
      expect(device.events, ['clear:${attempt.id}', 'show:${attempt.id}']);
    }
  });

  test('a failing reminder clear never hides a ready or failed alert',
      () async {
    final device = _Display()..failClear = true;
    expect(
        await displayEstimateAlert(
            {'kind': 'tier1_ready', 'attemptId': attempt.id},
            _Saved(pending),
            device),
        isTrue);
    expect(device.shown, 1);
  });

  testWidgets(
      'sending while offline schedules the 10:30 reminder and keeps the attempt',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final store = _MemoryStore(portionMeal(photo: true));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: _OfflineCloud(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await _visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pumpAndSettle();
    final queued = store.meal!.attempt!;
    expect(device.reminders, hasLength(1));
    expect(device.reminders.single.attemptId, queued.id);
    expect(device.reminders.single.at,
        queued.started.add(const Duration(minutes: 10, seconds: 30)));
    expect(find.text('Check estimate'), findsOneWidget);
  });

  testWidgets('a failing reminder device never breaks an offline send',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true
      ..failReminder = true;
    final store = _MemoryStore(portionMeal(photo: true));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: _OfflineCloud(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await _visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pumpAndSettle();
    expect(device.reminders, isEmpty);
    expect(store.meal!.attempt, isNotNull);
    expect(find.text('Check estimate'), findsOneWidget);
  });

  testWidgets(
      'opening a pending meal clears its shown alert but keeps its reminder',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    final reminderId = estimateReminderNotificationId(attempt.id);
    device.shown.add(estimateAlertNotificationId(attempt.id));
    device.pending.add(reminderId);
    final store = _MemoryStore(_attemptMeal(attempt));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    expect(device.shown, isEmpty);
    expect(device.pending, {reminderId});
    expect(device.cleared, isEmpty);
  });

  testWidgets('opening a pending meal clears a reminder that has been shown',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    device.shown.add(estimateReminderNotificationId(attempt.id));
    final store = _MemoryStore(_attemptMeal(attempt));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    expect(device.shown, isEmpty);
  });

  testWidgets('opening a completed meal clears its shown alert', (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    device.shown.add(estimateAlertNotificationId(attempt.id));
    final saved =
        _attemptMeal(attempt).withAnalysis(portionAnalysis()).withRevision(2);
    final store = _MemoryStore(saved);
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    expect(store.meal!.completedAttemptId, attempt.id);
    expect(device.shown, isEmpty);
  });

  testWidgets('a failing alert device never blocks opening or deleting a meal',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true
      ..failAlert = true
      ..failReminder = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    final store = _MemoryStore(_attemptMeal(attempt));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    expect(find.byTooltip('Delete meal'), findsOneWidget);
    await t.tap(find.byTooltip('Delete meal'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(store.meal, isNull);
    expect(find.byTooltip('Delete meal'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('deleting a meal clears its alert and its reminder', (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    device.shown.add(estimateAlertNotificationId(attempt.id));
    device.pending.add(estimateReminderNotificationId(attempt.id));
    final store = _MemoryStore(_attemptMeal(attempt));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Delete meal'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(device.cleared, [attempt.id]);
    expect(device.shown, isEmpty);
    expect(device.pending, isEmpty);
    expect(store.meal, isNull);
  });

  testWidgets(
      'editing a meal so its attempt no longer applies clears the reminder',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final attempt = PhotoAttempt.create('owner', portionDate, 1);
    final store = _MemoryStore(_attemptMeal(attempt));
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await _visible(t, find.byTooltip('Edit totals'));
    await t.tap(find.byTooltip('Edit totals'));
    await t.pumpAndSettle();
    final name = find.byKey(const ValueKey('meal-name-input'));
    await _visible(t, name);
    await t.enterText(name, 'Edited meal');
    await t.pumpAndSettle();
    await _visible(t, find.text('Save meal'));
    await t.tap(find.text('Save meal').hitTestable());
    await t.pumpAndSettle();
    expect(device.cleared, [attempt.id]);
    expect(store.meal!.attempt, isNull);
  });

  for (final state in ['ready', 'failed']) {
    testWidgets('a foreground estimate that is $state clears the reminder',
        (t) async {
      final device = _Device()
        ..optedIn = true
        ..permission = true;
      final store = _MemoryStore(portionMeal(photo: true));
      final cloud = _StatusCloud();
      await t.pumpWidget(Tier1App(
          store: store,
          camera: FakeCameraService(),
          cloud: cloud,
          alerts: EstimateAlerts(device),
          clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
      await t.pumpAndSettle();
      await t.tap(find.text('History'));
      await t.pumpAndSettle();
      await openSavedMeal(t, 'Portion meal');
      await t.pumpAndSettle();
      await _visible(t, find.text('Estimate photo'));
      await t.tap(find.text('Estimate photo'));
      await t.pumpAndSettle();
      await t.tap(find.text('Send photo'));
      await t.pump();
      final id = store.meal!.attempt!.id;
      cloud.response.complete(state == 'failed'
          ? {'state': 'failed'}
          : {'state': 'ready', 'estimate': portionAnalysis()});
      await t.pumpAndSettle();
      expect(device.cleared, [id]);
      expect(store.meal!.attempt, isNull);
      if (state == 'ready') expect(store.meal!.analysis, isNotNull);
    });
  }

  for (final scenario in ['ready', 'failed', 'discarded']) {
    testWidgets('foreground recovery clears the reminder when: $scenario',
        (t) async {
      final device = _Device()
        ..optedIn = true
        ..permission = true;
      final attempt = PhotoAttempt.create('owner', portionDate, 1);
      final store = _MemoryStore(_attemptMeal(attempt));
      final cloud = _StatusCloud();
      await t.pumpWidget(Tier1App(
          store: store,
          camera: FakeCameraService(),
          cloud: cloud,
          alerts: EstimateAlerts(device),
          clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
      await t.pumpAndSettle();
      expect(cloud.requests, 1);
      if (scenario == 'discarded') {
        store.meal = store.meal!.withRevision(2);
      }
      cloud.response.complete(scenario == 'failed'
          ? {'state': 'failed'}
          : {'state': 'ready', 'estimate': portionAnalysis()});
      await t.pumpAndSettle();
      expect(device.cleared, [attempt.id]);
      if (scenario == 'ready') {
        expect(store.meal!.analysis, isNotNull);
        expect(store.meal!.completedAttemptId, attempt.id);
      } else if (scenario == 'failed') {
        expect(store.meal!.attempt, isNull);
        expect(store.meal!.analysis, isNull);
      } else {
        expect(store.meal!.analysis, isNull);
        expect(store.meal!.name, 'Portion meal');
      }
    });
  }

  testWidgets('pending analysis reflects alert availability and refreshes on resume',
      (t) async {
    final device = _Device()
      ..optedIn = true
      ..permission = true;
    final store = _MemoryStore(portionMeal(photo: true));
    final cloud = _StatusCloud();
    await t.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        cloud: cloud,
        alerts: EstimateAlerts(device),
        clock: FakeClock(tz.TZDateTime.utc(2026, 11, 8, 12))));
    await t.pumpAndSettle();
    await t.tap(find.text('History'));
    await t.pumpAndSettle();
    await openSavedMeal(t, 'Portion meal');
    await t.pumpAndSettle();
    await _visible(t, find.text('Estimate photo'));
    await t.tap(find.text('Estimate photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send photo'));
    await t.pump();
    expect(find.text("We'll alert you when your estimate is ready."),
        findsOneWidget);

    device.permission = false;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pump();
    expect(find.text('Your estimate will be here when you come back.'),
        findsOneWidget);
    expect(find.text("We'll alert you when your estimate is ready."), findsNothing);

    device.permission = true;
    device.failRead = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pump();
    expect(find.text('Your estimate will be here when you come back.'),
        findsOneWidget);

    device.failRead = false;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pump();
    expect(find.text("We'll alert you when your estimate is ready."),
        findsOneWidget);

    cloud.response.completeError(Exception('stop pending'));
    await t.pumpAndSettle();
  });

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
