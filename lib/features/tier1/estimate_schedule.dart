import 'dart:io';

import 'package:flutter/services.dart';
import 'package:workmanager/workmanager.dart';

import 'estimate_recovery.dart';

const estimateTask = 'tier1-photo-estimate';
const _hintChannel = MethodChannel('com.calorix.calorix/estimate_offline_hint');

Future<void> registerEstimateTask(Workmanager manager, String id,
        {required bool offline}) =>
    manager.registerOneOffTask(
      '$estimateTask-$id',
      estimateTask,
      inputData: {'attempt': id},
      existingWorkPolicy: ExistingWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
      expedited: offline,
      initialDelay: offline ? Duration.zero : const Duration(seconds: 15),
      outOfQuotaPolicy:
          offline ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null,
    );

Future<bool> offlineDispatchHint() async {
  if (!Platform.isAndroid) return false;
  return await _hintChannel
          .invokeMethod<bool>('isLikelyOffline')
          .timeout(const Duration(milliseconds: 350)) ??
      false;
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
    if (await offlineHint()) {
      await queueOffline(attemptId);
      return EstimateDispatch.queuedOffline;
    }
  } catch (_) {
    // A missing hint or failed expedited request must not prevent sending.
  }
  await scheduleOnline(attemptId);
  return EstimateDispatch.sendNow;
}
