import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'food_picture_grid.dart';
import 'local_meal.dart';
import 'manual_nutrient_catalog.dart';
import 'portion_input.dart';
import 'swiss_foods.dart';

const foodAmountLimitMessage = 'Enter 1 to 5000 g.';
const foodAmountMaxGrams = 5000.0;
const maxToppings = 8;
const maxPortionCount = 20;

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

/// Quick amounts for a food that has no portion row.
List<FoodAmountChoice> _otherAmountChoices(AddFood food) {
  final reference = householdReferences[food.id];
  if (reference != null && reference.unit == 'pieces') {
    final perPiece = reference.grams / reference.amount;
    return List.unmodifiable([
      for (final count in const [1, 2, 3])
        FoodAmountChoice(
            count == 1 ? '1 piece' : '$count pieces', count * perPiece),
    ]);
  }
  final small =
      RegExp(r'\b(oil|butter|dressing|mayonnaise)\b', caseSensitive: false)
          .hasMatch(food.name);
  final amounts =
      small ? const <double>[5, 10, 15, 30] : const <double>[50, 100, 150, 200];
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

double _initialOtherAmountGrams(AddFood food) {
  final reference = householdReferences[food.id];
  if (reference != null && reference.unit == 'pieces') {
    return reference.grams / reference.amount;
  }
  final small =
      RegExp(r'\b(oil|butter|dressing|mayonnaise)\b', caseSensitive: false)
          .hasMatch(food.name);
  return small ? 10 : 100;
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

String _singularUnit(String word) {
  final lower = word.toLowerCase();
  if (lower.endsWith('ies') && word.length > 3) {
    return '${word.substring(0, word.length - 3)}y';
  }
  if (lower.endsWith('oes') ||
      lower.endsWith('ses') ||
      lower.endsWith('xes') ||
      lower.endsWith('ches') ||
      lower.endsWith('shes')) {
    return word.substring(0, word.length - 2);
  }
  if (lower.endsWith('s') && !lower.endsWith('ss') && word.length > 2) {
    return word.substring(0, word.length - 1);
  }
  return word;
}

String _pluralUnit(String word, String one) {
  if (word != one) return word;
  if (RegExp(r'(tomato|potato)$', caseSensitive: false).hasMatch(one) ||
      one.toLowerCase().endsWith('s') ||
      one.toLowerCase().endsWith('x') ||
      one.toLowerCase().endsWith('ch') ||
      one.toLowerCase().endsWith('sh')) {
    return '${one}es';
  }
  return '${one}s';
}

/// The counted unit of a portion label, such as "slice"/"slices" with [count].
/// Fraction labels ("1/2 kebab") and loose labels ("thin layer") have none.
ComponentPiece? pieceForPortion(String label, int count) {
  if (count < 1 || count > 500) return null;
  final match = RegExp(r'^(\d+)\s+([^\d].*)$').firstMatch(label.trim());
  if (match == null) return null;
  final unit = match.group(2)!.trim();
  // "1 large" names a size, not something to count.
  if (unit.isEmpty ||
      RegExp(r'^(small|medium|large|mini)$', caseSensitive: false)
          .hasMatch(unit) ||
      unit.length > 40 ||
      unit.contains('/') ||
      unit.contains('=')) {
    return null;
  }
  final one = _singularUnit(unit);
  if (one.isEmpty || one.length > 40) return null;
  final many = _pluralUnit(unit, one);
  if (many.isEmpty || many.length > 40) return null;
  return (one: one, many: many, count: count);
}

/// The count written in a portion label, e.g. 2 for "2 slices".
int? _labelCount(String label) {
  final match = RegExp(r'^(\d+)\s+').firstMatch(label.trim());
  if (match == null) return null;
  final count = int.tryParse(match.group(1)!);
  return count == null || count < 1 || count > 500 ? null : count;
}

/// What one Add meal tap produces.
class FoodAmountResult {
  const FoodAmountResult({
    required this.mealName,
    required this.nutrients,
    required this.parts,
    this.mix,
  });

  /// The ready-made combination this still is, if it is one.
  final AddFood? mix;
  final String mealName;
  final Tier1Nutrients nutrients;
  final List<AddFoodPart> parts;

  double get grams => parts.first.grams;
}

class FoodAmountStep extends StatefulWidget {
  const FoodAmountStep({
    super.key,
    this.record,
    this.food,
    this.onAdd,
    this.onSubmit,
    this.enabled = true,
    this.message,
    this.toppings,
  }) : assert(record != null || food != null);

  final ManualFoodRecord? record;
  final AddFood? food;
  final void Function(Tier1Nutrients nutrients, double grams)? onAdd;
  final ValueChanged<FoodAmountResult>? onSubmit;
  final bool enabled;

  /// Why the meal could not be saved.
  final String? message;

  /// Toppings offered for bread; defaults to the loaded catalog.
  final List<AddFood>? toppings;

  @override
  State<FoodAmountStep> createState() => _FoodAmountStepState();
}

class _ToppingRow {
  _ToppingRow({required this.food, this.portionLabel, required this.grams});
  final AddFood food;
  String? portionLabel;
  double grams;
}

class _FoodAmountStepState extends State<FoodAmountStep> {
  late final AddFood _food;
  AddFood? _mix;
  late final List<FoodAmountChoice> _choices;
  late final TextEditingController _grams;
  int? _selectedPortion;
  int _count = 1;
  final List<_ToppingRow> _toppings = [];

  bool get _hasPortions => _food.portions.isNotEmpty;

  @override
  void initState() {
    super.initState();
    final record = widget.record;
    final picked = widget.food ?? AddFood.fromManualRecord(record!);
    if (picked.mix.isNotEmpty) {
      _startMix(picked);
      return;
    }
    _food = picked;
    if (_hasPortions) {
      _selectedPortion = _food.firstPortion ?? 0;
      if (_selectedPortion! < 0 || _selectedPortion! >= _food.portions.length) {
        _selectedPortion = 0;
      }
      _choices = const [];
      _grams = TextEditingController(
          text: _formatAmount(_food.portions[_selectedPortion!].grams));
    } else if (record != null) {
      _choices = foodAmountChoices(record);
      _grams = TextEditingController(
          text: _formatAmount(initialFoodAmountGrams(record)));
    } else {
      _choices = _otherAmountChoices(_food);
      _grams = TextEditingController(
          text: _formatAmount(_initialOtherAmountGrams(_food)));
    }
  }

  /// Opens the bread with the usual toppings already on it.
  void _startMix(AddFood picked) {
    _mix = picked;
    final bread = picked.mix.first;
    _food = bread.food;
    _choices = const [];
    _grams = TextEditingController(text: _formatAmount(bread.grams));
    final portions = _food.portions;
    // The usual portion first, so 90 g of bread reads as two slices.
    final order = [
      if (_food.firstPortion != null) _food.firstPortion!,
      for (var i = 0; i < portions.length; i++) i,
    ];
    for (final count in [1, 2, 3]) {
      final index = order
          .where((i) => portions[i].grams * count == bread.grams)
          .firstOrNull;
      if (index == null) continue;
      _selectedPortion = index;
      _count = count;
      break;
    }
    for (final part in picked.mix.skip(1)) {
      _toppings.add(_ToppingRow(
        food: part.food,
        portionLabel: part.food.portions
            .where((portion) => portion.grams == part.grams)
            .firstOrNull
            ?.label,
        grams: part.grams,
      ));
    }
  }

  /// The combination while it still has exactly its usual toppings.
  AddFood? get _unchangedMix {
    final mix = _mix;
    if (mix == null || mix.mix.length != _toppings.length + 1) return null;
    for (var i = 0; i < _toppings.length; i++) {
      if (_toppings[i].food.id != mix.mix[i + 1].food.id) return null;
    }
    return mix;
  }

  @override
  void dispose() {
    _grams.dispose();
    super.dispose();
  }

  void _selectChip(double grams) {
    setState(() => _grams.text = _formatAmount(grams));
  }

  void _selectPortion(int index) {
    setState(() {
      _selectedPortion = index;
      _count = 1;
      _grams.text = _formatAmount(_food.portions[index].grams);
    });
  }

  bool _countFits(int value) {
    final index = _selectedPortion;
    return index != null &&
        value >= 1 &&
        value <= maxPortionCount &&
        _food.portions[index].grams * value <= foodAmountMaxGrams;
  }

  void _setCount(int value) {
    final index = _selectedPortion;
    if (index == null || !_countFits(value)) return;
    setState(() {
      _count = value;
      _grams.text = _formatAmount(_food.portions[index].grams * value);
    });
  }

  List<AddFood> get _toppingFoods =>
      widget.toppings ?? currentAddFoodCatalog().toppings;

  void _addTopping(AddFood food) {
    if (_toppings.length >= maxToppings) return;
    final portion =
        food.portions.isEmpty ? null : food.portions[food.firstPortion ?? 0];
    setState(() {
      _toppings.add(_ToppingRow(
        food: food,
        portionLabel: portion?.label,
        grams: portion?.grams ?? 100,
      ));
    });
  }

  void _removeTopping(int index) {
    setState(() => _toppings.removeAt(index));
  }

  String _toppingSummary(_ToppingRow row) {
    final grams = '${_formatAmount(row.grams)} g';
    return row.portionLabel == null ? grams : '${row.portionLabel} · $grams';
  }

  Future<void> _editTopping(int index) async {
    final row = _toppings[index];
    final food = row.food;
    var selected = food.portions.indexWhere((portion) =>
        portion.label == row.portionLabel && portion.grams == row.grams);
    if (selected < 0) selected = -1;
    final grams = TextEditingController(text: _formatAmount(row.grams));
    String? chosenLabel = selected < 0 ? null : food.portions[selected].label;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 16,
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom + 20),
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            final currentGrams = parseFoodAmount(grams.text);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(food.name, style: Theme.of(context).textTheme.titleMedium),
                if (food.portions.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (var i = 0; i < food.portions.length; i++)
                        ChoiceChip(
                          key: ValueKey(
                              'topping-sheet-portion-${food.portions[i].label}'),
                          label: Text(food.portions[i].label),
                          selected: selected == i,
                          onSelected: (_) {
                            setSheetState(() {
                              selected = i;
                              chosenLabel = food.portions[i].label;
                              grams.text =
                                  _formatAmount(food.portions[i].grams);
                            });
                          },
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('topping-sheet-grams'),
                  controller: grams,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                  ],
                  onChanged: (_) => setSheetState(() {
                    selected = -1;
                    chosenLabel = null;
                  }),
                  decoration: const InputDecoration(labelText: 'Amount (g)'),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('topping-sheet-done'),
                      onPressed: currentGrams == null
                          ? null
                          : () {
                              setState(() {
                                _toppings[index] = _ToppingRow(
                                  food: food,
                                  portionLabel: chosenLabel,
                                  grams: currentGrams,
                                );
                              });
                              Navigator.pop(sheetContext);
                            },
                      child: const Text('Done'),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _openToppingSearch() async {
    final controller = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.75,
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            final matches = controller.text.trim().isEmpty
                ? _toppingFoods
                : searchAddFoods(controller.text, foods: _toppingFoods);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Text('Add topping',
                      style: Theme.of(context).textTheme.titleMedium),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    key: const ValueKey('topping-search'),
                    controller: controller,
                    autofocus: true,
                    onChanged: (_) => setSheetState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Search toppings',
                      prefixIcon: Icon(Icons.search),
                    ),
                  ),
                ),
                Expanded(
                  child: matches.isEmpty
                      ? const Center(child: Text('No matching toppings'))
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (context, index) {
                            final topping = matches[index];
                            return ListTile(
                              key: ValueKey('topping-option-${topping.id}'),
                              leading: SizedBox.square(
                                dimension: 40,
                                child: topping.photo == null
                                    ? AddFoodIcon(food: topping, size: 22)
                                    : Image.asset(topping.photo!.asset,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            AddFoodIcon(
                                                food: topping, size: 22)),
                              ),
                              title: Text(topping.name),
                              subtitle: topping.shownGermanName.isEmpty
                                  ? null
                                  : Text(topping.shownGermanName),
                              onTap: _toppings.length >= maxToppings
                                  ? null
                                  : () {
                                      _addTopping(topping);
                                      Navigator.pop(sheetContext);
                                    },
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _add() {
    final grams = parseFoodAmount(_grams.text);
    if (grams == null || !widget.enabled) return;
    final selectedPortion =
        _selectedPortion == null ? null : _food.portions[_selectedPortion!];
    final parts = <AddFoodPart>[
      AddFoodPart(
        food: _food,
        grams: grams,
        portionLabel: selectedPortion?.label,
        piece: selectedPortion == null
            ? null
            : pieceForPortion(selectedPortion.label,
                (_labelCount(selectedPortion.label) ?? 1) * _count),
      ),
      for (final row in _toppings)
        AddFoodPart(
          food: row.food,
          grams: row.grams,
          portionLabel: row.portionLabel,
          piece: row.portionLabel == null
              ? null
              : pieceForPortion(
                  row.portionLabel!, _labelCount(row.portionLabel!) ?? 1),
        ),
    ];
    final nutrients = sumAddFoodParts(parts);
    final mix = _unchangedMix;
    final name = mix?.name ??
        addFoodMealName(_food, [for (final row in _toppings) row.food]);
    if (widget.enabled) {
      if (widget.onSubmit != null) {
        widget.onSubmit!(FoodAmountResult(
            mealName: name, nutrients: nutrients, parts: parts, mix: mix));
      } else {
        widget.onAdd?.call(nutrients, grams);
      }
    }
  }

  Tier1Nutrients _total(List<AddFoodPart> parts) => sumAddFoodParts(parts);

  Widget _toppingArea(ThemeData theme) {
    final foods = _toppingFoods;
    if (!_food.isBread && _mix == null || foods.isEmpty && _toppings.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Text('Add toppings',
            key: const ValueKey('add-toppings-title'),
            style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_toppings.length < maxToppings)
          SizedBox(
            height: 104,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: foods.length + 1,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                if (index == foods.length) {
                  return _toppingSearchTile(theme);
                }
                final topping = foods[index];
                return _toppingTile(theme, topping);
              },
            ),
          )
        else
          Text('Up to $maxToppings toppings.',
              style: theme.textTheme.bodySmall),
        if (_toppings.isNotEmpty) const SizedBox(height: 8),
        for (var i = 0; i < _toppings.length; i++)
          Padding(
            key: ValueKey('topping-row-$i'),
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 36,
                  child: _toppings[i].food.photo == null
                      ? AddFoodIcon(food: _toppings[i].food, size: 20)
                      : Image.asset(_toppings[i].food.photo!.asset,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              AddFoodIcon(food: _toppings[i].food, size: 20)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(_toppings[i].food.name,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                TextButton(
                  key: ValueKey('topping-portion-$i'),
                  onPressed: widget.enabled ? () => _editTopping(i) : null,
                  child: Text(_toppingSummary(_toppings[i])),
                ),
                IconButton(
                  key: ValueKey('topping-remove-$i'),
                  tooltip: 'Remove ${_toppings[i].food.name}',
                  onPressed: widget.enabled ? () => _removeTopping(i) : null,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _toppingTile(ThemeData theme, AddFood topping) {
    final scheme = theme.colorScheme;
    return SizedBox(
      width: 78,
      child: InkWell(
        key: ValueKey('topping-tile-${topping.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: widget.enabled ? () => _addTopping(topping) : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: topping.photo == null
                    ? AddFoodIcon(food: topping, size: 26)
                    : Image.asset(topping.photo!.asset,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            AddFoodIcon(food: topping, size: 26)),
              ),
            ),
            const SizedBox(height: 4),
            // Always two lines high, so the pictures line up.
            SizedBox(
              height: MediaQuery.textScalerOf(context)
                          .scale(theme.textTheme.bodySmall?.fontSize ?? 12) *
                      1.15 *
                      2 +
                  2,
              child: Text(
                topping.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface,
                  height: 1.15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toppingSearchTile(ThemeData theme) {
    final scheme = theme.colorScheme;
    return SizedBox(
      width: 78,
      child: InkWell(
        key: const ValueKey('topping-search-tile'),
        borderRadius: BorderRadius.circular(14),
        onTap: widget.enabled ? _openToppingSearch : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.search, color: scheme.onSecondaryContainer),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Search',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shown = _unchangedMix ?? _food;
    final photo = shown.photo;
    final grams = parseFoodAmount(_grams.text);
    final parts = <AddFoodPart>[
      if (grams != null) AddFoodPart(food: _food, grams: grams),
      if (grams != null)
        for (final row in _toppings)
          AddFoodPart(food: row.food, grams: row.grams),
    ];
    final nutrients = grams == null ? null : _total(parts);

    Widget fallback() => AddFoodIcon(food: shown, size: 40);
    final chips = _hasPortions
        ? [
            for (var i = 0; i < _food.portions.length; i++)
              ChoiceChip(
                key: ValueKey('food-amount-chip-${_food.portions[i].label}'),
                label: Text(_food.portions[i].label),
                selected: _selectedPortion == i,
                onSelected: widget.enabled ? (_) => _selectPortion(i) : null,
              ),
          ]
        : [
            for (final choice in _choices)
              ChoiceChip(
                key: ValueKey('food-amount-chip-${choice.label}'),
                label: Text(choice.label),
                selected: grams != null && (grams - choice.grams).abs() < 1e-9,
                onSelected:
                    widget.enabled ? (_) => _selectChip(choice.grams) : null,
              ),
          ];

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
          _mix == null || _unchangedMix != null
              ? shown.name
              : addFoodMealName(_food, [for (final row in _toppings) row.food]),
          key: const ValueKey('food-amount-title'),
          style: theme.textTheme.headlineSmall,
        ),
        if (shown.shownGermanName.isNotEmpty &&
            (_mix == null || _unchangedMix != null)) ...[
          const SizedBox(height: 2),
          Text(
            shown.shownGermanName,
            key: const ValueKey('food-amount-german-name'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_mix != null) ...[
          Text(_food.name,
              key: const ValueKey('food-amount-bread'),
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
        ],
        TextField(
          key: const ValueKey('food-amount-input'),
          controller: _grams,
          enabled: widget.enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
          ],
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {
            if (_hasPortions) {
              _selectedPortion = null;
              _count = 1;
            }
          }),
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
          children: chips,
        ),
        if (_hasPortions) ...[
          const SizedBox(height: 8),
          Row(
            key: const ValueKey('food-amount-stepper'),
            children: [
              TextButton(
                key: const ValueKey('food-amount-minus'),
                onPressed:
                    widget.enabled && _selectedPortion != null && _count > 1
                        ? () => _setCount(_count - 1)
                        : null,
                child: const Text('−'),
              ),
              Text(
                '$_count ×',
                key: const ValueKey('food-amount-count'),
                style: theme.textTheme.titleMedium,
              ),
              TextButton(
                key: const ValueKey('food-amount-plus'),
                onPressed: widget.enabled && _countFits(_count + 1)
                    ? () => _setCount(_count + 1)
                    : null,
                child: const Text('+'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _selectedPortion == null
                      ? 'Manual amount'
                      : '${_food.portions[_selectedPortion!].label} · ${_formatAmount(grams ?? 0)} g',
                  key: const ValueKey('food-amount-portion-summary'),
                  style: theme.textTheme.bodySmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
        _toppingArea(theme),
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
