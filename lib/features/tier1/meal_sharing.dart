import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analysis_failure.dart';
import 'local_meal.dart';
import 'tier1_cloud.dart';

abstract class MealShareApi {
  Future<String> share({
    required String mealId,
    required int revision,
    required String meal,
    Uint8List? photo,
  });

  Future<void> unshare({String? mealId});
}

class FirebaseMealShareApi implements MealShareApi {
  FirebaseMealShareApi(this.initialize);
  final Future<void> Function() initialize;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> request) async {
    await initialize();
    final auth = FirebaseAuth.instance;
    if (auth.currentUser == null) await auth.signInAnonymously();
    final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('recoverTier1Meal',
            options: HttpsCallableOptions(timeout: const Duration(seconds: 45)))
        .call<Map<String, dynamic>>(request);
    return Map<String, dynamic>.from(result.data);
  }

  @override
  Future<String> share({
    required String mealId,
    required int revision,
    required String meal,
    Uint8List? photo,
  }) async {
    final Map<String, dynamic> data;
    try {
      data = await _call({
        'action': 'share',
        'shareConsent': 'share-v1',
        'mealId': mealId,
        'revision': revision,
        'meal': meal,
        if (photo != null) 'imageBase64': base64Encode(photo),
      });
    } on FirebaseFunctionsException catch (error) {
      // Retrying cannot help, and one meal must not hold up the others.
      if (error.code == 'invalid-argument') return 'rejected';
      rethrow;
    }
    final state = data['state'];
    if (state is! String) {
      throw const FormatException('Invalid meal share response');
    }
    return state;
  }

  @override
  Future<void> unshare({String? mealId}) async {
    final data = await _call({
      'action': 'unshare',
      if (mealId == null) 'all': true else 'mealId': mealId,
    });
    if (data['state'] != 'removed') {
      throw const FormatException('Invalid meal unshare response');
    }
  }
}

const _shareMealsKey = 'tier1.shareMeals.v1';
const _sharedRevisionsKey = 'tier1.sharedRevisions.v1';
const _shareRemovalsKey = 'tier1.shareRemovals.v1';
const _shareRemoveAllKey = 'tier1.shareRemoveAll.v1';
const _photoLimit = 800000;
const _mealLimit = 200000;

class MealSharing {
  MealSharing(this.api, [Object? preferences])
      : _preferences = preferences is Future<SharedPreferences>
            ? preferences
            : preferences is SharedPreferences
                ? Future.value(preferences)
                : preferences == null
                    ? SharedPreferences.getInstance()
                    : Future<SharedPreferences>.error(
                        ArgumentError('Unsupported preferences'));

  MealSharing.withInstance(this.api, SharedPreferences preferences)
      : _preferences = Future.value(preferences);

  final MealShareApi api;
  final Future<SharedPreferences> _preferences;
  Future<void>? _active;
  List<Tier1Meal>? _queued;

