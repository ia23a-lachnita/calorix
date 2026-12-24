import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:calorix/features/tier1/targets.dart';


class _SendPhotos extends Tier1SendPhotosStore {
  _SendPhotos(
      {this.failWrite = false});
  bool saved = false;
  final bool failWrite;
  Completer<void>? writeGate;
  int writes = 0;

  @override
  Future<bool> read() async {
    return saved;
  }

  @override
  Future<void> write(bool value) async {
    writes++;
    if (failWrite) throw StateError('synthetic write failure');
    await writeGate?.future;
    saved = value;
  }
}

void main() {
  testWidgets('AI actions open local history and scan', (tester) async {
    var scans = 0;
    await tester.pumpWidget(MaterialApp(
        home: PilotAiScreen(
            meals: const [], onScan: () => scans++, onOpenMeal: (_) {})));
    expect(
        find.text('Open an estimated meal and choose Describe a correction.'),
        findsOneWidget);
    await tester.ensureVisible(find.text('Scan a meal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan a meal'));
    expect(scans, 1);
    await tester.ensureVisible(find.byTooltip('Correction history'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Correction history'));
    await tester.pumpAndSettle();
    expect(find.text('No corrections yet'), findsOneWidget);
  });

  testWidgets('correction history opens the actual saved meal', (tester) async {
    final meal = Tier1Meal(
        id: 'meal1',
        capturedAt: DateTime(2026),
        name: 'Lunch',
        adjustmentHistory: const [
          {'kind': 'portion', 'at': '2026-01-01T12:00:00Z'}
        ]);
    Tier1Meal? opened;
    await tester.pumpWidget(MaterialApp(
        home: PilotAiScreen(
            meals: [meal], onScan: () {}, onOpenMeal: (m) => opened = m)));
    await tester.tap(find.byTooltip('Correction history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lunch'));
    expect(opened, same(meal));
  });

  testWidgets('profile clearly describes local pilot and changes theme',
      (tester) async {
    ThemeMode? selected;
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system, onThemeChanged: (m) => selected = m)));
    expect(find.textContaining('stored on this device'), findsOneWidget);
    expect(find.textContaining('sync'), findsOneWidget);
    await tester.tap(find.text('Dark'));
    expect(selected, ThemeMode.dark);
  });
  testWidgets('profile shows saved target summary with full spoken words',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            onGoals: () {},
            targets: const Tier1Targets(
                kcal: 2400, proteinG: 170, carbsG: 250, fatG: 70))));
    await tester.scrollUntilVisible(
        find.text('2400 kcal · 170P / 250C / 70F'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('2400 kcal · 170P / 250C / 70F'), findsOneWidget);
    expect(
        find.bySemanticsLabel(RegExp(
            '2400 kilocalories, 170 grams protein, 250 grams carbs, 70 grams fat')),
        findsWidgets);
    semantics.dispose();
  });
  testWidgets('permission explanation continues without requesting permission',
      (tester) async {
    var continued = false;
    await tester.pumpWidget(MaterialApp(
        home: PilotPermissionExplanation(onContinue: () => continued = true)));
    expect(find.textContaining('enter a meal manually'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    expect(continued, isTrue);
  });

  testWidgets(
      'loading shows local preparation and profile offers no fake sign in',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: PilotLoadingScreen()));
    expect(find.text('GETTING READY'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system, onThemeChanged: (_) {})));
    expect(find.textContaining('Sign-in and meal sync are not available'),
        findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
  });

  test('send photos store has no answer by default and writes its key', () async {
    SharedPreferences.setMockInitialValues({});
    final store = Tier1SendPhotosStore();
    expect(await store.read(), isNull);
    await store.write(true);
    expect(await store.read(), isTrue);
    expect((await SharedPreferences.getInstance()).getBool('tier1.sendPhotos.v1'),
        isTrue);
  });

  testWidgets('profile shows the automatic photo switch and saves changes',
      (tester) async {
    final store = _SendPhotos();
    bool? changed;
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            sendPhotos: store,
            onSendPhotosChanged: (value) => changed = value)));
    await tester.pumpAndSettle();
    expect(find.text('Send photos automatically'), findsOneWidget);
    expect(
        find.text(
            'New photos go to Google Cloud in the United States for an estimate. When off, Ravlo asks each time.'),
        findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    expect(store.saved, isTrue);
    expect(changed, isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('closing profile while the switch saves still reports it',
      (tester) async {
    final store = _SendPhotos()..writeGate = Completer<void>();
    bool? changed;
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            sendPhotos: store,
            onSendPhotosChanged: (value) => changed = value)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    store.writeGate!.complete();
    await tester.pumpAndSettle();
    expect(changed, isTrue);
  });

  testWidgets('profile switch shows the saved state when saving fails',
      (tester) async {
    final store = _SendPhotos(failWrite: true);
    bool? changed;
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            sendPhotos: store,
            onSendPhotosChanged: (value) => changed = value)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(store.writes, 1);
    expect(store.saved, isFalse);
    expect(changed, isNull);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('profile hides the automatic photo switch without a photo cloud',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system, onThemeChanged: (_) {})));
    expect(find.text('Send photos automatically'), findsNothing);
  });
}
