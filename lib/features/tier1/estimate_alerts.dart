import 'dart:async';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analysis_failure.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';

const _channel = 'tier1_estimates';
const _settings = InitializationSettings(
  android: AndroidInitializationSettings('ic_estimate'),
);

String? estimateAlertKind(Map<String, dynamic> data) {
  final kind = data['kind'];
  return kind == 'tier1_ready' || kind == 'tier1_failed'
      ? kind as String
      : null;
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
}

abstract interface class EstimateAlertDisplayDevice {
  Future<bool> read();
  Future<bool> allowed();
  Future<void> show(String title, String body, String attemptId);
}

Future<bool> displayEstimateAlert(Map<String, dynamic> data,
    Tier1MealStore store, EstimateAlertDisplayDevice device) async {
  try {
    final kind = estimateAlertKind(data);
    final id = data['attemptId'];
    if (kind == null ||
        !validEstimateReference(id) ||
        !await device.read() ||
        !await device.allowed()) {
      return false;
    }
    final meals = await store.load();
    final meal = alertMeal(meals, id as String);
    if (meal == null || (kind == 'tier1_failed' && meal.attempt?.id != id)) {
      return false;
    }
    if (!await device.read() || !await device.allowed()) return false;
    await device.show(
        kind == 'tier1_failed' ? 'Estimate not finished' : 'Estimate ready',
        kind == 'tier1_failed'
            ? 'Open Ravlo to try again or enter the meal yourself.'
            : 'Open Ravlo to review your meal.',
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

  @override
  Future<String?> listen(void Function(String) onTap) async {
    await plugin.initialize(
        settings: _settings,
        onDidReceiveNotificationResponse: (response) {
          final id = response.payload;
          if (id != null) onTap(id);
        });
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
  }

  @override
  Future<void> show(String title, String body, String attemptId) async {
    await plugin.initialize(settings: _settings);
    if (!await allowed() || !await read()) return;
    await plugin.show(
      id: int.parse(attemptId.substring(0, 8), radix: 16) & 0x7fffffff,
      title: title,
      body: body,
      payload: attemptId,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(_channel, 'Estimate alerts',
            visibility: NotificationVisibility.private,
            importance: Importance.high,
            priority: Priority.high,
            onlyAlertOnce: true),
      ),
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
        failed: kind == 'tier1_failed');
  } catch (_) {
    // Unavailable private storage or permission. No sensitive diagnostics.
  }
}

Future<void> displayEstimateAlertForAttempt(String? id,
    {required bool failed}) async {
  if (id == null || !Platform.isAndroid) return;
  final documents = await getApplicationDocumentsDirectory();
  final store = Tier1MealStore(Directory('${documents.path}/tier1'));
  await displayEstimateAlert({
    'kind': failed ? 'tier1_failed' : 'tier1_ready',
    'attemptId': id,
  }, store, _AndroidAlerts(() async {}));
}
