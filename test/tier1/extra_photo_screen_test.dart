import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:calorix/features/tier1/extra_photo_camera.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/meal_enrichment.dart';
import 'package:calorix/features/tier1/natural_correction.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/shared/services/camera_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../scan/support/fake_camera_service.dart';
import 'support/dashboard_navigation.dart';
import 'support/portion_fixtures.dart';

const _asset = 'assets/images/coffee-oatmeal.jpg';
const _jpeg = [255, 216, 1, 2, 3];
const _change = <String, dynamic>{
  'index': 0,
  'name': 'Apple',
  'grams': 90,
  'nutrients': {
    'kcal': 45,
    'proteinG': 0.27,
    'carbsG': 12.6,
    'fatG': 0.18
  },
  'piece': null,
  'weighed': false,
  'reason': 'label says 90 g',
};

class _FakeImageCompress extends UnsupportedFlutterImageCompress {
  _FakeImageCompress(this.responses);
  final List<Uint8List> responses;
  int index = 0;
  final calls = <({String path, int minWidth, int minHeight, int quality})>[];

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
    calls.add(
        (path: path, minWidth: minWidth, minHeight: minHeight, quality: quality));
    final value = responses[index < responses.length ? index : responses.length - 1];
    index++;
    return value;
  }
}

_FakeImageCompress _mockCompression(List<Uint8List> responses) {
  final previous = FlutterImageCompressPlatform.instance;
  final fake = _FakeImageCompress(responses);
  FlutterImageCompressPlatform.instance = fake;
  addTearDown(() => FlutterImageCompressPlatform.instance = previous);
  return fake;
}

class _PhotoCamera extends FakeCameraService {
  _PhotoCamera(this.template, this.captureDir);
  final Uint8List template;
  final Directory captureDir;
  final List<String> captured = [];

  @override
  Future<XFile?> captureStill() async {
    captureCount++;
    final file = File('${captureDir.path}/capture_$captureCount.jpg');
    await file.writeAsBytes(template);
    captured.add(file.path);
    return XFile(file.path);
  }
}

class _FailingOnceCamera extends FakeCameraService {
  int attempts = 0;

  @override
  Future<XFile?> captureStill() async {
    if (attempts++ == 0) throw StateError('busy');
    return Completer<XFile?>().future;
  }
}

class _GalleryCamera extends FakeCameraService {
  _GalleryCamera({this.selection, this.store});
  final XFile? selection;
  final Tier1MealStore? store;
  bool? markerSeen;

  @override
  Future<XFile?> pickFromLibrary() async {
    libraryCount++;
    markerSeen = await store?.extraPhotoGalleryMarker.exists();
    return selection;
  }
}

class _RecoveryCamera extends FakeCameraService
    implements GalleryRecovery {
  _RecoveryCamera(this.recovered);
  final XFile? recovered;
  int recoverCalls = 0;

  @override
  Future<XFile?> recoverGalleryImage() async {
    recoverCalls++;
    return recovered;
  }
}

class _MemoryStore extends Tier1MealStore {
  _MemoryStore(this.meal) : super(Directory('.'));
  final Tier1Meal meal;
  @override
  Future<List<Tier1Meal>> load() async => [meal];
}

class _CorrectionService implements Tier1CorrectionService {
  _CorrectionService(this.response);
  Map<String, dynamic> response;
  Map<String, dynamic>? textRequest;
  Map<String, dynamic>? photoRequest;
  Object? textError;
  Object? photoError;

  @override
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input) async {
    textRequest = input;
    if (textError != null) throw textError!;
    return response;
  }

  @override
  Future<Map<String, dynamic>> proposeWithPhotos(Map<String, dynamic> input) async {
    photoRequest = input;
    if (photoError != null) throw photoError!;
    return response;
  }
}

