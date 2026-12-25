import 'dart:async';
import 'dart:io';

import 'package:calorix/features/tier1/barcode_entry.dart';
import 'package:calorix/features/tier1/food_picture_grid.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/off_lookup.dart';
import 'package:calorix/features/tier1/product_lookup.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../scan/support/fake_camera_service.dart';

class _MemoryStore extends Tier1MealStore {
  _MemoryStore() : super(Directory('.'));
  final records = <Tier1Meal>[];

  @override
  Future<List<Tier1Meal>> load() async => List.of(records);

  @override
  Future<void> save(Tier1Meal meal) async {
    records.add(meal.withRevision(meal.revision + 1));
  }

  @override
  Future<bool> replaceIfRevision(Tier1Meal meal, int revision) async => false;
}

class _FakeLookup implements ProductLookup {
  _FakeLookup({this.searchesNames = true});

  @override
  bool searchesNames;
  final searched = <String>[];
  final chosen = <String>[];
  Future<ProductLookupResult> Function(String text)? onSearch;
  Future<ProductLookupResult> Function(ProductChoice choice)? onChoose;

  @override
  Future<ProductLookupResult> search(String text) {
    searched.add(text);
    final handler = onSearch;
    if (handler != null) return handler(text);
    return Future.value(
        const ProductLookupResult(ProductLookupStatus.notFound));
  }

  @override
  Future<ProductLookupResult> choose(String code, ProductChoice choice) {
    chosen.add('$code ${choice.chain}');
    final handler = onChoose;
    if (handler != null) return handler(choice);
    return Future.value(ProductLookupResult(ProductLookupStatus.found,
        product: _barcodeProduct(choice)));
  }

  @override
  Future<ProductLookupResult> find(String code) async =>
      const ProductLookupResult(ProductLookupStatus.notFound);
}

const _migrosChoice = ProductChoice(
  chain: 'migros',
  id: '100049700',
  name: 'Alnatura Reiswaffeln Bio',
  size: '500 g',
  imageUrl: 'https://image.migros.ch/rice.png',
);

const _coopChoice = ProductChoice(
  chain: 'coop',
  id: '4287291',
  name: 'Coop Bio Vollmilch mit langem Namen für schmale Bildschirme',
  size: '1 l',
);

BarcodeProduct _barcodeProduct(ProductChoice choice, {BarcodeQuantity? pack}) =>
    BarcodeProduct(
      productQuantity: pack,
      name: choice.name,
      code: choice.id,
      source: swissSource,
      shop: choice.shop,
      imageUrl: choice.imageUrl,
      basis: BarcodeNutritionBasis(
          quantity: const BarcodeQuantity(amount: 100, unit: BarcodeUnit.g),
          nutrients:
              Tier1Nutrients(kcal: 372, proteinG: 8, carbsG: 60, fatG: 5),
          labelSource: 'packaging'),
    );

