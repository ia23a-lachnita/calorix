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

String? readyAttempt(Map<String, dynamic> data) {
  final id = data['attemptId'];
  return data['kind'] == 'tier1_ready' && validEstimateReference(id)
      ? id as String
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

class _AndroidAlerts implements AlertDevice {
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
    FirebaseMessaging.onBackgroundMessage(_estimateReady);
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
}

// Data messages only. Re-read local consent in this isolate before displaying
// anything. Only the main isolate may write a recovered estimate.
@pragma('vm:entry-point')
Future<void> _estimateReady(RemoteMessage message) async {
  try {
    final id = readyAttempt(message.data);
    if (id == null || !Platform.isAndroid) return;
    final device = _AndroidAlerts(() async {});
    if (!await device.read()) return;
    final documents = await getApplicationDocumentsDirectory();
    final store = Tier1MealStore(Directory('${documents.path}/tier1'));
    if (alertMeal(await store.load(), id) == null) return;
    await device.plugin.initialize(settings: _settings);
    if (!await device.allowed() || !await device.read()) return;
    await device.plugin.show(
      id: int.parse(id.substring(0, 8), radix: 16) & 0x7fffffff,
      title: 'Estimate ready',
      body: 'Open Ravlo to review your meal.',
      payload: id,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(_channel, 'Estimate alerts',
            visibility: NotificationVisibility.private,
            importance: Importance.high,
            priority: Priority.high,
            onlyAlertOnce: true),
      ),
    );
  } catch (_) {
    // Unavailable private storage or permission. No sensitive diagnostics.
  }
}
