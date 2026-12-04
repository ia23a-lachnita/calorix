import 'dart:async';
import 'dart:io';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/barcode_entry.dart';
import 'package:calorix/features/tier1/barcode_scanner.dart';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:calorix/features/tier1/product_lookup.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../scan/support/fake_camera_service.dart';

class _Store extends Tier1MealStore {
  _Store() : super(Directory('.'));
  final records = <Tier1Meal>[];
  bool fail = false;
  @override
  Future<List<Tier1Meal>> load() async => List.of(records);
  @override
  Future<void> save(Tier1Meal meal) async {
    if (fail) throw StateError('failed');
    records.add(meal.withRevision(1));
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal meal, int revision) async {
    if (fail) throw StateError('failed');
    final index =
        records.indexWhere((m) => m.id == meal.id && m.revision == revision);
    if (index < 0) return false;
    records[index] = meal.withRevision(revision + 1);
    return true;
  }
}

class _DelayedStore extends _Store {
  final gate = Completer<void>();
  @override
  Future<void> save(Tier1Meal meal) async {
    await gate.future;
    return super.save(meal);
  }
}

final sample = BarcodeProduct(
    name: 'Cereal',
    code: '4006381333931',
    basis: BarcodeNutritionBasis(
        quantity: const BarcodeQuantity(amount: 50, unit: BarcodeUnit.g),
        nutrients: Tier1Nutrients(kcal: 200, proteinG: 5),
        labelSource: 'packaging'),
    servingQuantity: const BarcodeQuantity(amount: 75, unit: BarcodeUnit.g));

class _Lookup implements ProductLookup {
  _Lookup([this.product]);
  final BarcodeProduct? product;
  @override
  Future<ProductLookupResult> find(String code) async =>
      ProductLookupResult(ProductLookupStatus.found,
          product: product ?? sample);
  @override
  Future<ProductLookupResult> choose(String code, ProductChoice choice) =>
      find(code);
  @override
  bool get searchesNames => false;
  @override
  Future<ProductLookupResult> search(String text) async =>
      const ProductLookupResult(ProductLookupStatus.invalid);
}

/// Swiss Shopping by name: two rice cakes, the second without a label.
class _Names implements ProductLookup {
  final searched = <String>[];
  final chosen = <String>[];
  static const choices = [
    ProductChoice(
        chain: 'migros',
        id: '100049700',
        name: 'Alnatura Reiswaffeln, Bio, Rote Beete & Apfel',
        size: '23.5g',
        imageUrl: 'https://image.migros.ch/rice.png'),
    ProductChoice(
        chain: 'coop',
        id: '4287291',
        name: 'Reiswaffeln mit Salz',
        size: '130g'),
  ];
  @override
  bool get searchesNames => true;
  @override
  Future<ProductLookupResult> search(String text) async {
    searched.add(text);
    return const ProductLookupResult(ProductLookupStatus.several,
        choices: choices);
  }

  @override
  Future<ProductLookupResult> find(String code) async =>
      const ProductLookupResult(ProductLookupStatus.notFound);
  @override
  Future<ProductLookupResult> choose(String code, ProductChoice choice) async {
    chosen.add('$code ${choice.chain}');
    if (choice.chain == 'coop') {
      return const ProductLookupResult(ProductLookupStatus.noLabel);
    }
    return ProductLookupResult(ProductLookupStatus.found,
        product: BarcodeProduct(
            name: choice.name,
            code: code,
            source: swissSource,
            shop: choice.shop,
            imageUrl: choice.imageUrl,
            basis: BarcodeNutritionBasis(
                quantity:
                    const BarcodeQuantity(amount: 100, unit: BarcodeUnit.g),
                nutrients: Tier1Nutrients(kcal: 372),
                labelSource: 'packaging'),
            productQuantity:
                const BarcodeQuantity(amount: 23.5, unit: BarcodeUnit.g)));
  }
}