Future<void> _openAddFood(
  WidgetTester tester,
  Tier1MealStore store,
  ProductLookup lookup, {
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(Tier1App(
    store: store,
    camera: FakeCameraService(),
    lookup: lookup,
  ));
  await tester.pumpAndSettle();
  await tester.tap(textScale > 1.2
      ? find.byTooltip('Manual entry')
      : find.text('Manual entry'));
  await tester.pumpAndSettle();
  expect(find.text('Add food'), findsOneWidget);
}

const _products = ProductLookupResult(ProductLookupStatus.several,
    choices: [_migrosChoice]);

void main() {
  testWidgets(
      'search waits 700 ms after the last keystroke, needs three letters, and reuses a text',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zz');
    await tester.pump(const Duration(milliseconds: 800));
    expect(lookup.searched, isEmpty);
    expect(find.text('Migros and Coop'), findsNothing);

    await tester.enterText(search, 'zzm');
    await tester.pump(const Duration(milliseconds: 600));
    expect(lookup.searched, isEmpty);

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 600));
    expect(lookup.searched, isEmpty);
    await tester.pump(const Duration(milliseconds: 101));
    await tester.pump();
    expect(lookup.searched, ['zzmilk']);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);

    // Clearing cancels and hides the section.
    await tester.enterText(search, '');
    await tester.pump();
    expect(find.text('Migros and Coop'), findsNothing);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsNothing);

    // The same text again reuses the earlier answer.
    await tester.enterText(search, 'zzmilk');
    await tester.pump();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 800));
    expect(lookup.searched, ['zzmilk']);
  });

  testWidgets(
      'product results appear below built-in matches in the same scroll view',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'rice');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text('White rice'), findsOneWidget);
    expect(find.byType(FoodPictureGrid), findsOneWidget);

    final scrollable = find.descendant(
        of: find.byType(FoodPictureGrid), matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(
        find.text('Alnatura Reiswaffeln Bio'), 200,
        scrollable: scrollable);
    expect(find.text('Migros and Coop'), findsOneWidget);
    expect(find.text('Migros · 500 g'), findsOneWidget);
  });

  testWidgets('built-in foods stay usable while a product search is pending',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    final pending = Completer<ProductLookupResult>();
    lookup.onSearch = (_) => pending.future;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'rice');
    await tester.pump(const Duration(milliseconds: 701));
    expect(lookup.searched, ['rice']);
    expect(find.text('White rice'), findsOneWidget);

    await tester.tap(find.text('White rice'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Add meal'), findsOneWidget);
    expect(
        tester
            .widget<TextField>(
                find.byKey(const ValueKey('food-amount-input')))
            .controller!
            .text,
        '100');
    expect(find.text('130 kcal'), findsOneWidget);
  });

  testWidgets('the keyboard search action searches at once and ignores short text',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zz');
    await tester.showKeyboard(search);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 800));
    expect(lookup.searched, isEmpty);

    await tester.enterText(search, 'zzbread');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(lookup.searched, ['zzbread']);
    await tester.pumpAndSettle();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
  });

  testWidgets('an older answer for changed text is dropped', (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    final requests = <String, Completer<ProductLookupResult>>{};
    lookup.onSearch = (text) {
      final request = Completer<ProductLookupResult>();
      requests[text] = request;
      return request.future;
    };
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 701));
    expect(lookup.searched, ['zzmilk']);
    expect(find.text('Searching Migros and Coop…'), findsOneWidget);

    await tester.enterText(search, 'zzbread');
    await tester.pump(const Duration(milliseconds: 701));
    expect(lookup.searched, ['zzmilk', 'zzbread']);

    requests['zzmilk']!.complete(const ProductLookupResult(
        ProductLookupStatus.several,
        choices: [_migrosChoice]));
    await tester.pump();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsNothing);
    expect(find.text('Searching Migros and Coop…'), findsOneWidget);

    requests['zzbread']!.complete(const ProductLookupResult(
        ProductLookupStatus.several,
        choices: [_coopChoice]));
    await tester.pump();
    expect(
        find.text(
            'Coop Bio Vollmilch mit langem Namen für schmale Bildschirme'),
        findsOneWidget);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsNothing);

    // Returning to the earlier text reuses its stored answer.
    await tester.enterText(search, 'zzmilk');
    await tester.pump();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(lookup.searched, ['zzmilk', 'zzbread']);
  });

  testWidgets(
      'shows products, no result, and an unreachable answer with Try again',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text('Migros and Coop'), findsOneWidget);
    expect(
        find.text(
            'Your search goes to Swiss Shopping; pictures come from the shops.'),
        findsOneWidget);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(find.text('Migros · 500 g'), findsOneWidget);
    final picture = tester.widget<ProductPicture>(find.byType(ProductPicture));
    expect(picture.url, 'https://image.migros.ch/rice.png');
    final image = tester.widget<Image>(find.descendant(
        of: find.byType(ProductPicture), matching: find.byType(Image)));
    expect(image.fit, BoxFit.contain);

    lookup.onSearch = (_) async =>
        const ProductLookupResult(ProductLookupStatus.notFound);
    await tester.enterText(search, 'zznone');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text('No Migros or Coop product found.'), findsOneWidget);

    lookup.onSearch = (_) async =>
        const ProductLookupResult(ProductLookupStatus.unavailable);
    await tester.enterText(search, 'zzdown');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text("Migros and Coop can't be reached right now."),
        findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    lookup.onSearch = (_) async => _products;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(lookup.searched, ['zzmilk', 'zznone', 'zzdown', 'zzdown']);
  });

  testWidgets('a throwing lookup shows the unreachable answer', (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => throw StateError('offline');
    await _openAddFood(tester, store, lookup);
    await tester.enterText(find.byKey(const ValueKey('manual-food-search')), 'zzdown');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text("Migros and Coop can't be reached right now."),
        findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('does not call search or show the section when names are disabled',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup(searchesNames: false);
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    expect(find.text('Migros and Coop'), findsNothing);
    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 800));
    expect(lookup.searched, isEmpty);
    expect(find.text('Migros and Coop'), findsNothing);

    await tester.enterText(search, 'zzzzz');
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('No matching foods'), findsOneWidget);
    expect(lookup.searched, isEmpty);
  });

  testWidgets(
      'tapping a product opens BarcodeEntry, saves the meal and closes Add food once',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    lookup.onChoose = (choice) async => ProductLookupResult(
        ProductLookupStatus.found, product: _barcodeProduct(choice));
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alnatura Reiswaffeln Bio'));
    await tester.pumpAndSettle();

    expect(find.text('Add product'), findsOneWidget);
    expect(lookup.chosen, ['100049700 migros']);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(find.byKey(const ValueKey('barcode-serving')), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('barcode-serving')), '50');
    await tester.pump();
    await tester.ensureVisible(find.text('Save meal'));
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();

    expect(store.records, hasLength(1));
    expect(store.records.single.served!.kcal, 186);
    expect(find.text('Add food'), findsNothing);
    expect(find.text('Add product'), findsNothing);
    // Exactly the product page and Add food closed; the app remains.
    expect(find.text('Manual entry'), findsOneWidget);
  });

  testWidgets(
      'a label failure keeps its message and Add manually stays on Add food',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    lookup.onChoose = (_) async =>
        const ProductLookupResult(ProductLookupStatus.noLabel);
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alnatura Reiswaffeln Bio'));
    await tester.pumpAndSettle();

    expect(
        find.text(
            'This product has no usable nutrition label. Use manual entry instead.'),
        findsOneWidget);
    expect(find.text('Add manually'), findsOneWidget);
    await tester.tap(find.text('Add manually'));
    await tester.pumpAndSettle();

    expect(find.text('Add food'), findsOneWidget);
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(store.records, isEmpty);
    expect(lookup.searched, ['zzmilk']);
  });

  testWidgets('picking a food stops the product search; back resumes the text',
      (tester) async {
    final lookup = _FakeLookup()..onSearch = (_) async => _products;
    await _openAddFood(tester, _MemoryStore(), lookup);
    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'white rice');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('White rice'));
    await tester.pump(const Duration(milliseconds: 900));
    expect(lookup.searched, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.widgetWithText(TextField, 'white rice'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(lookup.searched, ['white rice']);
    expect(find.text(_migrosChoice.name), findsOneWidget);
  });

  testWidgets('a chosen product asks only for its amount, the pack in one tap',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup()..onSearch = (_) async => _products;
    var tries = 0;
    lookup.onChoose = (choice) async => ++tries == 1
        ? const ProductLookupResult(ProductLookupStatus.unavailable)
        : ProductLookupResult(ProductLookupStatus.found,
            product: _barcodeProduct(choice,
                pack: const BarcodeQuantity(
                    amount: 500, unit: BarcodeUnit.g)));
    await _openAddFood(tester, store, lookup);
    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'zzm');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(find.text('Matching foods'), findsNothing);
    await tester.tap(find.text(_migrosChoice.name));
    await tester.pumpAndSettle();
    expect(find.text('Scan barcode'), findsNothing);
    expect(find.text('Find product'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Half pack · 250 g'));
    await tester.pump();
    expect(
        tester
            .widget<ChoiceChip>(
                find.widgetWithText(ChoiceChip, 'Half pack · 250 g'))
            .selected,
        isTrue);
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(store.records.single.served!.kcal, 930);
  });

  testWidgets('a product added from Scan ends on Today', (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup()..onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nav-item-scan')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manual entry'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'reis');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_migrosChoice.name));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('barcode-serving')), '100');
    await tester.pump();
    await tester.tap(find.text('Save meal'));
    await tester.pumpAndSettle();
    expect(store.records, hasLength(1));
    expect(find.byKey(const ValueKey('tab-content-0')), findsOneWidget);
    expect(find.text('Take photo'), findsNothing);
  });

  testWidgets('typing scrolls back to the first match and hides the buttons',
      (tester) async {
    await _openAddFood(
        tester, _MemoryStore(), _FakeLookup(searchesNames: false));
    await tester.drag(find.byType(FoodPictureGrid), const Offset(0, -900));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.enterText(
        find.byKey(const ValueKey('manual-food-search')), 'egg');
    await tester.pumpAndSettle();
    expect(
        tester
            .state<ScrollableState>(find.descendant(
                of: find.byType(FoodPictureGrid),
                matching: find.byType(Scrollable)))
            .position
            .pixels,
        0);
    expect(find.text('Create custom food'), findsNothing);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(find.text('Create custom food'), findsOneWidget);
  });

  testWidgets('back from a product keeps the query and results', (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alnatura Reiswaffeln Bio'));
    await tester.pumpAndSettle();
    expect(find.text('Add product'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.text('Add food'), findsOneWidget);
    final field = tester.widget<EditableText>(find.descendant(
        of: search, matching: find.byType(EditableText)));
    expect(field.controller.text, 'zzmilk');
    expect(find.text('Alnatura Reiswaffeln Bio'), findsOneWidget);
    expect(lookup.searched, ['zzmilk']);
  });

  testWidgets('the product timer is cancelled when Add food is left',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async => _products;
    await _openAddFood(tester, store, lookup);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzmilk');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Searching Migros and Coop…'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Add food'), findsNothing);

    await tester.pump(const Duration(milliseconds: 1000));
    expect(lookup.searched, isEmpty);
  });

  testWidgets('no overflow at 320 px and text scale 2 across product states',
      (tester) async {
    final store = _MemoryStore();
    final lookup = _FakeLookup();
    lookup.onSearch = (_) async =>
        const ProductLookupResult(ProductLookupStatus.unavailable);
    await _openAddFood(tester, store, lookup,
        size: const Size(320, 800), textScale: 2);
    expect(tester.takeException(), isNull);
    final search = find.byKey(const ValueKey('manual-food-search'));

    await tester.enterText(search, 'zzdown');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text("Migros and Coop can't be reached right now."),
        findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(tester.takeException(), isNull);

    lookup.onSearch = (_) async => const ProductLookupResult(
        ProductLookupStatus.several,
        choices: [_migrosChoice, _coopChoice]);
    await tester.enterText(search, 'zzz');
    await tester.pump(const Duration(milliseconds: 701));
    await tester.pumpAndSettle();
    expect(find.text('Migros and Coop'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(find.byType(FoodPictureGrid), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Migros · 500 g'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
