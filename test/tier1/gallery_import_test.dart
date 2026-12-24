import 'dart:io';
import 'dart:typed_data';
import 'dart:async';
import 'package:calorix/shared/services/camera_service.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/tier1_cloud.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../scan/support/fake_camera_service.dart';
import 'support/portion_fixtures.dart';

class _Store extends Tier1MealStore {
  _Store() : super(Directory('.'));
  final meals = <Tier1Meal>[];
  @override
  Future<String> retainGalleryPhoto(String id, Uint8List bytes) async =>
      '/nonexistent-gallery-fixture-$id.jpg';
  @override
  Future<void> save(Tier1Meal meal) async {
    final index = meals.indexWhere((m) => m.id == meal.id);
    final saved =
        meal.withRevision(index < 0 ? 1 : meals[index].revision + 1);
    if (index < 0) {
      meals.add(saved);
    } else {
      meals[index] = saved;
    }
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal value, int expected) async {
    final index = meals.indexWhere((m) => m.id == value.id);
    if (index < 0 || meals[index].revision != expected) return false;
    meals[index] = value.withRevision(expected + 1);
    return true;
  }

  @override
  Future<List<Tier1Meal>> load() async => [...meals];
}

class _Cloud extends Tier1Cloud {
  int calls = 0;
  @override
  Future<Map<String, dynamic>> analyze(String path,
      {required bool consent}) async {
    if (!consent) throw StateError('Explicit consent required');
    calls++;
    return portionAnalysis();
  }
}

Future<void> _until(WidgetTester t, bool Function() completed) async {
  final elapsed = Stopwatch()..start();
  while (!completed()) {
    if (elapsed.elapsed > const Duration(seconds: 90)) {
      throw TimeoutException('Gallery pipeline did not complete');
    }
    await t.pump(const Duration(milliseconds: 16));
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
  }
}

class _Gallery extends FakeCameraService implements GalleryRecovery {
  XFile? selection, recovered;
  Completer<XFile?>? pending;
  @override
  Future<XFile?> recoverGalleryImage() async => recovered;
  @override
  Future<XFile?> pickFromLibrary() async {
    libraryCount++;
    if (pending != null) return await pending!.future;
    return selection;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('opens a photo saved while inactive on returning to Scan',
      (tester) async {
    final camera = _Gallery()..pending = Completer<XFile?>();
    final store = _Store();
    await tester.pumpWidget(Tier1App(camera: camera, store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose from gallery'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.pending!.complete(XFile('assets/images/coffee-oatmeal.jpg'));
    final timeout = Stopwatch()..start();
    while (store.meals.isEmpty) {
      if (timeout.elapsed > const Duration(seconds: 20)) {
        throw TimeoutException('gallery save');
      }
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
    }
    await tester.pumpAndSettle();
    expect(find.text('Save meal'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Save meal'), findsOneWidget);
    expect(find.text('Send this photo for analysis?'), findsOneWidget);
    await tester.tap(find.text('Keep local'));
    await tester.pumpAndSettle();
    expect(store.meals.single.cloudConsent, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Save meal'), findsNothing);
  });
  testWidgets('a late gallery result does not open over another tab',
      (tester) async {
    final camera = _Gallery()..pending = Completer<XFile?>();
    final store = _Store();
    await tester.pumpWidget(Tier1App(camera: camera, store: store));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose from gallery'));
    await tester.pump();
    await tester.tap(find.text('History').last);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.pending!.complete(XFile('assets/images/coffee-oatmeal.jpg'));
    final timeout = Stopwatch()..start();
    while (store.meals.isEmpty) {
      if (timeout.elapsed > const Duration(seconds: 20)) {
        throw TimeoutException('gallery save');
      }
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Save meal'), findsNothing);
    expect(store.meals.single.cloudConsent, isFalse);
  });
  testWidgets(
      'recovery saves the picked file locally and never dispatches analysis',
      (tester) async {
    final original = File('assets/images/coffee-oatmeal.jpg');
    final camera = _Gallery()..recovered = XFile(original.path);
    final store = _Store();
    await tester.pumpWidget(Tier1App(camera: camera, store: store));
    final timeout = Stopwatch()..start();
    while (store.meals.isEmpty) {
      if (timeout.elapsed > const Duration(seconds: 20)) {
        throw TimeoutException('gallery save');
      }
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
    }
    await tester.pumpAndSettle();
    expect(store.meals.single.cloudConsent, isFalse);
    expect(store.meals.single.metadata['photoSource'], 'gallery');
    expect(camera.libraryCount, 0);
    expect(original.existsSync(), isTrue);
    expect(find.text('Send this photo for analysis?'), findsNothing);
  });
  testWidgets('canceling the gallery works after camera denial without saving',
      (tester) async {
    final camera = _Gallery()..granted = false;
    final store = _Store();
    await tester.pumpWidget(Tier1App(camera: camera, store: store));
    await tester.pumpAndSettle();
    final requests = camera.requestPermissionCount;
    expect(find.byTooltip('Choose from gallery'), findsOneWidget);
    await tester.tap(find.byTooltip('Choose from gallery'));
    await tester.pumpAndSettle();
    expect(camera.libraryCount, 1);
    expect(camera.captureCount, 0);
    expect(camera.requestPermissionCount, requests);
    expect(store.meals, isEmpty);
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a new gallery import sends once without a dialog when on',
      (tester) async {
    SharedPreferences.setMockInitialValues({'tier1.sendPhotos.v1': true});
    final camera = _Gallery()
      ..selection = XFile('assets/images/coffee-oatmeal.jpg');
    final store = _Store();
    final cloud = _Cloud();
    await tester.pumpWidget(
        Tier1App(camera: camera, store: store, cloud: cloud));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose from gallery'));
    await _until(tester, () => cloud.calls == 1);
    await tester.pumpAndSettle();
    expect(find.text('Send this photo for analysis?'), findsNothing);
    expect(cloud.calls, 1);
    expect(store.meals.single.cloudConsent, isTrue);
    expect(store.meals.single.served, isNotNull);
  });

  testWidgets('a new gallery import asks first when automatic sending is off',
      (tester) async {
    final camera = _Gallery()
      ..selection = XFile('assets/images/coffee-oatmeal.jpg');
    final store = _Store();
    final cloud = _Cloud();
    await tester.pumpWidget(
        Tier1App(camera: camera, store: store, cloud: cloud));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose from gallery'));
    await _until(tester,
        () => find.text('Send this photo for analysis?').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(
        find.textContaining(
            'Ravlo asks this once. You can change it in Profile.'),
        findsOneWidget);
    expect(cloud.calls, 0);
    await tester.tap(find.text('Keep local'));
    await tester.pumpAndSettle();
    expect(cloud.calls, 0);
    expect(store.meals.single.cloudConsent, isFalse);
  });
}
