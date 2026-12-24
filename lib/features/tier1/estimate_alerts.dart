import 'dart:async';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import 'analysis_failure.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';
import 'photo_attempt.dart';

const _channel = 'tier1_estimates';
const _channelName = 'Estimate alerts';
const _notFinishedTitle = 'Estimate not finished';
const _notFinishedBody = 'Open Ravlo to try again or enter the meal yourself.';
const _readyTitle = 'Estimate ready';
const _readyBody = 'Open Ravlo to review your meal.';
const _maxAlertNameLength = 80;
final _alertKcalDigits = RegExp(r'^\d{1,5}$');
const estimateReminderDelay = Duration(minutes: 10, seconds: 30);
const _settings = InitializationSettings(
  android: AndroidInitializationSettings('ic_estimate'),
);
NotificationDetails _details(String body) => NotificationDetails(
      android: AndroidNotificationDetails(_channel, _channelName,
          visibility: NotificationVisibility.private,
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(body),
          onlyAlertOnce: true),
    );

int estimateAlertNotificationId(String attemptId) =>
    int.parse(attemptId.substring(0, 8), radix: 16) & 0x7fffffff;

/// A reminder must never clear or replace the ready or failed alert, which uses
/// its own ID derived from the same attempt.
int estimateReminderNotificationId(String attemptId) =>
    (int.parse(attemptId.substring(0, 8), radix: 16) ^ 0x5a5a5a5a) &
    0x7fffffff;

/// Scheduled at the end of the send window so the owner hears back even if no
/// background job may run.
class EstimateReminder {
  EstimateReminder(PhotoAttempt attempt)
      : attemptId = attempt.id,
        at = attempt.started.add(estimateReminderDelay);
  final String attemptId;
  final DateTime at;
  int get id => estimateReminderNotificationId(attemptId);
  String get title => _notFinishedTitle;
  String get body => _notFinishedBody;
  String get payload => attemptId;
}

String? estimateAlertKind(Map<String, dynamic> data) {
  final kind = data['kind'];
  return kind == 'tier1_ready' || kind == 'tier1_failed'
      ? kind as String
      : null;
}

bool _hasControlCharacters(String value) {
  for (final code in value.codeUnits) {
    if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) return true;
  }
  return false;
}

String? _validAlertName(Object? value) {
  if (value is! String) return null;
  final name = value.trim();
  if (name.isEmpty || _hasControlCharacters(name)) return null;
  return name.characters.take(_maxAlertNameLength).toString().trimRight();
}

/// Text from a message, or the exact number from a saved or recovered estimate.
String? _validAlertKcal(Object? value) {
  final text = value is num && value.isFinite && value >= 0
      ? value.round().toString()
      : value;
  return text is String && _alertKcalDigits.hasMatch(text) ? text : null;
}

/// Body for a ready alert, shared by the push handler and the background job.
/// The calories come first: a collapsed alert shows one line and real meal
/// names are longer than that.
String estimateReadyBody({Object? name, Object? kcal}) {
  final validName = _validAlertName(name);
  if (validName == null) return _readyBody;
  final validKcal = _validAlertKcal(kcal);
  return validKcal == null ? validName : '$validKcal kcal · $validName';
}

Tier1Meal? alertMeal(List<Tier1Meal> meals, String id) {
  if (!validEstimateReference(id)) return null;
  return meals.where((meal) {
    if (!meal.cloudConsent) return false;
    final attempt = meal.attempt;
    if (attempt != null) {
      return attempt.id == id && attempt.revision == meal.revision;
    }
    return !meal.analysisPending &&
        meal.analysis != null &&
        meal.completedAttemptId == id;
  }).firstOrNull;
}

abstract interface class AlertDevice {
  Future<bool> read();
  Future<void> write(bool value);
  Future<bool> allowed({bool request = false});
  Future<String?> register();
  Future<String?> listen(void Function(String) onTap);
  Future<void> cancel();
  Future<void> scheduleReminder(EstimateReminder reminder);
  Future<void> clearAlert(String attemptId);
  Future<void> clearReminder(String attemptId);
}

