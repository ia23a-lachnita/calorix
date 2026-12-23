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
  Future<String?> owner({required bool signIn});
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
  Future<String?> owner({required bool signIn}) async {
    await initialize();
    final auth = FirebaseAuth.instance;
    if (signIn && auth.currentUser == null) await auth.signInAnonymously();
    final user = auth.currentUser;
    if (signIn && user?.isAnonymous != true) {
      throw const AnalysisFailure(EstimateFailure.auth);
    }
    return user == null
        ? null
        : sha256.convert(utf8.encode(user.uid)).toString();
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
    if (await owner(signIn: false) != attempt.owner) {
      throw const AnalysisFailure(EstimateFailure.auth);
    }
    if (!await stillCurrent()) throw const _Changed();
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

// Only the first signed-out cohort can defer authentication. Its binding is
// private to this install and never rewritten, even by a concurrent worker.
File _firstOwner(Tier1MealStore store) =>
    File('${store.root.path}/.first_anonymous_owner');

Future<String> photoConsentOwner(
    Tier1MealStore store, RecoveryCloud cloud) async {
  final owner = await cloud.owner(signIn: false);
  if (owner != null) return owner;
  if (!_firstOwner(store).existsSync()) return PhotoAttempt.pendingAnonymous;
  return await cloud.owner(signIn: true) ??
      (throw const AnalysisFailure(EstimateFailure.auth));
}

Future<PhotoAttempt> _bindFirstOwner(Tier1MealStore store, PhotoAttempt attempt,
    RecoveryCloud cloud, DateTime Function() now,
    {required bool statusOnly,
    required Future<bool> Function() current}) async {
  final pin = _firstOwner(store);
  const invalid = AnalysisFailure(EstimateFailure.auth);
  final hash = RegExp(r'^[a-f0-9]{64}$');
  if (!await pin.exists()) {
    if (statusOnly) {
      if (!attempt.canSend(now())) {
        throw const AnalysisFailure(EstimateFailure.timeout);
      }
      throw const EstimateWaiting();
    }
    if (!await current()) throw const _Changed();
    if (!attempt.canSend(now())) {
      throw const AnalysisFailure(EstimateFailure.timeout);
    }
    final owner = await cloud.owner(signIn: true);
    if (owner == null || !hash.hasMatch(owner)) throw invalid;
    if (!await current()) throw const _Changed();
    try {
      await pin.create(exclusive: true);
      await pin.writeAsString(owner, flush: true);
    } on PathExistsException {
      // Another isolate won. Require its binding below, never overwrite it.
    }
  }
  final bound = String.fromCharCodes(await pin.readAsBytes());
  if (!hash.hasMatch(bound) || await cloud.owner(signIn: false) != bound) {
    throw invalid;
  }
  return attempt.withOwner(bound);
}

/// The background isolate never writes meals.json. Only the UI process commits
/// an estimate, using the exact revision saved before dispatch.
Future<Map<String, dynamic>> resolveEstimate(Tier1MealStore store,
    Tier1Meal meal, RecoveryCloud cloud, DateTime Function() now,
    {bool initial = false,
    bool background = false,
    bool statusOnly = false,
    Future<void> Function(Duration duration) pause = Future<void>.delayed,
    Future<void> Function(PhotoAttempt attempt)? scheduleReminder,
    Future<void> Function(String attemptId)? clearReminder}) async {
  final attempt = meal.attempt!;
  // A reminder failure must never affect sending or recovery.
  Future<void> remind() async {
    try {
      await scheduleReminder?.call(attempt);
    } catch (_) {}
  }

  Future<void> clear() async {
    try {
      await clearReminder?.call(attempt.id);
    } catch (_) {}
  }

  // Waiting and connection errors keep the reminder. Every final answer, and
  // a photo the server has accepted, clears it.
  try {
    final result = await _resolveEstimate(store, meal, cloud, now,
        initial: initial,
        background: background,
        statusOnly: statusOnly,
        pause: pause,
        onQueued: remind,
        onAccepted: clear);
    await clear();
    return result;
  } on AnalysisFailure {
    await clear();
    rethrow;
  } on _Changed {
    await clear();
    rethrow;
  }
}

Future<Map<String, dynamic>> _resolveEstimate(Tier1MealStore store,
    Tier1Meal meal, RecoveryCloud cloud, DateTime Function() now,
    {required bool initial,
    required bool background,
    required bool statusOnly,
    required Future<void> Function(Duration duration) pause,
    required Future<void> Function() onQueued,
    required Future<void> Function() onAccepted}) async {
  final attempt = meal.attempt!;
  Future<bool> current() async => (await store.load()).any((saved) =>
      saved.id == meal.id &&
      saved.revision == attempt.revision &&
      saved.attempt?.id == attempt.id &&
      saved.attempt?.owner == attempt.owner &&
      saved.attempt?.started == attempt.started &&
      saved.attempt?.revision == attempt.revision &&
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
  final pending = attempt.owner == PhotoAttempt.pendingAnonymous;
  if (!pending && await cloud.owner(signIn: false) != attempt.owner) {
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
    if (dispatch == EstimateDispatch.queuedOffline) {
      await onQueued();
      throw const EstimateWaiting();
    }
  }
  final request = pending
      ? await _bindFirstOwner(store, attempt, cloud, now,
          statusOnly: statusOnly, current: current)
      : attempt;
  var send = initial && !statusOnly;
  var sent = false, accepted = false;
  for (var check = 0; check < 31; check++) {
    if (send) {
      if (sent || !attempt.canSend(now())) {
        throw const AnalysisFailure(EstimateFailure.timeout);
      }
      sent = true;
    }
    final response = await cloud.request(request,
        photoPath: send ? meal.photoPath : null, stillCurrent: () async {
      if (!await current()) return false;
      // Authentication, image compression and token retrieval can take time.
      final time = now();
      if ((send && !attempt.canSend(time)) ||
          time.difference(attempt.started) >= const Duration(hours: 24)) {
        throw const AnalysisFailure(EstimateFailure.timeout);
      }
      return true;
    });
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
        if (statusOnly) {
          if (!attempt.canSend(now())) {
            throw const AnalysisFailure(EstimateFailure.timeout);
          }
          throw const EstimateWaiting();
        }
        send = true;
      case 'processing':
        if (!accepted) await onAccepted();
        accepted = true;
        if (background || check == 30) throw const EstimateWaiting();
        await pause(const Duration(seconds: 2));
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

/// True only while the saved meal still consents, still holds this exact
/// attempt and is inside its send window.
Future<bool> estimateStillSendable(
    Tier1MealStore store, String id, DateTime now) async {
  if (!validEstimateReference(id)) return false;
  final meal =
      (await store.load()).where((m) => m.attempt?.id == id).firstOrNull;
  final attempt = meal?.attempt;
  return meal != null &&
      attempt != null &&
      attempt.id == id &&
      meal.cloudConsent &&
      meal.revision == attempt.revision &&
      attempt.canSend(now);
}

Future<bool> backgroundEstimate(Tier1MealStore store, String id,
    RecoveryCloud cloud, DateTime Function() now,
    {void Function(String)? onReady,
    Future<void> Function(String id,
            {required bool failed, String? name, double? kcal})?
        alert,
    Future<void> Function(String id)? clearReminder}) async {
  final done = await _backgroundEstimate(store, id, cloud, now,
      onReady: onReady, alert: alert);
  if (done) {
    try {
      await clearReminder?.call(id);
    } catch (_) {
      // A reminder failure must never affect recovery.
    }
  }
  return done;
}

Future<bool> _backgroundEstimate(Tier1MealStore store, String id,
    RecoveryCloud cloud, DateTime Function() now,
    {void Function(String)? onReady,
    Future<void> Function(String id,
            {required bool failed, String? name, double? kcal})?
        alert}) async {
  final meal =
      (await store.load()).where((m) => m.attempt?.id == id).firstOrNull;
  if (meal == null) return true;
  final time = now();
  final age = time.difference(meal.attempt!.started);
  if (age.isNegative || age >= const Duration(hours: 24)) return true;
  final canSend = meal.attempt!.canSend(time);
  if (canSend &&
      (meal.photoPath != '${store.root.path}/photos/${meal.id}.jpg' ||
          !await File(meal.photoPath!).exists())) {
    return true;
  }
  Future<void> sendAlert(bool failed, {String? name, double? kcal}) async {
    try {
      await alert?.call(id, failed: failed, name: name, kcal: kcal);
    } catch (_) {
      // Notification delivery does not affect recovery.
    }
  }

  try {
    final estimate = await resolveEstimate(store, meal, cloud, now,
        background: true, statusOnly: !canSend);
    try {
      onReady?.call(id);
    } catch (_) {
      // The result is already saved on the server. Never retry a UI hint.
    }
    if (!canSend) {
      final mealName = estimate['mealName'];
      final totals = estimate['totals'];
      final kcal = totals is Map ? totals['kcal'] : null;
      await sendAlert(false,
          name: mealName is String ? mealName : null,
          kcal: kcal is num ? kcal.toDouble() : null);
    }
    return true;
  } on EstimateWaiting {
    return canSend;
  } on _Changed {
    return true;
  } on AnalysisFailure {
    await sendAlert(true);
    return true;
  } catch (_) {
    return false;
  }
}

MealAnalysisOperation recoverEstimate(Tier1MealStore store, Tier1Meal meal,
    RecoveryCloud cloud, DateTime Function() now,
    {bool statusOnly = false,
    Future<void> Function(String attemptId)? clearReminder}) {
  final claim = MealAnalysisOperations.claim(store, meal.id);
  if (claim.isOwner) {
    unawaited(_recover(store, meal, cloud, now, claim.operation,
        statusOnly: statusOnly, clearReminder: clearReminder));
  }
  return claim.operation;
}

Future<void> _recover(Tier1MealStore store, Tier1Meal meal, RecoveryCloud cloud,
    DateTime Function() now, MealAnalysisOperation operation,
    {required bool statusOnly,
    Future<void> Function(String attemptId)? clearReminder}) async {
  var outcome = const MealAnalysisOutcome(MealAnalysisOutcomeKind.failed,
      message: EstimateWaiting.message);
  var revision = meal.revision;
  try {
    Tier1Meal next;
    AnalysisFailure? failure;
    try {
      final result = await resolveEstimate(store, meal, cloud, now,
          statusOnly: statusOnly, clearReminder: clearReminder);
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