Future<void> _until(WidgetTester tester, bool Function() done,
    {Duration timeout = const Duration(seconds: 20)}) async {
  final started = Stopwatch()..start();
  while (!done()) {
    if (started.elapsed > timeout) {
      throw TimeoutException('Condition not reached');
    }
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
  }
  await tester.pumpAndSettle(const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required Tier1MealStore store,
  required Tier1CorrectionService service,
  required CameraService camera,
  Future<bool> Function()? maySendPhotos,
}) async {
  tester.view.physicalSize = const Size(600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final meal = (await tester.runAsync(() => store.load()))!.single;
  await tester.pumpWidget(MaterialApp(
      home: Tier1CorrectionScreen(
          meal: meal,
          store: store,
          service: service,
          now: () => portionDate,
          camera: camera,
          maySendPhotos: maySendPhotos ?? () async => true)));
  await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
}

Future<void> _takePhoto(WidgetTester tester) async {
  await tester.tap(find.text('Take photo'));
  await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
  expect(find.byKey(const ValueKey('capture-button')), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey('capture-button')));
  await tester.pump();
  // Sending waits until the temporary capture is cleaned up.
  await _until(
      tester,
      () =>
          find.byTooltip('Remove photo').evaluate().isNotEmpty &&
          tester
                  .widget<FilledButton>(
                      find.widgetWithText(FilledButton, 'Send correction'))
                  .onPressed !=
              null);
}

Future<void> _send(WidgetTester tester) async {
  await tester.tap(find.text('Send correction'));
  await tester.pump();
}