abstract interface class EstimateAlertDisplayDevice {
  Future<bool> read();
  Future<bool> allowed();
  Future<void> show(String title, String body, String attemptId);
  Future<void> clearReminder(String attemptId);
}

Future<bool> displayEstimateAlert(Map<String, dynamic> data,
    Tier1MealStore store, EstimateAlertDisplayDevice device) async {
  try {
    final kind = estimateAlertKind(data);
    final id = data['attemptId'];
    if (kind == null || !validEstimateReference(id)) return false;
    try {
      await device.clearReminder(id as String);
    } catch (_) {
      // A reminder failure must never hide a ready or failed alert.
    }
    if (!await device.read() || !await device.allowed()) return false;
    final meals = await store.load();
    final meal = alertMeal(meals, id);
    if (meal == null || (kind == 'tier1_failed' && meal.attempt?.id != id)) {
      return false;
    }
    if (!await device.read() || !await device.allowed()) return false;
    final saved = meal.completedAttemptId == id ? meal : null;
    await device.show(
        kind == 'tier1_failed' ? _notFinishedTitle : _readyTitle,
        kind == 'tier1_failed'
            ? _notFinishedBody
            : estimateReadyBody(
                name: saved?.name ?? data['name'],
                kcal: saved == null ? data['kcal'] : saved.served?.kcal),
        id);
    return true;
  } catch (_) {
    return false;
  }
}

class EstimateAlerts {
  EstimateAlerts(this._device);
  EstimateAlerts.android(Future<void> Function() initialize)
      : this(_AndroidAlerts(initialize));
  final AlertDevice _device;
  bool _disposed = false;

  Future<bool> enabled() async {
    try {
      return await _device.read() && await _device.allowed();
    } catch (_) {
      return false;
    }
  }

  Future<bool> setEnabled(bool value) async {
    try {
      if (!value) {
        await _device.write(false);
        await _device.cancel();
        return false;
      }
      if (!await _device.allowed(request: true)) return false;
      final token =
          await _device.register().timeout(const Duration(seconds: 10));
      if (token == null || token.isEmpty) return false;
      await _device.write(true);
      return true;
    } catch (_) {
      return enabled();
    }
  }

