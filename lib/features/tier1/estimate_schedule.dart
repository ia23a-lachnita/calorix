import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:workmanager/workmanager.dart';

import 'estimate_recovery.dart';

const estimateTask = 'tier1-photo-estimate';
const queuedEstimateTask = 'tier1-photo-queued';
const _hintChannel = MethodChannel('com.calorix.calorix/estimate_offline_hint');

Future<void> registerEstimateTask(Workmanager manager, String id,
        {required bool offline}) =>
    manager.registerOneOffTask(
      '$estimateTask-$id',
      offline ? queuedEstimateTask : estimateTask,
      inputData: {'attempt': id},
      existingWorkPolicy: ExistingWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
      expedited: offline,
      initialDelay: offline ? Duration.zero : const Duration(seconds: 15),
      outOfQuotaPolicy:
          offline ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null,
    );

// A VPN interface can stay validated when Wi-Fi disappears on Android.
bool likelyOffline(List<ConnectivityResult> paths) => paths.every((path) =>
    path == ConnectivityResult.none || path == ConnectivityResult.vpn);

Future<bool> noVisibleTransport() async =>
    likelyOffline(await Connectivity().checkConnectivity());

Future<bool> offlineDispatchHint() async {
  if (!Platform.isAndroid) return false;
  return await _hintChannel.invokeMethod<bool>('canExpedite') == true &&
      await noVisibleTransport();
}

/// Android may start a connected job while only a VPN tunnel remains.
/// A working VPN can also hide its underlying transport, so bound the wait.
/// Each check reloads the meal, checks consent and queries status first.
Future<bool> runQueuedEstimate({
  required Future<bool> Function() checkOffline,
  required Future<bool> Function() checkEstimate,
  required Future<void> Function(Duration) pause,
}) async {
  try {
    for (var tick = 0; tick < 30; tick++) {
      if (!await checkOffline().timeout(const Duration(seconds: 1))) break;
      await pause(const Duration(seconds: 1));
    }
  } catch (_) {
    // Network hints are optional. Let the actual request decide.
  }
  if (await checkEstimate()) return true;
  // The transport can appear just before the new route starts working.
  await pause(const Duration(seconds: 2));
  return checkEstimate();
}

/// Offline sends wait for connectivity. Online sends start immediately
/// and leave a delayed backup in case Android stops the process.
Future<EstimateDispatch> decideEstimateDispatch(
  String attemptId, {
  required Future<bool> Function() offlineHint,
  required Future<void> Function(String attemptId) queueOffline,
  required Future<void> Function(String attemptId) scheduleOnline,
}) async {
  try {
    if (await offlineHint().timeout(const Duration(milliseconds: 350))) {
      await queueOffline(attemptId);
      return EstimateDispatch.queuedOffline;
    }
  } catch (_) {
    // A missing hint or failed expedited request must not prevent sending.
  }
  await scheduleOnline(attemptId);
  return EstimateDispatch.sendNow;
}
