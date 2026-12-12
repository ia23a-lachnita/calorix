import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'analysis_failure.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';
import 'meal_analysis_operation.dart';
import 'photo_attempt.dart';
import 'tier1_cloud.dart';

export 'photo_attempt.dart';

/// Alert registration and pending meals can reach Firebase on the same frame.
/// Share only the in-flight call so a failed startup can be tried again.
class PhotoCloudInitializer {
  PhotoCloudInitializer(this._initialize);

  final Future<void> Function() _initialize;
  Future<void>? _pending;

  Future<void> call() => _pending ??=
      Future<void>.sync(_initialize).whenComplete(() {
        _pending = null;
      });
}

enum EstimateDispatch { sendNow, queuedOffline }

abstract interface class RecoveryCloud implements Tier1Cloud {
  Future<String> owner({required bool signIn});
  Future<EstimateDispatch> schedule(String attemptId);
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath, required Future<bool> Function() stillCurrent});
}

class FirebaseRecoveryCloud extends FirebaseTier1Cloud
    implements RecoveryCloud {
  FirebaseRecoveryCloud(super.initialize, this.scheduleBackup,
      {this.alertToken});
  final Future<String?> Function()? alertToken;
  final Future<EstimateDispatch> Function(String) scheduleBackup;

  @override
  Future<EstimateDispatch> schedule(String attemptId) =>
      scheduleBackup(attemptId);

  @override
  Future<String> owner({required bool signIn}) async {
    await initialize();
    final auth = FirebaseAuth.instance;
    if (signIn && auth.currentUser == null) await auth.signInAnonymously();
    final uid = auth.currentUser?.uid;
    if (uid == null) throw const AnalysisFailure(EstimateFailure.auth);
    return sha256.convert(utf8.encode(uid)).toString();
  }

  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath,
      required Future<bool> Function() stillCurrent}) async {
    final bytes = photoPath == null ? null : await compressedPhoto(photoPath);
    String? token;
    if (bytes != null && alertToken != null) {
      try {
        token = await alertToken!().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Token lookup must not prevent an upload.
      }
    }
    if (!await stillCurrent()) throw const _Changed();
    if (await owner(signIn: false) != attempt.owner) {
      throw const AnalysisFailure(EstimateFailure.auth);
    }
    final response = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('recoverTier1Meal',
            options: HttpsCallableOptions(
                timeout: Duration(seconds: bytes == null ? 15 : 65)))
        .call<Map<String, dynamic>>({
      'attemptId': attempt.id,
      'action': bytes == null ? 'status' : 'submit',
      if (bytes != null) ...{
        'cloudConsent': 'tier1-v1',
        if (token != null) 'alertToken': token,
        'imageBase64': base64Encode(bytes)
      }
    });
    return jsonDecode(jsonEncode(response.data)) as Map<String, dynamic>;
  }
}

class _Changed implements Exception {
  const _Changed();
}

class EstimateWaiting implements Exception {
  const EstimateWaiting();
  static const message =
      'Your request is saved. Check the estimate again when connected.';
}