  Future<bool> scheduleReminder(PhotoAttempt attempt) async {
    try {
      if (!validEstimateReference(attempt.id) ||
          !await _device.read() ||
          !await _device.allowed()) {
        return false;
      }
      await _device.scheduleReminder(EstimateReminder(attempt));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> clearAlert(String attemptId) async {
    try {
      if (!validEstimateReference(attemptId)) return;
      await _device.clearAlert(attemptId);
    } catch (_) {
      // Optional alerts must never affect opening or deleting.
    }
  }

  Future<void> clearReminder(String attemptId) async {
    try {
      if (!validEstimateReference(attemptId)) return;
      await _device.clearReminder(attemptId);
    } catch (_) {
      // Optional reminders must never affect sending or recovery.
    }
  }

  Future<String?> tokenForSubmit() async {
    try {
      if (!await enabled()) return null;
      final token = await _device.register();
      return await enabled() ? token : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> listen(void Function(String) onTap) async {
    Future<void> open(String id) async {
      if (validEstimateReference(id) && await enabled() && !_disposed) {
        onTap(id);
      }
    }

    try {
      final launch = await _device.listen((id) => unawaited(open(id)));
      if (launch != null) await open(launch);
      if (!_disposed && await enabled()) await _device.register();
    } catch (_) {
      // Optional alerts must never interrupt camera startup or recovery.
    }
  }

  void dispose() => _disposed = true;
}

class _AndroidAlerts implements AlertDevice, EstimateAlertDisplayDevice {
  _AndroidAlerts(this.initialize);
  final Future<void> Function() initialize;
  final plugin = FlutterLocalNotificationsPlugin();
  static const _key = 'tier1.estimateAlerts';

  @override
  Future<bool> read() async =>
      await SharedPreferencesAsync().getBool(_key) ?? false;

  @override
  Future<void> write(bool value) =>
      SharedPreferencesAsync().setBool(_key, value);

  @override
  Future<bool> allowed({bool request = false}) async {
    final android = plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    if (request) await android.requestNotificationsPermission();
    return await android.areNotificationsEnabled() ?? false;
  }

  @override
  Future<String?> register() async {
    await initialize();
    FirebaseMessaging.onBackgroundMessage(_estimateAlert);
    return FirebaseMessaging.instance.getToken();
  }

  DidReceiveNotificationResponseCallback? _onTap;

  @override
  Future<String?> listen(void Function(String) onTap) async {
    _onTap = (response) {
      final id = response.payload;
      if (id != null) onTap(id);
    };
    await plugin.initialize(
        settings: _settings, onDidReceiveNotificationResponse: _onTap);
    final launch = await plugin.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp == true
        ? launch?.notificationResponse?.payload
        : null;
  }

  @override
  Future<void> cancel() async {
    for (final item in await plugin.getActiveNotifications()) {
      if (item.channelId == _channel && item.id != null) {
        await plugin.cancel(id: item.id!);
      }
    }
    // Switching alerts off clears scheduled reminders as well as shown ones.
    for (final item in await plugin.pendingNotificationRequests()) {
      if (validEstimateReference(item.payload)) {
        await plugin.cancel(id: item.id);
      }
    }
  }

  @override
  Future<void> scheduleReminder(EstimateReminder reminder) async {
    await plugin.initialize(
        settings: _settings, onDidReceiveNotificationResponse: _onTap);
    await plugin.zonedSchedule(
      id: reminder.id,
      title: reminder.title,
      body: reminder.body,
      scheduledDate: tz.TZDateTime.from(reminder.at.toUtc(), tz.UTC),
      notificationDetails: _details(reminder.body),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: reminder.payload,
    );
  }

  @override
  Future<void> clearAlert(String attemptId) async {
    if (!validEstimateReference(attemptId)) return;
    final ids = {
      estimateAlertNotificationId(attemptId),
      estimateReminderNotificationId(attemptId),
    };
    // cancel() also removes a scheduled notification, so only cancel active IDs.
    for (final item in await plugin.getActiveNotifications()) {
      if (ids.contains(item.id)) await plugin.cancel(id: item.id!);
    }
  }

  @override
  Future<void> clearReminder(String attemptId) async {
    if (!validEstimateReference(attemptId)) return;
    // On Android cancelling an ID removes a shown and a scheduled notification.
    await plugin.cancel(id: estimateReminderNotificationId(attemptId));
  }

  @override
  Future<void> show(String title, String body, String attemptId) async {
    await plugin.initialize(settings: _settings);
    if (!await allowed() || !await read()) return;
    await plugin.show(
      id: estimateAlertNotificationId(attemptId),
      title: title,
      body: body,
      payload: attemptId,
      notificationDetails: _details(body),
    );
  }
}

// Data messages only. Re-read local consent in this isolate before displaying
// anything. Only the main isolate may write a recovered estimate.
@pragma('vm:entry-point')
Future<void> _estimateAlert(RemoteMessage message) async {
  try {
    final kind = estimateAlertKind(message.data);
    if (kind == null) return;
    await displayEstimateAlertForAttempt(message.data['attemptId'] as String?,
        failed: kind == 'tier1_failed',
        name: message.data['name'],
        kcal: message.data['kcal']);
  } catch (_) {
    // Unavailable private storage or permission. No sensitive diagnostics.
  }
}

Future<void> displayEstimateAlertForAttempt(String? id,
    {required bool failed, Object? name, Object? kcal}) async {
  if (id == null || !Platform.isAndroid) return;
  final documents = await getApplicationDocumentsDirectory();
  final store = Tier1MealStore(Directory('${documents.path}/tier1'));
  await displayEstimateAlert({
    'kind': failed ? 'tier1_failed' : 'tier1_ready',
    'attemptId': id,
    if (name != null) 'name': name,
    if (kcal != null) 'kcal': kcal,
  }, store, _AndroidAlerts(() async {}));
}
