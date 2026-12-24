// Renders the Tier1 screens to PNG files with the app's real fonts, so the
// UI can be looked at without a phone or emulator. Not part of `flutter test`
// (it lives outside test/). Run from the repo root:
//
//   fvm flutter test --no-pub --update-goldens tool/ui/tier1_shots_test.dart
//   SHOT_WIDTH=402 fvm flutter test --no-pub --update-goldens tool/ui/tier1_shots_test.dart
//
// Output: tool/ui/shots/<state>-<light|dark>.png at 360x800 logical, 2x,
// or tool/ui/shots/402/ at 402x874 logical, 2x.
import 'dart:async';
import 'dart:io';

import 'package:calorix/core/time/clock.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/tier1_cloud.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../test/scan/support/fake_camera_service.dart';

class _FixedClock implements Clock {
  @override
  DateTime now() => DateTime(2026, 11, 14, 20);
  @override
  tz.TZDateTime nowTZ() => tz.TZDateTime.from(now(), tz.UTC);
}

class _WaitingCloud implements Tier1Cloud {
  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) =>
      Completer<Map<String, dynamic>>().future;
}

class _MemoryStore extends Tier1MealStore {
  _MemoryStore() : super(Directory('.'));
  final List<Tier1Meal> records = [];
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
  @override
  Future<void> save(Tier1Meal meal) async {
    records.removeWhere((m) => m.id == meal.id);
    records.add(meal.withRevision(meal.revision + 1));
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal meal, int revision) async {
    final index = records.indexWhere(
        (m) => m.id == meal.id && m.revision == revision);
    if (index < 0) return false;
    records[index] = meal.withRevision(revision + 1);
    return true;
  }
}

// Synthetic arithmetic fixture, not a measured meal. Totals equal the exact
// component sums so the record passes Tier1Meal validation.
Map<String, dynamic> _analysis({bool question = true}) {
  Map<String, dynamic> component(String name, double mass, String preparation,
          Map<String, dynamic> nutrients,
          {List<String> assumptions = const [],
          String kind = 'unverified_vlm_estimate',
          String? recordId}) =>
      {
        'name': name,
        'massG': mass,
        'preparation': preparation,
        'assumptions': assumptions,
        'nutrients': nutrients,
        'source': {'kind': kind, 'recordId': recordId},
      };
  return {
    'schemaVersion': 1,
    'mealName': 'Chicken rice bowl',
    'totals': {'kcal': 459.0, 'proteinG': 44.4, 'carbsG': 56.1, 'fatG': 5.1},
    'components': [
      component('Chicken breast', 120, 'grilled',
          {'kcal': 198.0, 'proteinG': 37.2, 'carbsG': 0.0, 'fatG': 4.3},
          assumptions: ['Skinless; no visible sauce']),
      component('White rice', 180, 'boiled',
          {'kcal': 234.0, 'proteinG': 4.9, 'carbsG': 50.8, 'fatG': 0.5},
          kind: 'database_match', recordId: 'usda:169756'),
      component('Broccoli', 80, 'steamed',
          {'kcal': 27.0, 'proteinG': 2.3, 'carbsG': 5.3, 'fatG': 0.3}),
    ],
    'ambiguities': <String>['Rice variety uncertain (white or jasmine)'],
    'question': question
        ? {
            'id': 'added-fat',
            'text': 'Was oil added while cooking?',
            'answered': false,
            'answer': null,
            'options': [
              {
                'id': 'oil_10g',
                'label': 'About 2 tsp oil (10 g)',
                'add': {
                  'kcal': 88.4,
                  'proteinG': 0.0,
                  'carbsG': 0.0,
                  'fatG': 10.0
                },
                'component': {
                  'name': 'Additional oil',
                  'massG': 10.0,
                  'preparation': 'oil',
                  'assumptions': <String>[],
                  'nutrients': {
                    'kcal': 88.4,
                    'proteinG': 0.0,
                    'carbsG': 0.0,
                    'fatG': 10.0
                  },
                  'source': {
                    'kind': 'database_match',
                    'recordId': 'usda:171413'
                  }
                }
              },
              {
                'id': 'none',
                'label': 'No added oil',
                'add': {
                  'kcal': 0.0,
                  'proteinG': 0.0,
                  'carbsG': 0.0,
                  'fatG': 0.0
                },
                'component': null
              },
            ]
          }
        : null,
    'provenance': {
      'model': 'fixture-only',
      'promptSha256': 'fixture-original',
      'catalogVersion': 'fixture'
    },
    'rawInventory': {'fixture': true, 'original': true},
  };
}

