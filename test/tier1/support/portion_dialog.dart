import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Finder portionGramsField() => find.widgetWithText(TextFormField, 'Portion (g)');

/// Opens the weighed grams section of the portion dialog when it is collapsed.
Future<void> openPortionGrams(WidgetTester tester) async {
  final toggle = find.text('Weighed it? Enter grams');
  if (toggle.evaluate().isEmpty) return;
  await tester.ensureVisible(toggle);
  await tester.pumpAndSettle();
  await tester.tap(toggle);
  await tester.pumpAndSettle();
}

/// Types a weight into the portion dialog, opening the grams section first.
Future<void> enterPortionGrams(WidgetTester tester, String value) async {
  await openPortionGrams(tester);
  final field = portionGramsField();
  await tester.ensureVisible(field);
  await tester.pumpAndSettle();
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}
