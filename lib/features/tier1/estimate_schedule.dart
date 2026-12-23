import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:workmanager/workmanager.dart';

import 'estimate_recovery.dart';

const estimateTask = 'tier1-photo-estimate';
const queuedEstimateTask = 'tier1-photo-queued';
const maxEstimateRound = 10;
const _firstRoundPolls = 30;
const _laterRoundPolls = 60;
const _minimumRoundDuration = Duration(seconds: 60);
const _hintChannel = MethodChannel('com.calorix.calorix/estimate_offline_hint');

String estimateTaskName(String id, int round) => '$estimateTask-$id-$round';
String estimateTaskTag(String id) => '$estimateTask-$id';

Future<void> registerEstimateTask(Workmanager manager, String id,
        {required bool offline, int round = 0}) =>
    manager.registerOneOffTask(
      estimateTaskName(id, round),
      offline ? queuedEstimateTask : estimateTask,
      inputData: {'attempt': id, 'round': round},
      existingWorkPolicy: ExistingWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.connected),
      expedited: offline,
      initialDelay: offline ? Duration.zero : const Duration(seconds: 15),
      outOfQuotaPolicy:
          offline ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null,
      tag: estimateTaskTag(id),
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
/// Round 0 polls for up to 30 s and later rounds for up to 60 s.
/// Each check reloads the meal, checks consent and queries status first.
Future<bool> runQueuedEstimate({
  required Future<bool> Function() checkOffline,
  required Future<bool> Function() checkEstimate,
  required Future<void> Function(Duration) pause,
  int round = 0,
}) async {
  final polls = round == 0 ? _firstRoundPolls : _laterRoundPolls;
  try {
    for (var tick = 0; tick < polls; tick++) {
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

/// Runs one queued round. If it ends without an answer while the saved meal
/// can still be sent, the next expedited round is registered and the current
/// one finishes with `true`. A failed round lasts at least 60 s before that
/// registration so a captive portal cannot use up the expedited quota.
Future<bool> runQueuedEstimateRound({
  required int round,
  required Future<bool> Function() checkOffline,
  required Future<bool> Function() checkEstimate,
  required Future<void> Function(Duration) pause,
  required Future<bool> Function() canContinue,
  required Future<void> Function(int round) registerNext,
  required DateTime Function() now,
}) async {
  final started = now();
  if (await runQueuedEstimate(
      round: round,
      checkOffline: checkOffline,
      checkEstimate: checkEstimate,
      pause: pause)) {
    return true;
  }
  if (round >= maxEstimateRound) return true;
  final remaining = _minimumRoundDuration - now().difference(started);
  if (remaining > Duration.zero) await pause(remaining);
  bool canSend;
  try {
    canSend = await canContinue();
  } catch (_) {
    return false;
  }
  if (!canSend) return true;
  try {
    await registerNext(round + 1);
  } catch (_) {
    return false;
  }
  return true;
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