Tier1Meal _withPhoto(Tier1Meal meal, String photoPath) {
  final json = meal.toJson()..['photoPath'] = photoPath;
  return Tier1Meal.fromJson(json);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, captureDir;
  late Tier1MealStore store;
  late Uint8List template;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('calorix-extra-screen-');
    captureDir = await Directory.systemTemp.createTemp('calorix-extra-capture-');
    store = Tier1MealStore(root);
    template = await File(_asset).readAsBytes();
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
    if (await captureDir.exists()) await captureDir.delete(recursive: true);
  });

  testWidgets('photo -> preview -> apply updates the same meal only',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal().confirmConsumption(.5)));
    final service = _CorrectionService({
      'changes': [_change],
      'note': 'from the label',
    });
    _mockCompression([Uint8List.fromList(_jpeg)]);
    final camera = _PhotoCamera(template, captureDir);
    await _pumpScreen(tester,
        store: store, service: service, camera: camera);
    expect(find.text('Fix this meal'), findsOneWidget);
    expect(find.textContaining('without location data'), findsNothing);
    await _takePhoto(tester);
    expect(find.textContaining('without location data'), findsOneWidget);
    expect(find.textContaining('Google Cloud in the United States'),
        findsOneWidget);
    expect(find.byTooltip('Remove photo'), findsOneWidget);
    await _send(tester);
    await _until(tester,
        () => find.text('Apply correction').evaluate().isNotEmpty);
    final request = service.photoRequest!;
    expect(request['consent'], 'tier1-photo-correction-v1');
    expect(request['instruction'], '');
    expect(request['mealName'], 'Portion meal');
    expect(request['photos'], [base64Encode(_jpeg)]);
    expect(request.containsKey('mealPhoto'), isFalse);
    expect((request['components'] as List).length, 3);
    expect((request['components'] as List).first, {
      'index': 0,
      'name': 'Apple',
      'grams': 160.0,
      'kcal': 80.0
    });
    expect(find.text('Apple: 160 g · 80 kcal → 90 g · 45 kcal'),
        findsOneWidget);
    expect(find.text('label says 90 g'), findsOneWidget);
    expect(find.text('from the label'), findsOneWidget);
    expect(find.text('Total: 428 → 393 kcal'), findsOneWidget);
    expect(find.text('Apply correction'), findsOneWidget);
    await tester.tap(find.text('Apply correction'));
    await tester.pump();
    await _until(tester,
        () => find.text('Correction saved.').evaluate().isNotEmpty);
    expect(find.byTooltip('Remove photo'), findsNothing);
    final meals = (await tester.runAsync(() => store.load()))!;
    expect(meals, hasLength(1));
    final saved = meals.single;
    expect(saved.id, 'portion');
    expect(saved.served!.kcal, closeTo(392.5, .000001));
    expect(saved.consumedFraction, isNull);
    expect(saved.source, 'food_correction');
    expect(saved.metadata['extraPhotos'], ['portion-2.jpg']);
    expect(saved.extraPhotos, ['portion-2.jpg']);
    expect(saved.adjustmentHistory.last['kind'], 'photo_added');
    expect((saved.adjustmentHistory.last['change'] as Map)['photos'],
        ['portion-2.jpg']);
    expect((saved.adjustmentHistory.last['change'] as Map)['changes'],
        hasLength(1));
    expect(store.extraPhotoFile('portion-2.jpg')!.existsSync(), isTrue);
    expect(camera.captured.single, isNot(anyOf(isNull)));
    expect(File(camera.captured.single).existsSync(), isFalse);
  });

  testWidgets('text and photo sends the instruction and the meal photo',
      (tester) async {
    final originalPhoto = File('${root.path}/original.jpg');
    await tester.runAsync(() async {
      await originalPhoto.writeAsBytes(template);
      await store.save(_withPhoto(portionMeal(), originalPhoto.path));
    });
    final service = _CorrectionService({
      'changes': [_change],
      'note': '',
    });
    final first = Uint8List.fromList([255, 216, 11]);
    final second = Uint8List.fromList([255, 216, 22]);
    _mockCompression([first, second]);
    final camera = _PhotoCamera(template, captureDir);
    await _pumpScreen(tester,
        store: store, service: service, camera: camera);
    await _takePhoto(tester);
    await tester.enterText(
        find.byKey(const ValueKey('correction-instruction')), 'half portion');
    await tester.pumpAndSettle();
    expect(find.textContaining('without location data'), findsOneWidget);
    await _send(tester);
    await _until(tester,
        () => find.text('Apply correction').evaluate().isNotEmpty);
    final request = service.photoRequest!;
    expect(request['instruction'], 'half portion');
    expect(request['photos'], [base64Encode(first)]);
    expect(request['mealPhoto'], base64Encode(second));
    expect(find.text('Apple: 160 g · 80 kcal → 90 g · 45 kcal'),
        findsOneWidget);
  });

  testWidgets('consent refused sends nothing and keeps the photo',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    final service = _CorrectionService({
      'changes': [_change],
      'note': '',
    });
    final compress = _mockCompression([Uint8List.fromList(_jpeg)]);
    final camera = _PhotoCamera(template, captureDir);
    var asks = 0;
    await _pumpScreen(tester,
        store: store,
        service: service,
        camera: camera,
        maySendPhotos: () async {
          asks++;
          return false;
        });
    await _takePhoto(tester);
    await _send(tester);
    await tester.pumpAndSettle();
    expect(asks, 1);
    expect(service.photoRequest, isNull);
    expect(service.textRequest, isNull);
    expect(compress.calls, isEmpty);
    expect(find.byTooltip('Remove photo'), findsOneWidget);
    expect(find.text('Apply correction'), findsNothing);
  });

  testWidgets('a conflicting write deletes the retained photos',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    final original = (await tester.runAsync(() => store.load()))!.single;
    final service = _CorrectionService({
      'changes': [_change],
      'note': '',
    });
    _mockCompression([Uint8List.fromList(_jpeg)]);
    final camera = _PhotoCamera(template, captureDir);
    await _pumpScreen(tester,
        store: store, service: service, camera: camera);
    await _takePhoto(tester);
    await _send(tester);
    await _until(tester,
        () => find.text('Apply correction').evaluate().isNotEmpty);
    await tester.runAsync(() => store.save(original));
    await tester.tap(find.text('Apply correction'));
    await tester.pump();
    await _until(tester,
        () => find.text('Meal changed. Reopen it to review the latest values.').evaluate().isNotEmpty);
    final photosDir = Directory('${root.path}/photos');
    final files = photosDir.existsSync()
        ? photosDir.listSync().whereType<File>().map((f) => f.path).toList()
        : <String>[];
    expect(files.where((path) => path.contains('portion-')), isEmpty);
    final meals = (await tester.runAsync(() => store.load()))!;
    expect(meals, hasLength(1));
    expect(meals.single.extraPhotos, isEmpty);
    expect(meals.single.served!.kcal, closeTo(427.50000000000006, .000001));
  });

  testWidgets('undo restores the previous meal and deletes this step files',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    final service = _CorrectionService({
      'changes': [_change],
      'note': '',
    });
    _mockCompression([Uint8List.fromList(_jpeg)]);
    final camera = _PhotoCamera(template, captureDir);
    await _pumpScreen(tester,
        store: store, service: service, camera: camera);
    await _takePhoto(tester);
    await _send(tester);
    await _until(tester,
        () => find.text('Apply correction').evaluate().isNotEmpty);
    await tester.tap(find.text('Apply correction'));
    await tester.pump();
    await _until(tester,
        () => find.text('Correction saved.').evaluate().isNotEmpty);
    expect(store.extraPhotoFile('portion-2.jpg')!.existsSync(), isTrue);
    await tester.tap(find.text('Undo correction'));
    await tester.pump();
    await _until(tester,
        () => find.text('Correction undone.').evaluate().isNotEmpty);
    final meals = (await tester.runAsync(() => store.load()))!;
    expect(meals, hasLength(1));
    expect(meals.single.extraPhotos, isEmpty);
    expect(meals.single.served!.kcal, closeTo(427.50000000000006, .000001));
    expect(store.extraPhotoFile('portion-2.jpg')!.existsSync(), isFalse);
  });

  testWidgets('no changes shows the note or the fallback message',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    final service = _CorrectionService({
      'changes': <dynamic>[],
      'note': 'The photo is too blurry',
    });
    _mockCompression([Uint8List.fromList(_jpeg)]);
    final camera = _PhotoCamera(template, captureDir);
    await _pumpScreen(tester,
        store: store, service: service, camera: camera);
    await _takePhoto(tester);
    await _send(tester);
    await _until(tester,
        () => find.text('The photo is too blurry').evaluate().isNotEmpty);
    expect(find.text('Apply correction'), findsNothing);
    service.response = {'changes': <dynamic>[], 'note': ''};
    await _send(tester);
    await _until(tester,
        () => find.text('Nothing to change from this. Try a closer photo or say what it shows.').evaluate().isNotEmpty);
    expect(find.text('Apply correction'), findsNothing);
  });

  testWidgets('without a way to ask nothing is sent', (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    final service = _CorrectionService({'changes': <dynamic>[], 'note': ''});
    final camera = _PhotoCamera(template, captureDir);
    final meal = (await tester.runAsync(() => store.load()))!.single;
    await tester.pumpWidget(MaterialApp(
        home: Tier1CorrectionScreen(
            meal: meal,
            store: store,
            service: service,
            now: () => portionDate,
            camera: camera)));
    await _takePhoto(tester);
    await _send(tester);
    await _until(
        tester, () => find.text('Nothing was sent.').evaluate().isNotEmpty);
    expect(service.photoRequest, isNull);
  });

  testWidgets('a failed capture can be tried again', (tester) async {
    final camera = _FailingOnceCamera();
    await tester.pumpWidget(
        MaterialApp(home: ExtraPhotoCameraPage(camera: camera)));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('capture-button')));
    await tester.pump();
    await tester.pump();
    expect(find.text('That did not work. Try again.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('capture-button')));
    await tester.pump();
    expect(camera.attempts, 2);
    expect(find.text('That did not work. Try again.'), findsNothing);
  });

  test('gallery pick writes and clears the marker', () async {
    final camera = _GalleryCamera(selection: XFile(_asset), store: store);
    final photo =
        await pickExtraPhotoFromGallery(camera: camera, store: store);
    expect(camera.markerSeen, isTrue);
    expect(photo, isNotNull);
    expect(photo!.bytes.length, greaterThan(8));
    expect(store.extraPhotoGalleryMarker.existsSync(), isFalse);
  });

  testWidgets('startup discards a recovered gallery image with the marker',
      (tester) async {
    await tester.runAsync(() => store.save(portionMeal()));
    await tester.runAsync(() => store.beginExtraPhotoGalleryPick());
    expect(store.extraPhotoGalleryMarker.existsSync(), isTrue);
    final camera = _RecoveryCamera(XFile(_asset));
    tester.view.physicalSize = const Size(600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        Tier1App(store: store, camera: camera));
    await tester.pump();
    await _until(
        tester,
        () =>
            camera.recoverCalls == 1 &&
            !store.extraPhotoGalleryMarker.existsSync());
    final meals = (await tester.runAsync(() => store.load()))!;
    expect(meals, hasLength(1));
    expect(meals.single.id, 'portion');
    expect(camera.libraryCount, 0);
  });

  test('retainExtraPhoto picks the next free n and delete removes only its files',
      () async {
    final first = Tier1Meal.fromJson(portionMeal().toJson()
      ..['id'] = 'meal-a'
      ..['name'] = 'Meal A');
    final second = Tier1Meal.fromJson(portionMeal().toJson()
      ..['id'] = 'meal-b'
      ..['name'] = 'Meal B');
    await store.save(first);
    await store.save(second);
    // An unusual ID whose own photo looks like an extra photo of meal-a.
    final lookalike = File('${root.path}/photos/meal-a-9.jpg');
    await lookalike.create(recursive: true);
    await store.save(Tier1Meal(
        id: 'meal-a-9',
        capturedAt: portionDate,
        name: 'Other',
        photoPath: lookalike.path));
    expect(await store.retainExtraPhoto('meal-a', Uint8List.fromList(_jpeg)),
        'meal-a-2.jpg');
    expect(await store.retainExtraPhoto('meal-a', Uint8List.fromList(_jpeg)),
        'meal-a-3.jpg');
    expect(await store.retainExtraPhoto('meal-b', Uint8List.fromList(_jpeg)),
        'meal-b-2.jpg');
    expect(store.extraPhotoFile('meal-a-2.jpg')!.existsSync(), isTrue);
    expect(store.extraPhotoFile('meal-b-2.jpg')!.existsSync(), isTrue);
    expect(store.extraPhotoFile('meal-a.jpg'), isNull);
    expect(store.extraPhotoFile('../meal-b-2.jpg'), isNull);
    expect(store.extraPhotoFile('meal-a-1.jpg'), isNull);
    expect(store.extraPhotoFile('meal-a-02.jpg'), isNull);
    await store.deleteExtraPhotos(['../meal-b-2.jpg']);
    expect(store.extraPhotoFile('meal-b-2.jpg')!.existsSync(), isTrue);
    await store.delete('meal-a');
    expect(store.extraPhotoFile('meal-a-2.jpg')!.existsSync(), isFalse);
    expect(store.extraPhotoFile('meal-a-3.jpg')!.existsSync(), isFalse);
    expect(store.extraPhotoFile('meal-b-2.jpg')!.existsSync(), isTrue);
    expect(lookalike.existsSync(), isTrue);
    expect((await store.load()).map((m) => m.id), ['meal-b', 'meal-a-9']);
  });

  testWidgets('manual meal offers Add photo or fix and opens the same screen',
      (tester) async {
    final store = _MemoryStore(Tier1Meal(
        id: 'manual-1',
        capturedAt: portionDate,
        name: 'Lunch',
        served: Tier1Nutrients(kcal: 300, proteinG: 20, carbsG: 30, fatG: 10),
        revision: 1,
        source: 'manual'));
    final service = _CorrectionService({
      'changes': <dynamic>[],
      'note': ''
    });
    tester.view.physicalSize = const Size(600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        correction: service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Lunch');
    await tester.pumpAndSettle();
    expect(find.text('Add photo or fix'), findsOneWidget);
    expect(find.text('Describe a correction'), findsNothing);
    await tester.ensureVisible(find.text('Add photo or fix'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add photo or fix'));
    await tester.pumpAndSettle();
    expect(find.text('Fix this meal'), findsOneWidget);
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    for (final hint in ['Label', 'Scale', 'Leftovers', 'Missed food', 'Screenshot']) {
      expect(find.text(hint), findsOneWidget);
    }
  });

  testWidgets('a food of unknown amount shows no invented grams',
      (tester) async {
    final meal = Tier1Meal(
        id: 'manual-2',
        capturedAt: portionDate,
        name: 'Lunch',
        served: Tier1Nutrients(kcal: 300, proteinG: 20, carbsG: 30, fatG: 10),
        revision: 1,
        source: 'manual');
    final store = _MemoryStore(meal.enrich([
      MealChange(
          index: null,
          name: 'Olive oil',
          grams: 10,
          nutrients:
              Tier1Nutrients(kcal: 88, proteinG: 0, carbsG: 0, fatG: 10),
          piece: null,
          weighed: false,
          reason: 'From the label')
    ], at: portionDate));
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Tier1App(
        store: store,
        camera: FakeCameraService(),
        correction: _CorrectionService({'changes': <dynamic>[], 'note': ''})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    await openSavedMeal(tester, 'Lunch');
    await tester.pumpAndSettle();
    expect(find.textContaining('Olive oil · 10 g', findRichText: true),
        findsOneWidget);
    expect(find.text('Amount unknown'), findsOneWidget);
    expect(find.textContaining('100 g', findRichText: true), findsNothing);
  });
}