Future<void> _loadFonts() async {
  Future<void> family(String name, List<String> paths) async {
    final loader = FontLoader(name);
    for (final path in paths) {
      final bytes = File(path).readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  const dir = 'assets/fonts';
  await family('Geist', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      '$dir/Geist-$w.ttf'
  ]);
  await family(
      'GeistMono', ['$dir/GeistMono-Regular.ttf', '$dir/GeistMono-Medium.ttf']);
  await family('BarlowCondensed', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
      '$dir/BarlowCondensed-$w.ttf'
  ]);
  await family('Barlow', [
    for (final w in ['Light', 'Regular', 'Medium', 'SemiBold', 'Bold'])
      '$dir/Barlow-$w.ttf'
  ]);
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (root != null && icons.existsSync()) {
    await family('MaterialIcons', [icons.path]);
  }
}

Future<_MemoryStore> _storeWithMeals() async {
  final store = _MemoryStore();
  await store.save(Tier1Meal(
          id: 'a',
          capturedAt: DateTime(2026, 11, 14, 12, 30),
          name: 'Chicken rice bowl',
          served: Tier1Nutrients(
              kcal: 459, proteinG: 44.4, carbsG: 56.1, fatG: 5.1))
      .confirmConsumption(1));
  await store.save(Tier1Meal(
      id: 'b',
      capturedAt: DateTime(2026, 11, 14, 8, 5),
      name: 'Oat porridge with banana',
      served: Tier1Nutrients(kcal: 380, proteinG: 12, carbsG: 68, fatG: 7.5)));
  await store.save(Tier1Meal(
      id: 'c',
      capturedAt: DateTime(2026, 11, 13, 19, 10),
      name: 'Spaghetti bolognese',
      served: Tier1Nutrients(kcal: 720)));
  return store;
}

// The app bar and bottom bar cover the edges of the lists.
Future<void> tapCentred(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(target);
}

