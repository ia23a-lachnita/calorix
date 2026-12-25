import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'food_picture_grid.dart';
import 'local_meal.dart';
import 'manual_nutrient_catalog.dart';
import 'portion_input.dart';

const foodAmountLimitMessage = 'Enter 1 to 5000 g.';
const foodAmountMaxGrams = 5000.0;

/// One quick amount on the built-in food step.
class FoodAmountChoice {
  const FoodAmountChoice(this.label, this.grams);
  final String label;
  final double grams;
}

/// A piece reference (eggs) for a built-in food, if it has one.
HouseholdReference? pieceReferenceFor(ManualFoodRecord record) {
  final reference = householdReferences[record.id];
  return reference != null && reference.unit == 'pieces' ? reference : null;
}

/// Oils, butter, dressings and mayonnaise are used in spoon-sized amounts.
bool isSmallAmountFood(ManualFoodRecord record) {
  // Whole words: "boiled" is no oil.
  return RegExp(r'\b(oil|butter|dressing|mayonnaise)\b', caseSensitive: false)
      .hasMatch(foodShortName(record));
}

String _formatAmount(double value) => value == value.roundToDouble()
    ? value.round().toString()
    : value
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');

/// Quick amounts for a built-in food, in grams.
List<FoodAmountChoice> foodAmountChoices(ManualFoodRecord record) {
  final piece = pieceReferenceFor(record);
  if (piece != null) {
    final perPiece = piece.grams / piece.amount;
    return List.unmodifiable([
      for (final count in const [1, 2, 3])
        FoodAmountChoice(
            count == 1 ? '1 piece' : '$count pieces', count * perPiece),
    ]);
  }
  final amounts = isSmallAmountFood(record)
      ? const <double>[5, 10, 15, 30]
      : const <double>[50, 100, 150, 200];
  return List.unmodifiable([
    for (final grams in amounts)
      FoodAmountChoice('${_formatAmount(grams)} g', grams),
  ]);
}

/// The amount shown when the step opens: 100 g, one piece for piece foods, or
/// 10 g for foods used by the spoon.
double initialFoodAmountGrams(ManualFoodRecord record) {
  final piece = pieceReferenceFor(record);
  if (piece != null) return piece.grams / piece.amount;
  return isSmallAmountFood(record) ? 10 : 100;
}

/// Positive grams up to 5000. A comma or a point both work as decimal mark.
double? parseFoodAmount(String text) {
  final value = double.tryParse(text.trim().replaceAll(',', '.'));
  if (value == null ||
      !value.isFinite ||
      value <= 0 ||
      value > foodAmountMaxGrams) {
    return null;
  }
  return value;
}

/// per100 x grams / 100, with the catalog's full precision.
Tier1Nutrients foodAmountNutrients(ManualFoodRecord record, double grams) =>
    Tier1Nutrients.fromJson(record.per100).scaled(grams / 100);

/// The built-in food step shown inside the meal editor.
class FoodAmountStep extends StatefulWidget {
  const FoodAmountStep({
    super.key,
    required this.record,
    required this.onAdd,
    this.enabled = true,
    this.message,
  });

  final ManualFoodRecord record;
  final void Function(Tier1Nutrients nutrients, double grams) onAdd;
  final bool enabled;

  /// Why the meal could not be saved.
  final String? message;

  @override
  State<FoodAmountStep> createState() => _FoodAmountStepState();
}

class _FoodAmountStepState extends State<FoodAmountStep> {
  late final TextEditingController _grams = TextEditingController(
      text: _formatAmount(initialFoodAmountGrams(widget.record)));

  @override
  void dispose() {
    _grams.dispose();
    super.dispose();
  }

  void _selectChip(double grams) {
    setState(() => _grams.text = _formatAmount(grams));
  }

  void _add() {
    final grams = parseFoodAmount(_grams.text);
    if (grams == null || !widget.enabled) return;
    widget.onAdd(foodAmountNutrients(widget.record, grams), grams);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final photo = foodPhotoFor(widget.record);
    final choices = foodAmountChoices(widget.record);
    final grams = parseFoodAmount(_grams.text);
    final nutrients =
        grams == null ? null : foodAmountNutrients(widget.record, grams);

    Widget fallback() => FoodPhotoFallback(theme: theme);
    return ListView(
      key: const ValueKey('food-amount-step'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: [
        LayoutBuilder(
          builder: (context, constraints) => SizedBox(
            height: math.min(constraints.maxWidth * 3 / 4, 200.0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: photo == null
                  ? fallback()
                  : Image.asset(
                      photo.asset,
                      key: const ValueKey('food-amount-photo'),
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                      errorBuilder: (_, __, ___) => fallback(),
                    ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          foodShortName(widget.record),
          key: const ValueKey('food-amount-title'),
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('food-amount-input'),
          controller: _grams,
          enabled: widget.enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
          ],
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'Amount (g)',
            errorText: grams == null ? foodAmountLimitMessage : null,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final choice in choices)
              ChoiceChip(
                key: ValueKey('food-amount-chip-${choice.label}'),
                label: Text(choice.label),
                selected: grams != null && (grams - choice.grams).abs() < 1e-9,
                onSelected:
                    widget.enabled ? (_) => _selectChip(choice.grams) : null,
              ),
          ],
        ),
        const SizedBox(height: 16),
        _AmountResult(nutrients: nutrients),
        const SizedBox(height: 16),
        if (widget.message != null) ...[
          Text(widget.message!,
              style: TextStyle(color: theme.colorScheme.error)),
          const SizedBox(height: 8),
        ],
        FilledButton(
          key: const ValueKey('food-amount-add'),
          onPressed: widget.enabled && grams != null ? _add : null,
          child: const Text('Add meal'),
        ),
      ],
    );
  }
}

class _AmountResult extends StatelessWidget {
  const _AmountResult({required this.nutrients});
  final Tier1Nutrients? nutrients;

  String macro(double? value) => value == null ? '—' : '${value.round()} g';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kcal = nutrients == null ? '—' : '${nutrients!.kcal.round()} kcal';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            kcal,
            key: const ValueKey('food-amount-kcal'),
            maxLines: 1,
            style: theme.textTheme.displaySmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          children: [
            Text(
              'Protein ${macro(nutrients?.proteinG)}',
              key: const ValueKey('food-amount-protein'),
              style: theme.textTheme.titleMedium,
            ),
            Text(
              'Carbs ${macro(nutrients?.carbsG)}',
              key: const ValueKey('food-amount-carbs'),
              style: theme.textTheme.titleMedium,
            ),
            Text(
              'Fat ${macro(nutrients?.fatG)}',
              key: const ValueKey('food-amount-fat'),
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
      ],
    );
  }
}
