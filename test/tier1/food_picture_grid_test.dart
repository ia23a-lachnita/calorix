import 'dart:io';

import 'package:calorix/features/tier1/food_photos.dart';
import 'package:calorix/features/tier1/food_picture_grid.dart';
import 'package:calorix/features/tier1/food_selection_dialog.dart';
import 'package:calorix/features/tier1/manual_nutrient_catalog.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:calorix/features/tier1/swiss_food_photos.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every catalog food has a photo entry and a small asset file', () {
    expect(manualFoods.length, 73);
    expect(foodPhotos.length, manualFoods.length);
    for (final record in manualFoods) {
      final photo = foodPhotoFor(record);
      expect(photo, isNotNull, reason: 'Missing photo for ${record.id}');
      final asset = File(photo!.asset);
      expect(asset.existsSync(), isTrue, reason: photo.asset);
      expect(
        asset.lengthSync(),
        lessThan(60 * 1024),
        reason: '${photo.asset} must be under 60 KB',
      );
    }
  });

  testWidgets(
      'tiles are tappable and selection uses a primary border and badge',
      (tester) async {
    tester.view.physicalSize = const Size(402, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final records = [
      manualFood('usda:168878')!,
      manualFood('usda:170158')!,
    ];
    var selected = 'usda:168878';
    ManualFoodRecord? tapped;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: FoodPictureGrid(
              records: records,
              selectedId: selected,
              onSelected: (record) {
                tapped = record;
                setState(() => selected = record.id);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rice = find.byKey(const ValueKey('food-picture-tile-usda:168878'));
    final almonds = find.byKey(const ValueKey('food-picture-tile-usda:170158'));
    expect(
        tester.getTopLeft(rice).dy, closeTo(tester.getTopLeft(almonds).dy, .1));

    final riceMaterial = tester.widget<Material>(rice);
    final riceShape = riceMaterial.shape! as RoundedRectangleBorder;
    expect(riceShape.side.width, 2);
    expect(riceShape.side.color,
        Theme.of(tester.element(rice)).colorScheme.primary);
    expect(
      find.descendant(of: rice, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );

    final image = tester.widget<Image>(
      find.descendant(of: rice, matching: find.byType(Image)),
    );
    expect(image.fit, BoxFit.cover);
    expect(image.image, isA<ResizeImage>());
    expect((image.image as ResizeImage).width, isNotNull);

    await tester.tap(find.text('Almonds'));
    await tester.pumpAndSettle();
    expect(tapped?.id, 'usda:170158');

    final almondMaterial = tester.widget<Material>(almonds);
    final almondShape = almondMaterial.shape! as RoundedRectangleBorder;
    expect(almondShape.side.width, 2);
    expect(almondShape.side.color,
        Theme.of(tester.element(almonds)).colorScheme.primary);
    expect(
      find.descendant(of: almonds, matching: find.byIcon(Icons.check)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: rice, matching: find.byIcon(Icons.check)),
      findsNothing,
    );
  });

  testWidgets('each tile has one button semantics label with its USDA details',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final record = manualFood('usda:168878')!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FoodPictureGrid(
            records: [record],
            selectedId: record.id,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final label = 'White rice, 130 kcal / 100 g, ${record.description}';
    final tile = find.bySemanticsLabel(label);
    expect(tile, findsOneWidget);
    expect(
      tester.getSemantics(tile),
      isSemantics(
        isButton: true,
        isSelected: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('grid does not overflow at 320 px with text scale 2',
      (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final records = [
      manualFood('usda:168483')!,
      manualFood('usda:167762')!,
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FoodPictureGrid(
            records: records,
            onSelected: (_) {},
            padding: const EdgeInsets.all(16),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('food-picture-tile-usda:168483'));
    final second = find.byKey(const ValueKey('food-picture-tile-usda:167762'));
    expect(find.text('Sweet potato, baked'), findsOneWidget);
    expect(tester.getTopLeft(second).dy,
        greaterThan(tester.getBottomLeft(first).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('pictures stay side by side in the Change food dialog',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
        home: FoodSelectionDialog(name: 'Rice', grams: '100')));
    await tester.pumpAndSettle();
    final tiles = find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('food-picture-tile-'));
    expect(tester.getTopLeft(tiles.at(0)).dy, tester.getTopLeft(tiles.at(1)).dy);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a food without a photo falls back to the neutral icon',
      (tester) async {
    const record = ManualFoodRecord(
      id: 'usda:missing',
      description: 'Missing photo food',
      preparation: 'raw',
      per100: {'kcal': 10},
      sourceUrl: 'https://example.com',
      sourceArchiveSha256: 'archive',
      sourceRowSha256: 'row',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FoodPictureGrid(records: const [record], onSelected: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Missing photo food'), findsOneWidget);
    expect(find.byIcon(Icons.restaurant), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile food photo credits page lists every photo',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PilotProfileScreen(
          themeMode: ThemeMode.system,
          onThemeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final credits = find.text('Food photo credits');
    await tester.ensureVisible(credits);
    await tester.pumpAndSettle();
    // Tall enough to build every card of the scrolling list.
    tester.view.physicalSize = const Size(800, 100000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    await tester.tap(credits);
    await tester.pumpAndSettle();

    expect(find.text('Food photo credits'), findsOneWidget);
    expect(find.textContaining(', cropped'), 
        findsNWidgets(manualFoods.length + swissFoodPhotos.length));
    for (final record in manualFoods) {
      expect(find.text(foodShortName(record)), findsWidgets,
          reason: record.id);
      expect(find.text(foodPhotoFor(record)!.title), findsOneWidget,
          reason: record.id);
    }
    final pages = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((widget) => widget.data)
        .toList();
    expect(pages, [
      for (final record in manualFoods)
        startsWith(foodPhotoFor(record)!.page),
      for (final photo in swissFoodPhotos.values) startsWith(photo.page),
    ]);
  });
}