void main() {
  // This file only runs under flutter_test.
  setUp(() {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    // An image still loading when a test ends never finishes for the next one.
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  // A missed tap would silently save a picture of the wrong screen.
  WidgetController.hitTestWarningShouldBeFatal = true;
  setUpAll(_loadFonts);

  final width = int.tryParse(Platform.environment['SHOT_WIDTH'] ?? '') ?? 360;
  final height = width == 402 ? 874 : 800;
  final outputDirectory = width == 402 ? 'shots/402' : 'shots';

  for (final brightness in Brightness.values) {
    final mode = brightness.name;

    Future<void> boot(WidgetTester tester, Tier1MealStore store,
        {Tier1Cloud? cloud}) async {
      tester.view.physicalSize = Size(width * 2, height * 2);
      tester.view.devicePixelRatio = 2;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(Tier1App(
          store: store,
          camera: FakeCameraService(),
          cloud: cloud,
          // fixed, so the Today and Yesterday headers do not depend on the run date
          clock: _FixedClock()));
      await tester.pumpAndSettle();
    }

    Future<void> shot(WidgetTester tester, String name) async {
      // Bundled photos load outside the test clock; wait for the visible ones.
      final photos = find.byWidgetPredicate((w) =>
          w is Image &&
          w.image is ResizeImage &&
          (w.image as ResizeImage).imageProvider is AssetImage);
      await tester.runAsync(() => Future.wait([
            for (final photo in photos.evaluate())
              precacheImage((photo.widget as Image).image, photo)
          ]));
      await tester.pump();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('$outputDirectory/$name-$mode.png'));
    }

    testWidgets('home, no meals ($mode)', (tester) async {
      await boot(tester, _MemoryStore());
      await shot(tester, '01-home-empty');
    });

    testWidgets('manual entry ($mode)', (tester) async {
      await boot(tester, _MemoryStore());
      await tester.tap(find.text('Manual entry'));
      await tester.pumpAndSettle();
      await shot(tester, '02-manual-entry');
    });

    testWidgets('photo estimate with recognized foods and a question ($mode)',
        (tester) async {
      final store = _MemoryStore();
      await store.save(Tier1Meal(
          id: 'p',
          photoPath:
              'docs/design-handoff/placeholder-app/assets/food/chicken_rice_bowl_square.jpg',
          capturedAt: DateTime(2026, 11, 14, 12, 30),
          name: 'Chicken rice bowl',
          source: 'photo',
          cloudConsent: true,
          analysis: _analysis(),
          served: Tier1Nutrients(
              kcal: 459, proteinG: 44.4, carbsG: 56.1, fatG: 5.1)));
      await boot(tester, store);
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('Chicken rice bowl'));
      await tester.pumpAndSettle();
      final imageWidget = tester.widget<Image>(find.byType(Image).first);
      final imageStream = imageWidget.image.resolve(
          createLocalImageConfiguration(
              tester.element(find.byType(Image).first)));
      var loaded = false;
      final imageListener = ImageStreamListener((info, _) {
        loaded = true;
        info.dispose();
      }, onError: (_, __) {
        loaded = true;
      });
      imageStream.addListener(imageListener);
      final deadline = Stopwatch()..start();
      while (!loaded && deadline.elapsed < const Duration(seconds: 10)) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)));
        await tester.pump();
      }
      imageStream.removeListener(imageListener);
      expect(loaded, isTrue);
      await tester.pumpAndSettle();
      await shot(tester, '06-estimate-top');
      await tester.drag(find.byType(ListView).first, const Offset(0, -700));
      await tester.pumpAndSettle();
      await shot(tester, '07-estimate-foods');
      await tester.drag(find.byType(ListView).first, const Offset(0, -700));
      await tester.pumpAndSettle();
      await shot(tester, '08-estimate-more');
      await tester.drag(find.byType(ListView).first, const Offset(0, 2000));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.byTooltip('Edit totals'));
      await tester.pumpAndSettle();
      await shot(tester, '09-edit-totals');
    });

    testWidgets('estimate in progress ($mode)', (tester) async {
      final store = _MemoryStore();
      await store.save(Tier1Meal(
          id: 'w',
          capturedAt: DateTime(2026, 11, 14, 12, 30),
          name: 'New meal',
          photoPath: 'assets/images/chicken_rice_bowl_square.jpg',
          source: 'photo'));
      await boot(tester, store, cloud: _WaitingCloud());
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('New meal'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('Estimate photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send photo'));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 400)));
        await tester.pump(const Duration(milliseconds: 150));
      }
      expect(find.text('You can close the app'), findsOneWidget);
      expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
      await shot(tester, '21-estimate-in-progress');
    });

    testWidgets('photo kept on the phone, no estimate ($mode)', (tester) async {
      final store = _MemoryStore();
      await store.save(Tier1Meal(
          id: 'k',
          capturedAt: DateTime(2026, 11, 14, 12, 30),
          name: 'New meal',
          photoPath: '/tier1-shot-missing.jpg',
          source: 'photo'));
      await boot(tester, store);
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('New meal'));
      await tester.pumpAndSettle();
      await shot(tester, '14-photo-kept-local');
    });

    testWidgets('portion and food dialogs ($mode)', (tester) async {
      final store = _MemoryStore();
      await store.save(Tier1Meal(
          id: 'p',
          capturedAt: DateTime(2026, 11, 14, 12, 30),
          name: 'Chicken rice bowl',
          source: 'photo',
          cloudConsent: true,
          analysis: _analysis(),
          served: Tier1Nutrients(
              kcal: 459, proteinG: 44.4, carbsG: 56.1, fatG: 5.1)));
      await boot(tester, store);
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('Chicken rice bowl'));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('Edit portion').first);
      await tester.pumpAndSettle();
      await shot(tester, '10-portion-dialog');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tapCentred(tester, find.text('Change food').first);
      await tester.pumpAndSettle();
      await shot(tester, '11-food-dialog');
    });

    testWidgets('home with meals, then a meal opened ($mode)', (tester) async {
      await boot(tester, await _storeWithMeals());
      await shot(tester, '03-home-meals');
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      await shot(tester, '12-today');
      final meals = tester.element(find.text('Recent meals'));
      await Scrollable.ensureVisible(meals);
      await tester.pumpAndSettle();
      await shot(tester, '16-today-meals');
      await Scrollable.ensureVisible(
          tester.element(find.text('Change targets')),
          alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Change targets'));
      await tester.pumpAndSettle();
      await shot(tester, '13-targets');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      await shot(tester, '04-history');
      await tester.tap(find.text('M').first);
      await tester.pumpAndSettle();
      await shot(tester, '17-history-month');
      await tester.tap(find.text('W').first);
      await tester.pumpAndSettle();
      final meal = find.text('Chicken rice bowl');
      if (meal.evaluate().isNotEmpty) {
        await tapCentred(tester, meal.first);
        await tester.pumpAndSettle();
        await shot(tester, '05-meal-open');
      }
    });

    testWidgets('goals and profile ($mode)', (tester) async {
      await boot(tester, await _storeWithMeals());
      await tester.tap(find.text('Goals'));
      await tester.pumpAndSettle();
      await shot(tester, '18-goals');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await tester.pumpAndSettle();
      await shot(tester, '19-goals-more');
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      await shot(tester, '20-profile');
    });

    testWidgets('Today fits four calorie digits on one line ($mode)',
        (tester) async {
      final store = _MemoryStore();
      await store.save(Tier1Meal(
          id: 'large',
          capturedAt: _FixedClock().now(),
          name: 'Large total',
          served: Tier1Nutrients(
              kcal: 9999, proteinG: 999, carbsG: 1200, fatG: 700)));
      await boot(tester, store);
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      await shot(tester, '15-today-large-total');
    });
  }
}
