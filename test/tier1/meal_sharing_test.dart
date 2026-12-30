import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/meal_sharing.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../scan/support/fake_camera_service.dart';
import 'support/portion_fixtures.dart';

const _shareMealsKey = 'tier1.shareMeals.v1';
const _sharedRevisionsKey = 'tier1.sharedRevisions.v1';
const _shareRemovalsKey = 'tier1.shareRemovals.v1';
const _shareRemoveAllKey = 'tier1.shareRemoveAll.v1';
final _onTime = DateTime.utc(2026, 12, 29, 12);

class _ShareCall {
  _ShareCall(this.mealId, this.revision, this.meal, this.photo);
  final String mealId;
  final int revision;
  final String meal;
  final Uint8List? photo;
}

class _FakeApi implements MealShareApi {
  final calls = <_ShareCall>[];
  final unshares = <String?>[];
  final responses = <String>[];
  String defaultResponse = 'shared';
  Object? error;
  Completer<void>? started;
  Completer<void>? gate;

  @override
  Future<String> share({
    required String mealId,
    required int revision,
    required String meal,
    Uint8List? photo,
  }) async {
    calls.add(_ShareCall(mealId, revision, meal, photo));
    if (started != null && !started!.isCompleted) started!.complete();
    if (gate != null) await gate!.future;
    if (error != null) throw error!;
    return responses.isEmpty ? defaultResponse : responses.removeAt(0);
  }

  @override
  Future<void> unshare({String? mealId}) async {
    unshares.add(mealId);
    if (started != null && !started!.isCompleted) started!.complete();
    if (gate != null) await gate!.future;
    if (error != null) throw error!;
  }
}

class _RecordingSharing extends MealSharing {
  _RecordingSharing(super.api);
  final synced = <List<Tier1Meal>>[];

  @override
  Future<void> sync(List<Tier1Meal> meals) {
    synced.add(meals);
    return Future.value();
  }
}

class _FailingStore extends Tier1MealStore {
  _FailingStore() : super(Directory('.'));
  @override
  Future<List<Tier1Meal>> load() async =>
      throw const FileSystemException('fixture read failed');
}

class _MemoryStore extends Tier1MealStore {
  _MemoryStore(this.records) : super(Directory('.'));
  final List<Tier1Meal> records;
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
}

class _FakeImageCompress extends UnsupportedFlutterImageCompress {
  _FakeImageCompress(this.responses);
  final List<Uint8List> responses;
  int index = 0;

  /// The call that throws, counted from 0.
  int? failAt;

  @override
  Future<Uint8List?> compressWithFile(
    String path, {
    int minWidth = 1920,
    int minHeight = 1080,
    int inSampleSize = 1,
    int quality = 95,
    int rotate = 0,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
    int numberOfRetries = 5,
  }) async {
    final value =
        responses[index < responses.length ? index : responses.length - 1];
    if (index++ == failAt) throw StateError('codec failed');
    return value;
  }
}

Future<void> _mockPhoto(List<Uint8List> responses) async {
  final previous = FlutterImageCompressPlatform.instance;
  FlutterImageCompressPlatform.instance = _FakeImageCompress(responses);
  addTearDown(() => FlutterImageCompressPlatform.instance = previous);
}

Tier1Meal _meal(
  String id, {
  DateTime? capturedAt,
  bool photo = true,
  String photoPath = '',
  bool analysis = true,
  bool pending = false,
  int revision = 1,
}) {
  final value = portionAnalysis()..['mealName'] = 'Meal $id';
  return Tier1Meal(
    id: id,
    capturedAt: capturedAt ?? _onTime,
    name: 'Meal $id',
    served: analysis ? Tier1Nutrients(kcal: 100) : null,
    analysis: analysis ? value : null,
    photoPath: photo ? photoPath : null,
    analysisPending: pending,
    revision: revision,
    metadata: const {
      'weighedComponents': [1],
      'fixture': true
    },
  );
}