// Open Food Facts' own record for these rice cakes: a 23.5 g pack, a 2.35 g
// "serving", and the barcode inside the name.
final riceCakes = BarcodeProduct(
    name: 'Alnatura Reiswaffeln 4104420188174 Bio',
    code: '4104420188174',
    basis: BarcodeNutritionBasis(
        quantity: const BarcodeQuantity(amount: 100, unit: BarcodeUnit.g),
        nutrients: Tier1Nutrients(kcal: 372),
        labelSource: 'manufacturer'),
    productQuantity: const BarcodeQuantity(amount: 23.5, unit: BarcodeUnit.g),
    servingQuantity: const BarcodeQuantity(amount: 2.35, unit: BarcodeUnit.g));

void main() {
  test('barcode label survives JSON and manual total correction invalidates it',
      () {
    final meal =
        Tier1Meal(id: 'food', capturedAt: DateTime(2026), name: 'Cereal')
            .withBarcodeLabel(
                sample, const BarcodeQuantity(amount: 75, unit: BarcodeUnit.g));
    final restored = Tier1Meal.fromJson(meal.toJson());
    expect(restored.served!.kcal, 300);
    expect(restored.served!.proteinG, 7.5);
    expect(
        restored
            .edit('Cereal', Tier1Nutrients(kcal: 12))
            .metadata
            .containsKey('barcodeLabel'),
        false);
  });

  testWidgets(
      'save and reopen changes serving; failure preserves existing meal',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _Store();
    Future<void> open([Tier1Meal? meal]) async {
      await tester.pumpWidget(MaterialApp(
          home: Builder(
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => BarcodeEntry(
                                  store: store,
                                  now: () => DateTime(2026),
                                  lookup: _Lookup(),
                                  meal: meal))),
                      child: const Text('Open'))))));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.enterText(
        find.widgetWithText(TextField, 'Barcode number'), '4006381333931');
    await tester.tap(find.text('Find product'));
    await tester.pumpAndSettle();
    expect(find.text('Label per 50 g'), findsOneWidget);
    expect(find.textContaining('300 kcal'), findsOneWidget);
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(store.records.single.served!.kcal, 300);
    await open(store.records.single);
    await tester.enterText(
        find.byKey(const ValueKey('barcode-serving')), '100');
    store.fail = true;
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(find.text('Could not save. Existing history was preserved.'),
        findsOneWidget);
    expect(store.records.single.served!.kcal, 300);
    store.fail = false;
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(store.records.single.served!.kcal, 400);
    expect(store.records.single.revision, 2);
  });
  testWidgets('Back waits for a pending save and the caller receives success',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _DelayedStore();
    Object? result;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      result = await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => BarcodeEntry(
                                  store: store,
                                  now: () => DateTime(2026),
                                  lookup: _Lookup())));
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Barcode number'), '4006381333931');
    await tester.tap(find.text('Find product'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Saving…'), findsOneWidget);
    expect(result, isNull);
    store.gate.complete();
    await tester.pumpAndSettle();
    expect(result, true);
    expect(store.records, hasLength(1));
  });

  testWidgets(
      'a failed pending save restores Back and leaves history unchanged',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _DelayedStore();
    var returned = false;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => BarcodeEntry(
                                  store: store,
                                  now: () => DateTime(2026),
                                  lookup: _Lookup())));
                      returned = true;
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Barcode number'), '4006381333931');
    await tester.tap(find.text('Find product'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(returned, false);
    store.gate.completeError(StateError('failed'));
    await tester.pumpAndSettle();
    expect(find.text('Could not save. Existing history was preserved.'),
        findsOneWidget);
    expect(store.records, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(returned, true);
  });

  testWidgets('scanner module unavailable offers retry and manual entry',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: BarcodeEntry(
            store: _Store(),
            now: () => DateTime(2026),
            lookup: _Lookup(),
            scan: () async =>
                throw PlatformException(code: 'scanner_module_unavailable'))));
    await tester.tap(find.text('Scan barcode'));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Scanner is not ready. Check your connection and try Scan barcode again, or enter the number below.'),
        findsOneWidget);
    expect(find.text('Scan barcode'), findsOneWidget);
    expect(find.text('Add manually'), findsOneWidget);
  });

  testWidgets('a small pack is prefilled whole and its name drops the code',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: BarcodeEntry(
            store: _Store(),
            now: () => DateTime(2026),
            lookup: _Lookup(riceCakes))));
    await tester.enterText(
        find.widgetWithText(TextField, 'Barcode number'), '4104420188174');
    await tester.tap(find.text('Find product'));
    await tester.pumpAndSettle();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('barcode-serving')));
    expect(field.controller!.text, '23.5');
  });
  testWidgets(
      'a name lists the shops\' products with pictures, and one without a label sends back to the list',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final names = _Names();
    final store = _Store();
    await tester.pumpWidget(MaterialApp(
        home: BarcodeEntry(
            store: store, now: () => DateTime(2026), lookup: names)));
    await tester.enterText(
        find.widgetWithText(TextField, 'Barcode, article number or name'),
        ' Reiswaffeln ');
    await tester.tap(find.text('Find product'));
    await tester.pumpAndSettle();
    expect(names.searched, ['Reiswaffeln']);
    expect(find.text('Pick the product.'), findsOneWidget);
    // Each result with its picture, or the pack icon when it has none.
    expect(find.byType(ProductPicture), findsNWidgets(2));
    expect(find.byIcon(Icons.inventory_2_outlined), findsWidgets);
    await tester.tap(find.text('Reiswaffeln mit Salz'));
    await tester.pumpAndSettle();
    expect(find.text('That product has no nutrition label. Pick another.'),
        findsOneWidget);
    await tester
        .tap(find.text('Alnatura Reiswaffeln, Bio, Rote Beete & Apfel'));
    await tester.pumpAndSettle();
    // Picked by name, kept under the shop's article number.
    expect(names.chosen, ['4287291 coop', '100049700 migros']);
    expect(find.text('Migros · 100049700'), findsOneWidget);
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('barcode-serving')));
    expect(field.controller!.text, '23.5');
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    final saved = Tier1Meal.fromJson(store.records.single.toJson());
    final label = saved.metadata['barcodeLabel'] as Map;
    expect(BarcodeProduct.fromJson(label['product']).imageUrl,
        'https://image.migros.ch/rice.png');
  });
  testWidgets('Scan offers barcode and product search', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Tier1App(
      store: _Store(),
      camera: FakeCameraService(),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Scan or find a product'), findsOneWidget);
  });

  testWidgets(
      "a photo's barcode is looked up at once and its label kept with the photo",
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = _Store();
    final photo = Tier1Meal(
        id: 'p',
        capturedAt: DateTime(2026),
        name: 'New meal',
        photoPath: '/missing.jpg',
        source: 'photo');
    await store.save(photo);
    await tester.pumpWidget(MaterialApp(
        home: BarcodeEntry(
            store: store,
            now: () => DateTime(2026),
            lookup: _Lookup(riceCakes),
            meal: store.records.single,
            initialCode: '4104420188174')));
    await tester.pumpAndSettle();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    // Read back as the store reads it: a photo with a label must load.
    final saved = Tier1Meal.fromJson(store.records.single.toJson());
    expect(saved.photoPath, '/missing.jpg');
    expect(saved.name, 'Alnatura Reiswaffeln Bio');
    expect(saved.served!.kcal, closeTo(87.42, 0.01));
    expect(saved.metadata['barcodeLabel'], isNotNull);
  });

  testWidgets('a meal photo with a barcode offers its label', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final read = <String>[];
    photoBarcodeReader = (path) async {
      read.add(path);
      return '4104420188174';
    };
    addTearDown(() => photoBarcodeReader = readPhotoBarcode);
    final store = _Store();
    await store.save(Tier1Meal(
        id: 'p',
        capturedAt: DateTime.now(),
        name: 'New meal',
        photoPath: '/missing.jpg',
        source: 'photo'));
    await tester
        .pumpWidget(Tier1App(store: store, camera: FakeCameraService()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('New meal').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('New meal').first);
    await tester.pumpAndSettle();
    expect(read, ['/missing.jpg']);
    expect(find.text('Barcode in this photo'), findsOneWidget);
    expect(find.text('Use its label'), findsOneWidget);
  });
}