  Future<bool> enabled() async {
    try {
      final preferences = await _preferences;
      return preferences.getInt(_shareMealsKey) != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> setEnabled(bool value, DateTime now) async {
    final preferences = await _preferences;
    if (value) {
      if (preferences.getInt(_shareMealsKey) == null) {
        if (!await preferences.setInt(
            _shareMealsKey, now.millisecondsSinceEpoch)) {
          throw StateError('Could not save the meal sharing preference.');
        }
      }
      return;
    }
    // The removal comes first, so an interrupted switch-off never forgets it.
    if (!await preferences.setBool(_shareRemoveAllKey, true) ||
        !await preferences.setString(_sharedRevisionsKey, '{}') ||
        !await preferences.remove(_shareMealsKey)) {
      throw StateError('Could not save the meal sharing preference.');
    }
  }

  /// Shares new and corrected photo meals, and removes deleted or withdrawn
  /// copies. Calls while a run is active coalesce into one follow-up run.
  Future<void> sync(List<Tier1Meal> meals) {
    _queued = List<Tier1Meal>.unmodifiable(meals);
    final active = _active;
    if (active != null) return active;
    final done = Completer<void>();
    _active = done.future;
    unawaited(() async {
      try {
        while (_queued != null) {
          final batch = _queued!;
          _queued = null;
          try {
            await _syncOnce(batch);
          } catch (_) {
            // A failed run ends quietly; the next sync retries.
          }
        }
      } finally {
        _active = null;
        done.complete();
      }
    }());
    return done.future;
  }

  Future<void> _syncOnce(List<Tier1Meal> meals) async {
    SharedPreferences? preferences;
    try {
      preferences = await _preferences;
      final onTime = preferences.getInt(_shareMealsKey);
      final presentIds = meals.map((meal) => meal.id).toSet();
      final revisions = _readRevisions(preferences);
      final removals = _readRemovals(preferences);
      var pendingChanged = false;
      for (final id in revisions.keys) {
        if (!presentIds.contains(id) && !removals.contains(id)) {
          removals.add(id);
          pendingChanged = true;
        }
      }
      if (pendingChanged) await _writeRemovals(preferences, removals);

      await _removeAll(preferences);

      for (final id in List<String>.of(removals)) {
        await api.unshare(mealId: id);
        await _removePending(preferences, id);
        revisions.remove(id);
      }

      var stopped = false;
      if (onTime != null) {
        for (final meal in meals) {
          if (!_unchanged(preferences, onTime)) {
            stopped = true;
            break;
          }
          if (!_eligible(meal, onTime, revisions)) continue;
          final text = _mealText(meal);
          if (utf8.encode(text).length > _mealLimit) continue;
          final earlier = (revisions[meal.id] ?? 0) > 0;
          Uint8List? photo;
          if (!earlier) {
            photo = await _sharePhoto(meal.photoPath!);
            if (photo == null) continue;
            if (!_unchanged(preferences, onTime)) {
              stopped = true;
              break;
            }
          }
          var state = await api.share(
              mealId: meal.id,
              revision: meal.revision,
              meal: text,
              photo: photo);
          if (state == 'photo_needed') {
            if (!_unchanged(preferences, onTime)) {
              stopped = true;
              break;
            }
            photo = await _sharePhoto(meal.photoPath!);
            if (photo == null) continue;
            if (!_unchanged(preferences, onTime)) {
              stopped = true;
              break;
            }
            state = await api.share(
                mealId: meal.id,
                revision: meal.revision,
                meal: text,
                photo: photo);
          }
          if (state == 'rejected') continue;
          if (state != 'shared') {
            throw StateError('Meal was not shared.');
          }
          if (!_unchanged(preferences, onTime)) {
            stopped = true;
            break;
          }
          revisions[meal.id] = meal.revision;
          await _recordShared(preferences, meal.id, meal.revision);
        }
      }

      if (stopped) await _removeAll(preferences);
    } catch (_) {
      // Switched off during a failed run: still try to remove what was sent.
      if (preferences != null) {
        try {
          await _removeAll(preferences);
        } catch (_) {
          // The next sync retries the pending removal.
        }
      }
    }
  }

  Future<void> _removeAll(SharedPreferences preferences) async {
    if (preferences.getBool(_shareRemoveAllKey) != true) return;
    await api.unshare();
    if (!await preferences.setBool(_shareRemoveAllKey, false)) {
      throw StateError('Could not save the meal sharing state.');
    }
  }

  /// False once the switch went off, even when it is already on again.
  static bool _unchanged(SharedPreferences preferences, int? onTime) =>
      preferences.getInt(_shareMealsKey) == onTime &&
      preferences.getBool(_shareRemoveAllKey) != true;

  static bool _eligible(
      Tier1Meal meal, int onTime, Map<String, int> revisions) {
    if (meal.revision < 1 || meal.analysisPending) return false;
    if (meal.photoPath == null || meal.photoPath!.isEmpty) return false;
    if (meal.analysis == null) return false;
    if (meal.capturedAt.millisecondsSinceEpoch < onTime) return false;
    return meal.revision > (revisions[meal.id] ?? 0);
  }

  static String _mealText(Tier1Meal meal) {
    final value = meal.toJson()
      ..remove('photoPath')
      ..remove('attempt')
      ..remove('completedAttemptId');
    return jsonEncode(value);
  }

  /// Null when the photo is missing or unreadable; other meals continue.
  static Future<Uint8List?> _sharePhoto(String path) async {
    Uint8List bytes;
    try {
      bytes = await compressedPhoto(path);
    } on AnalysisFailure {
      return null;
    }
    if (bytes.length > _photoLimit) {
      bytes = await FlutterImageCompress.compressWithFile(path,
              minWidth: 1200,
              minHeight: 1200,
              quality: 60,
              format: CompressFormat.jpeg,
              keepExif: false) ??
          Uint8List(0);
    }
    return bytes.isEmpty || bytes.length > _photoLimit ? null : bytes;
  }

  static Map<String, int> _readRevisions(SharedPreferences preferences) {
    final raw = preferences.getString(_sharedRevisionsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return {};
      return {
        for (final entry in value.entries)
          if (entry.key is String &&
              (entry.key as String).isNotEmpty &&
              entry.value is int &&
              (entry.value as int) >= 1)
            entry.key as String: entry.value as int
      };
    } catch (_) {
      return {};
    }
  }

  static List<String> _readRemovals(SharedPreferences preferences) {
    final raw = preferences.getString(_shareRemovalsKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final value = jsonDecode(raw);
      if (value is! List) return [];
      final ids = <String>[];
      for (final entry in value) {
        if (entry is String && entry.isNotEmpty && !ids.contains(entry)) {
          ids.add(entry);
        }
      }
      return ids;
    } catch (_) {
      return [];
    }
  }

  static Future<void> _writeRemovals(
      SharedPreferences preferences, List<String> removals) async {
    if (!await preferences.setString(_shareRemovalsKey, jsonEncode(removals))) {
      throw StateError('Could not save the meal sharing state.');
    }
  }

  static Future<void> _writeRevisions(
      SharedPreferences preferences, Map<String, int> revisions) async {
    if (!await preferences.setString(
        _sharedRevisionsKey, jsonEncode(revisions))) {
      throw StateError('Could not save the meal sharing state.');
    }
  }

  static Future<void> _recordShared(
      SharedPreferences preferences, String id, int revision) async {
    final revisions = _readRevisions(preferences);
    revisions[id] = revision;
    await _writeRevisions(preferences, revisions);
  }

  static Future<void> _removePending(
      SharedPreferences preferences, String id) async {
    final removals = _readRemovals(preferences);
    if (removals.contains(id)) {
      removals.remove(id);
      await _writeRemovals(preferences, removals);
    }
    final revisions = _readRevisions(preferences);
    if (revisions.containsKey(id)) {
      revisions.remove(id);
      await _writeRevisions(preferences, revisions);
    }
  }
}