Map<String, dynamic> _prefsMap(SharedPreferences prefs, String key) =>
    jsonDecode(prefs.getString(key) ?? '{}') as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late String photoPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('meal-sharing-test-');
    photoPath = '${root.path}/photo.jpg';
    await File(photoPath).writeAsBytes([255, 216, 1, 2]);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
      'off by default, switching on stores the time, and only eligible meals share',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    expect(await sharing.enabled(), isFalse);
    await sharing.setEnabled(true, _onTime);
    expect(await sharing.enabled(), isTrue);
    expect(preferences.getInt(_shareMealsKey), _onTime.millisecondsSinceEpoch);

    final eligible = _meal('eligible', photoPath: photoPath);
    final before = _meal('before',
        photoPath: photoPath,
        capturedAt: _onTime.subtract(const Duration(milliseconds: 1)));
    final noPhoto = _meal('noPhoto', photo: false);
    final noAnalysis =
        _meal('noAnalysis', photoPath: photoPath, analysis: false);
    final pending = _meal('pending', photoPath: photoPath, pending: true);
    final zeroRevision = _meal('zero', photoPath: photoPath, revision: 0);

    await sharing
        .sync([eligible, before, noPhoto, noAnalysis, pending, zeroRevision]);

    expect(api.calls, hasLength(1));
    expect(api.calls.single.mealId, 'eligible');
    expect(api.calls.single.revision, 1);
    expect(api.calls.single.photo, [1, 2, 3]);
    final shared = jsonDecode(api.calls.single.meal) as Map<String, dynamic>;
    expect(shared['id'], 'eligible');
    expect(shared.containsKey('photoPath'), isFalse);
    expect(shared.containsKey('attempt'), isFalse);
    expect(shared.containsKey('completedAttemptId'), isFalse);
    expect(shared['metadata'], {
      'weighedComponents': [1],
      'fixture': true
    });
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'eligible': 1});
  });

  test(
      'later revisions replace without a photo, and photo_needed retries once with it',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final first = _meal('meal', photoPath: photoPath);
    await sharing.sync([first]);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'meal': 1});

    api.calls.clear();
    api.responses.addAll(['photo_needed', 'shared']);
    final corrected = _meal('meal', photoPath: photoPath, revision: 2);
    await sharing.sync([corrected]);
    expect(api.calls.map((call) => call.photo != null), [false, true]);
    expect(api.calls.every((call) => call.mealId == 'meal'), isTrue);
    expect(api.calls.every((call) => call.revision == 2), isTrue);
    expect(api.calls.last.photo, [1, 2, 3]);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'meal': 2});

    api.calls.clear();
    await sharing.sync([corrected]);
    expect(api.calls, isEmpty);
  });

  test('remove-all runs before pending ids and deleted copies are removed',
      () async {
    final api = _FakeApi();
    SharedPreferences.setMockInitialValues({
      _shareMealsKey: _onTime.millisecondsSinceEpoch,
      _sharedRevisionsKey: jsonEncode({'keep': 1, 'deleted': 1}),
      _shareRemovalsKey: jsonEncode(['queued']),
      _shareRemoveAllKey: true,
    });
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    final keep = _meal('keep', photoPath: photoPath);

    await sharing.sync([keep]);

    expect(api.unshares, [null, 'queued', 'deleted']);
    expect(api.calls, isEmpty);
    expect(preferences.getBool(_shareRemoveAllKey), isFalse);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'keep': 1});
    expect(
        jsonDecode(preferences.getString(_shareRemovalsKey)!) as List, isEmpty);
  });

  test('a failed removal stays pending and retries on the next sync', () async {
    final api = _FakeApi();
    SharedPreferences.setMockInitialValues({
      _shareMealsKey: _onTime.millisecondsSinceEpoch,
      _sharedRevisionsKey: jsonEncode({'deleted': 1}),
    });
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    api.error = StateError('offline');

    await sharing.sync([]);
    expect(api.unshares, ['deleted']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'deleted': 1});
    expect(jsonDecode(preferences.getString(_shareRemovalsKey)!) as List,
        ['deleted']);

    api.error = null;
    await sharing.sync([]);
    expect(api.unshares, ['deleted', 'deleted']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), isEmpty);
    expect(
        jsonDecode(preferences.getString(_shareRemovalsKey)!) as List, isEmpty);
  });

  test('switching off clears the time and map, sets remove-all, and syncs it',
      () async {
    final api = _FakeApi();
    SharedPreferences.setMockInitialValues({
      _shareMealsKey: _onTime.millisecondsSinceEpoch,
      _sharedRevisionsKey: jsonEncode({'meal': 1}),
    });
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);

    await sharing.setEnabled(false, _onTime);
    expect(preferences.getInt(_shareMealsKey), isNull);
    expect(preferences.getBool(_shareRemoveAllKey), isTrue);
    expect(_prefsMap(preferences, _sharedRevisionsKey), isEmpty);

    await sharing.sync([]);
    expect(api.unshares, [null]);
    expect(preferences.getBool(_shareRemoveAllKey), isFalse);
  });

  test('switching off during a run stops further shares and removes all last',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final a = _meal('a', photoPath: photoPath);
    final b = _meal('b', photoPath: photoPath);
    api.started = Completer<void>();
    api.gate = Completer<void>();

    final run = sharing.sync([a, b]);
    await api.started!.future;
    await sharing.setEnabled(false, _onTime);
    api.gate!.complete();
    await run;

    expect(api.calls.map((call) => call.mealId), ['a']);
    expect(api.unshares, [null]);
    expect(_prefsMap(preferences, _sharedRevisionsKey), isEmpty);
    expect(preferences.getBool(_shareRemoveAllKey), isFalse);
  });

  test('off and on again during a run removes first, then shares only new meals',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final a = _meal('a', photoPath: photoPath);
    final later = _onTime.add(const Duration(hours: 1));
    final b = _meal('b', photoPath: photoPath, capturedAt: later);
    api.started = Completer<void>();
    api.gate = Completer<void>();
    final run = sharing.sync([a, b]);
    await api.started!.future;
    await sharing.setEnabled(false, later);
    await sharing.setEnabled(true, later);
    unawaited(sharing.sync([a, b]));
    api.gate!.complete();
    await run;

    expect(api.unshares, [null]);
    expect(api.calls.map((call) => call.mealId), ['a', 'b']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'b': 1});
  });

  test('a rejected meal or an unreadable photo does not hold up the others',
      () async {
    final api = _FakeApi()..responses.addAll(['rejected', 'shared']);
    await _mockPhoto([
      Uint8List(0),
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);

    await sharing.sync([
      for (final id in ['a', 'b', 'c']) _meal(id, photoPath: photoPath)
    ]);

    expect(api.calls.map((call) => call.mealId), ['b', 'c']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'c': 1});
  });

  test('a photo that fails to compress again does not hold up the others',
      () async {
    final api = _FakeApi();
    await _mockPhoto([Uint8List(800001), Uint8List(120), Uint8List(120)]);
    (FlutterImageCompressPlatform.instance as _FakeImageCompress).failAt = 1;
    final sharing = MealSharing(api, await SharedPreferences.getInstance());
    await sharing.setEnabled(true, _onTime);

    await sharing.sync([
      for (final id in ['a', 'b']) _meal(id, photoPath: photoPath)
    ]);

    expect(api.calls.map((call) => call.mealId), ['b']);
  });

  test('a failed share ends the run quietly and the next sync retries',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final a = _meal('a', photoPath: photoPath);
    final b = _meal('b', photoPath: photoPath);
    api.error = StateError('offline');

    await sharing.sync([a, b]);
    expect(api.calls.map((call) => call.mealId), ['a']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), isEmpty);

    api.error = null;
    await sharing.sync([a, b]);
    expect(api.calls.map((call) => call.mealId), ['a', 'a', 'b']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'a': 1, 'b': 1});
  });

  test(
      'a large photo is compressed once more, and still too large skips the meal',
      () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List(800001),
      Uint8List(120),
      Uint8List(800001),
      Uint8List(800001),
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final a = _meal('a', photoPath: photoPath);
    final b = _meal('b', photoPath: photoPath);

    await sharing.sync([a, b]);

    expect(api.calls.map((call) => call.mealId), ['a']);
    expect(api.calls.single.photo, hasLength(120));
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'a': 1});
  });

  test('calls during a run coalesce into exactly one newer run', () async {
    final api = _FakeApi();
    await _mockPhoto([
      Uint8List.fromList([1, 2, 3])
    ]);
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);
    await sharing.setEnabled(true, _onTime);
    final a = _meal('a', photoPath: photoPath);
    final b = _meal('b', photoPath: photoPath);
    final c = _meal('c', photoPath: photoPath);
    api.started = Completer<void>();
    api.gate = Completer<void>();

    final first = sharing.sync([a]);
    await api.started!.future;
    final second = sharing.sync([a, b]);
    final third = sharing.sync([a, c]);
    api.gate!.complete();
    await Future.wait([first, second, third]);

    expect(api.calls.map((call) => call.mealId), ['a', 'c']);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'a': 1, 'c': 1});
  });

  testWidgets(
      'profile sharing switch is off by default and starts sync on change',
      (tester) async {
    final api = _FakeApi();
    final sharing = _RecordingSharing(api);
    final meals = [_meal('a', photoPath: photoPath)];
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getInt(_shareMealsKey), isNull);

    await tester.pumpWidget(MaterialApp(
      home: PilotProfileScreen(
        themeMode: ThemeMode.system,
        onThemeChanged: (_) {},
        sharing: sharing,
        meals: meals,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Share meals to improve estimates'), findsOneWidget);
    expect(
        find.text(
            "New photo meals and your corrections are kept in Ravlo's Google Cloud in the United States for 90 days. Switching off or deleting a meal removes them."),
        findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await sharing.enabled(), isTrue);
    expect(sharing.synced, hasLength(1));
    expect(sharing.synced.single, meals);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await sharing.enabled(), isFalse);
    expect(sharing.synced, hasLength(2));
    expect(preferences.getBool(_shareRemoveAllKey), isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('a failed meal read never looks like deleted meals',
      (tester) async {
    final api = _FakeApi();
    SharedPreferences.setMockInitialValues({
      _shareMealsKey: _onTime.millisecondsSinceEpoch,
      _sharedRevisionsKey: jsonEncode({'meal': 1}),
    });
    final preferences = await SharedPreferences.getInstance();
    final sharing = MealSharing(api, preferences);

    await tester.pumpWidget(Tier1App(
      store: _FailingStore(),
      camera: FakeCameraService(),
      sharing: sharing,
      clock: FakeClock(tz.TZDateTime.utc(2026, 12, 29, 12)),
    ));
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.unshares, isEmpty);
    expect(_prefsMap(preferences, _sharedRevisionsKey), {'meal': 1});
  });

  testWidgets('app starts a sharing sync after refresh and on resume',
      (tester) async {
    final meal = _meal('a', photo: false, analysis: false);
    final sharing = _RecordingSharing(_FakeApi());
    await tester.pumpWidget(Tier1App(
      store: _MemoryStore([meal]),
      camera: FakeCameraService(),
      sharing: sharing,
      clock: FakeClock(tz.TZDateTime.utc(2026, 12, 29, 12)),
    ));
    await tester.pumpAndSettle();
    expect(sharing.synced, hasLength(1));
    expect(sharing.synced.single.map((entry) => entry.id), ['a']);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(sharing.synced, hasLength(2));
    expect(sharing.synced.last.map((entry) => entry.id), ['a']);
  });
}
