import 'dart:io';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/features/tier1/barcode_entry.dart';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:flutter/material.dart';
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

final sample = BarcodeProduct(
    name: 'Cereal',
    gtin: Gtin.parse('4006381333931'),
    basis: BarcodeNutritionBasis(
        quantity: const BarcodeQuantity(amount: 50, unit: BarcodeUnit.g),
        nutrients: Tier1Nutrients(kcal: 200, proteinG: 5),
        labelSource: 'packaging'),
    servingQuantity: const BarcodeQuantity(amount: 75, unit: BarcodeUnit.g));

class _Lookup extends OffLookup {
  _Lookup([this.product]);
  final BarcodeProduct? product;
  @override
  Future<OffLookupResult> lookup(Gtin gtin) async =>
      OffLookupResult(OffLookupStatus.found, product ?? sample);
}

// Open Food Facts' own record for these rice cakes: a 23.5 g pack, a 2.35 g
// "serving", and the barcode inside the name.
final riceCakes = BarcodeProduct(
    name: 'Alnatura Reiswaffeln 4104420188174 Bio',
    gtin: Gtin.parse('4104420188174'),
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
  testWidgets('Scan offers barcode entry', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Tier1App(
      store: _Store(),
      camera: FakeCameraService(),
    ));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Scan or enter barcode'), findsOneWidget);
  });
}