/// The background isolate never writes meals.json. Only the UI process commits
/// an estimate, using the exact revision saved before dispatch.
Future<Map<String, dynamic>> resolveEstimate(Tier1MealStore store,
    Tier1Meal meal, RecoveryCloud cloud, DateTime Function() now,
    {bool initial = false, bool background = false, bool statusOnly = false}) async {
  final attempt = meal.attempt!;
  Future<bool> current() async => (await store.load()).any((saved) =>
      saved.id == meal.id &&
      saved.revision == attempt.revision &&
      saved.attempt?.id == attempt.id &&
      saved.cloudConsent &&
      saved.photoPath == meal.photoPath);
  if (!meal.cloudConsent ||
      meal.revision != attempt.revision ||
      !await current()) {
    throw const _Changed();
  }
  if (now().difference(attempt.started) >= const Duration(hours: 24)) {
    throw const AnalysisFailure(EstimateFailure.timeout);
  }
  if (await cloud.owner(signIn: false) != attempt.owner) {
    throw const AnalysisFailure(EstimateFailure.auth);
  }
  if (initial) {
    var dispatch = EstimateDispatch.sendNow;
    try {
      dispatch = await cloud.schedule(attempt.id);
    } catch (_) {
      // Even if scheduling is unavailable, finish the active request and
      // leave its ID available to a cold launch.
    }
    if (dispatch == EstimateDispatch.queuedOffline) throw const EstimateWaiting();
  }
  var send = initial && !statusOnly;
  var sent = false;
  for (var check = 0; check < 31; check++) {
    if (send) {
      if (sent || !attempt.canSend(now())) {
        throw const AnalysisFailure(EstimateFailure.timeout);
      }
      sent = true;
    }
    final response = await cloud.request(attempt,
        photoPath: send ? meal.photoPath : null, stillCurrent: current);
    send = false;
    switch (response['state']) {
      case 'ready':
        final value = response['estimate'];
        if (value is! Map<String, dynamic> ||
            value['schemaVersion'] != 1 ||
            value['totals'] is! Map ||
            value['mealName'] is! String) {
          throw const AnalysisFailure(EstimateFailure.result);
        }
        return value;
      case 'missing':
        if (statusOnly) throw const EstimateWaiting();
        send = true;
      case 'processing':
        if (background || check == 30) throw const EstimateWaiting();
        await Future<void>.delayed(const Duration(seconds: 2));
      case 'failed':
        final ref = response['reference'];
        throw AnalysisFailure(
            response['category'] == 'no_food'
                ? EstimateFailure.noFood
                : EstimateFailure.service,
            validEstimateReference(ref) ? ref as String : null);
      case 'expired':
        throw const AnalysisFailure(EstimateFailure.timeout);
      default:
        throw const AnalysisFailure(EstimateFailure.result);
    }
  }
  throw const EstimateWaiting();
}

Future<bool> backgroundEstimate(Tier1MealStore store, String id,
    RecoveryCloud cloud, DateTime Function() now) async {
  final meal =
      (await store.load()).where((m) => m.attempt?.id == id).firstOrNull;
  if (meal == null ||
      !meal.attempt!.canSend(now()) ||
      meal.photoPath != '${store.root.path}/photos/${meal.id}.jpg' ||
      !await File(meal.photoPath!).exists()) {
    return true;
  }
  try {
    await resolveEstimate(store, meal, cloud, now, background: true);
  } on EstimateWaiting {
    // Already accepted, nothing left to send.
  } on _Changed {
    return true;
  } on AnalysisFailure {
    return true;
  } catch (_) {
    return !meal.attempt!.canSend(now());
  }
  return true;
}

MealAnalysisOperation recoverEstimate(Tier1MealStore store, Tier1Meal meal,
    RecoveryCloud cloud, DateTime Function() now,
    {bool statusOnly = false}) {
  final claim = MealAnalysisOperations.claim(store, meal.id);
  if (claim.isOwner) {
    unawaited(_recover(store, meal, cloud, now, claim.operation,
        statusOnly: statusOnly));
  }
  return claim.operation;
}

Future<void> _recover(Tier1MealStore store, Tier1Meal meal, RecoveryCloud cloud,
    DateTime Function() now, MealAnalysisOperation operation,
    {required bool statusOnly}) async {
  var outcome = const MealAnalysisOutcome(MealAnalysisOutcomeKind.failed,
      message: EstimateWaiting.message);
  var revision = meal.revision;
  try {
    Tier1Meal next;
    AnalysisFailure? failure;
    try {
      final result = await resolveEstimate(store, meal, cloud, now,
          statusOnly: statusOnly);
      next = meal.withAnalysis(result, at: now());
    } on AnalysisFailure catch (error) {
      failure = error;
      next = meal.withAnalysisPending(false);
    }
    if (await store.replaceIfRevision(next, revision)) {
      revision++;
      outcome = failure == null
          ? const MealAnalysisOutcome(MealAnalysisOutcomeKind.saved,
              message:
                  'Approximate estimate saved. Check the foods and portions.')
          : MealAnalysisOutcome(MealAnalysisOutcomeKind.failed,
              message: failure.message);
    } else {
      throw const _Changed();
    }
  } on _Changed {
    outcome = const MealAnalysisOutcome(MealAnalysisOutcomeKind.discarded,
        message: 'The meal changed. No estimate was applied.');
  } catch (_) {
    // A lost connection or a failed local write is not a failed estimate.
    // Keep the ID so a subsequent check can recover the same result.
  } finally {
    MealAnalysisOperations.finish(store, meal.id, operation, outcome,
        retainAtRevision:
            outcome.kind == MealAnalysisOutcomeKind.failed ? revision : null);
  }
}
