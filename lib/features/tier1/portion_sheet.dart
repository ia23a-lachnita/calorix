import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'local_meal.dart';
import 'portion_input.dart';
import 'portion_input_dialog.dart';

/// What the portion dialog returns: grams plus the optional counted input,
/// whether the amount was weighed, and whether the photo estimate was restored.
class PortionResult {
  const PortionResult(
      {required this.grams,
      this.input,
      this.weighed = false,
      this.restore = false});
  final double grams;
  final PortionInput? input;
  final bool weighed;
  final bool restore;
}

/// Presentation-only number formatting for the portion dialog.
String formatPortionNumber(double value) {
  if (!value.isFinite) return '';
  if (value == 0) return '0';
  if (value > 0 && value < .01) return value.toStringAsPrecision(2);
  return value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

double parsePortionNumber(String text) =>
    double.tryParse(text.trim().replaceAll(',', '.')) ?? double.nan;

/// Count shown when the dialog opens: whole numbers, halves below 3.
double startingPieceCount(double value) {
  if (!value.isFinite || value <= 0) return 0;
  if (value < 3) return (value * 2).round() / 2;
  return value.round().toDouble();
}

/// Replaces the portion AlertDialog's old grams-only form. It asks in the
/// unit the estimate names ([piece]), and keeps grams behind an explicit
/// "Weighed it?" choice.
class PortionSheet extends StatefulWidget {
  const PortionSheet(
      {super.key,
      required this.foodName,
      required this.originalGrams,
      required this.currentGrams,
      required this.kcalAt,
      this.piece,
      this.foodReplaced = false,
      this.originalPrediction,
      this.hasManualNutritionOverride = false,
      this.weighed = false,
      this.recordId,
      this.previousInput,
      this.onRejected});
  final String foodName;
  final double originalGrams;
  final double currentGrams;
  final ComponentPiece? piece;
  final bool foodReplaced;
  final String? originalPrediction;
  final bool hasManualNutritionOverride;
  final bool weighed;
  final String? recordId;
  final PortionInput? previousInput;
  final double? Function(double grams) kcalAt;
  final VoidCallback? onRejected;

  @override
  State<PortionSheet> createState() => _PortionSheetState();
}

class _PortionSheetState extends State<PortionSheet> {
  static const _shares = <(String, int, int)>[
    ('None', 0, 1),
    ('¼', 1, 4),
    ('Half', 1, 2),
    ('¾', 3, 4),
    ('All', 1, 1),
  ];

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _count;
  late final TextEditingController _grams;
  late bool _showGrams;
  late bool _weighed;
  bool _touchedCount = false;
  bool _touchedShare = false;
  bool _closed = false;
  String? _countError;
  double _shareGrams = 0;

  double? get _gramsPerPiece =>
      widget.piece == null ? null : widget.originalGrams / widget.piece!.count;

  @override
  void initState() {
    super.initState();
    _showGrams = widget.weighed;
    _weighed = widget.weighed;
    _grams = TextEditingController(text: formatPortionNumber(widget.currentGrams));
    final perPiece = _gramsPerPiece;
    final start = perPiece == null || perPiece <= 0
        ? 0.0
        : startingPieceCount(widget.currentGrams / perPiece);
    _count = TextEditingController(text: formatPortionNumber(start));
    _shareGrams = widget.currentGrams;
    if (widget.piece == null && widget.originalGrams > 0) {
      for (final entry in _shares) {
        final share = entry.$2 / entry.$3;
        if ((share * widget.originalGrams - widget.currentGrams).abs() <
            1e-6) {
          _shareGrams = share * widget.originalGrams;
          break;
        }
      }
    }
  }

  @override
  void dispose() {
    _count.dispose();
    _grams.dispose();
    super.dispose();
  }

  double? _parsedCount() {
    final value = parsePortionNumber(_count.text);
    if (!value.isFinite ||
        value < 0 ||
        value > 500 ||
        value * (_gramsPerPiece ?? 0) > 100000) {
      return null;
    }
    return value;
  }

  double? _gramsFieldValue() {
    final text = _grams.text.trim();
    if (text == formatPortionNumber(widget.currentGrams)) {
      return widget.currentGrams;
    }
    final value = parsePortionNumber(text);
    if (!value.isFinite || value < 0 || value > 100000) {
      return null;
    }
    return value;
  }

  double? _liveGrams() {
    if (_showGrams) return _gramsFieldValue();
    if (widget.piece != null) {
      // The opening count is rounded; the saved amount is not.
      if (!_touchedCount) return widget.currentGrams;
      final count = _parsedCount();
      final perPiece = _gramsPerPiece;
      if (count == null || perPiece == null) return null;
      return count * perPiece;
    }
    return _shareGrams;
  }

  void _setCount(double value) {
    final clamped = value < 0 ? 0.0 : (value > 500 ? 500.0 : value);
    setState(() {
      _touchedCount = true;
      _countError = null;
      _count.text = formatPortionNumber(clamped);
      _count.selection = TextSelection.collapsed(offset: _count.text.length);
    });
  }

  void _step(int direction) {
    final current = _parsedCount() ?? 0;
    final next = direction > 0
        ? current.floorToDouble() + 1
        : current.ceilToDouble() - 1;
    _setCount(next);
  }

  void _openGrams() {
    setState(() {
      _showGrams = true;
      _weighed = true;
    });
  }

  Future<void> _otherMeasures() async {
    final choice = await showDialog<PortionInput>(
        context: context,
        builder: (_) => PortionInputDialog(
            originalGrams: widget.originalGrams,
            recordId: widget.recordId,
            previous: widget.previousInput));
    if (choice == null || _closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop(
        PortionResult(grams: choice.grams, input: choice, weighed: false));
  }

  void _restore() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop(PortionResult(
        grams: widget.originalGrams, weighed: false, restore: true));
  }

  void _apply() {
    if (_closed) return;
    final piece = widget.piece;
    double? grams;
    PortionInput? input;
    // An untouched amount keeps its scale mark.
    var weighed = widget.weighed && !_touchedCount && !_touchedShare;
    if (_showGrams) {
      if (!(_formKey.currentState?.validate() ?? false)) {
        widget.onRejected?.call();
        FocusScope.of(context).unfocus();
        return;
      }
      grams = _gramsFieldValue();
      weighed = _weighed;
    } else if (piece != null && _touchedCount) {
      final count = _parsedCount();
      if (count == null) {
        setState(() => _countError = 'Enter a number up to 500.');
        widget.onRejected?.call();
        FocusScope.of(context).unfocus();
        return;
      }
      input = PortionInput(
          unit: 'pieces',
          amount: count,
          numerator: 1,
          denominator: 1,
          referenceAmount: piece.count.toDouble(),
          referenceGrams: widget.originalGrams,
          referenceSource: 'photo');
      // Not count x grams per piece: all pieces must give the exact estimate.
      grams = input.grams;
    } else if (_touchedShare) {
      final share = _shareGrams;
      for (final entry in _shares) {
        if ((entry.$2 / entry.$3 * widget.originalGrams - share).abs() <
            1e-9) {
          input = PortionInput(
              unit: 'batch',
              amount: 1,
              numerator: entry.$2,
              denominator: entry.$3,
              referenceAmount: 1,
              referenceGrams: widget.originalGrams,
              referenceSource: 'photo');
          break;
        }
      }
      grams = share;
    }
    grams ??= widget.currentGrams;
    _closed = true;
    Navigator.of(context).pop(PortionResult(
        grams: grams, input: input, weighed: weighed, restore: false));
  }

  Widget _roundButton(
      {required Key key,
      required IconData icon,
      required String tooltip,
      required VoidCallback onPressed}) {
    return SizedBox(
        width: 48,
        height: 48,
        child: IconButton.filledTonal(
            key: key,
            tooltip: tooltip,
            onPressed: onPressed,
            padding: EdgeInsets.zero,
            icon: Icon(icon),
            style: IconButton.styleFrom(
                shape: const CircleBorder(),
                minimumSize: const Size(48, 48),
                maximumSize: const Size(48, 48),
                padding: EdgeInsets.zero)));
  }

  List<Widget> _pieceControls(BuildContext context, ComponentPiece piece) {
    final theme = Theme.of(context);
    final count = _parsedCount();
    final half = piece.count / 2;
    final choices = <(String, double)>[
      ('None', 0),
      ('Half', half),
      ('All', piece.count.toDouble()),
    ];
    return [
      Text('How many ${piece.many}?', style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      Row(children: [
        _roundButton(
            key: const ValueKey('portion-minus'),
            icon: Icons.remove,
            tooltip: 'One ${piece.one} less',
            onPressed: () => _step(-1)),
        const SizedBox(width: 8),
        Expanded(
            child: TextFormField(
                key: const ValueKey('portion-count'),
                controller: _count,
                textAlign: TextAlign.center,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
                ],
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
                decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 4)),
                onChanged: (_) => setState(() {
                      _touchedCount = true;
                      _countError = null;
                    }))),
        const SizedBox(width: 8),
        _roundButton(
            key: const ValueKey('portion-plus'),
            icon: Icons.add,
            tooltip: 'One ${piece.one} more',
            onPressed: () => _step(1)),
      ]),
      if (_countError != null)
        Text(_countError!,
            style: TextStyle(color: theme.colorScheme.error, fontSize: 12)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final entry in choices)
          ChoiceChip(
              label: Text(entry.$1),
              selected:
                  count != null && (count - entry.$2).abs() < 1e-9,
              onSelected: (_) => _setCount(entry.$2)),
      ]),
    ];
  }

  List<Widget> _shareControls(BuildContext context) {
    final theme = Theme.of(context);
    return [
      Text('How much of it?', style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final entry in _shares)
          ChoiceChip(
              label: Text(entry.$1),
              selected: (entry.$2 /
                          entry.$3 *
                          widget.originalGrams -
                      _shareGrams)
                  .abs() <
                  1e-6,
              onSelected: (_) => setState(() {
                    _touchedShare = true;
                    _shareGrams =
                        entry.$2 / entry.$3 * widget.originalGrams;
                  })),
      ]),
    ];
  }

  List<Widget> _gramsControls(BuildContext context) {
    return [
      TextFormField(
          key: const ValueKey('portion-grams'),
          controller: _grams,
          onChanged: (_) => setState(() {}),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
              labelText: 'Portion (g)', errorMaxLines: 3),
          validator: (text) {
            final n = parsePortionNumber(text ?? '');
            return !n.isFinite || n < 0 || n > 100000
                ? 'Enter a finite weight from 0 to 100000 g'
                : null;
          }),
      CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Weighed on a scale'),
          value: _weighed,
          onChanged: (value) => setState(() => _weighed = value ?? false)),
      Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
              key: const ValueKey('portion-other-measures'),
              onPressed: _otherMeasures,
              child: const Text('Other measures'))),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final piece = widget.piece;
    final grams = _liveGrams();
    final kcal = grams == null ? null : widget.kcalAt(grams);
    final liveLine = grams == null
        ? 'Enter a number'
        : '${formatPortionNumber(grams)} g · ${kcal == null ? '—' : '${kcal.round()} kcal'}';
    final perPiece = _gramsPerPiece;
    final List<Widget> modeControls = _showGrams
        ? const <Widget>[]
        : (piece != null
            ? _pieceControls(context, piece)
            : _shareControls(context));
    final Widget gramsSection = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _gramsControls(context));
    final Widget animatedGrams = MediaQuery.disableAnimationsOf(context)
        ? (_showGrams ? gramsSection : const SizedBox.shrink())
        : AnimatedSize(
            key: const ValueKey('portion-grams-size'),
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _showGrams
                ? gramsSection
                : const SizedBox(width: double.infinity));
    return AlertDialog(
        scrollable: true,
        title: Text(widget.foodName),
        content: Form(
            key: _formKey,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      piece == null
                          ? '${formatPortionNumber(widget.originalGrams)} g in the photo'
                          : 'About ${piece.count} ${piece.count == 1 ? piece.one : piece.many} in the photo',
                      key: const ValueKey('portion-photo-amount')),
                  if (widget.foodReplaced)
                    Text(
                        'Original prediction: ${widget.originalPrediction}. Current food uses your selected nutrient record.'),
                  if (widget.hasManualNutritionOverride)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                            'Changing this portion replaces manual totals with a calculation from the listed foods.')),
                  const SizedBox(height: 12),
                  ...modeControls,
                  animatedGrams,
                  const SizedBox(height: 8),
                  Text(liveLine,
                      key: const ValueKey('portion-live'),
                      style: theme.textTheme.titleMedium),
                  if (piece != null && perPiece != null)
                    Text(
                        'about ${perPiece < 10 ? formatPortionNumber((perPiece * 10).round() / 10) : perPiece.round()} g per ${piece.one}',
                        key: const ValueKey('portion-per-piece'),
                        style: theme.textTheme.bodySmall),
                  const SizedBox(height: 8),
                  if (_showGrams)
                    Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                            key: const ValueKey('portion-switch-mode'),
                            onPressed: () =>
                                setState(() => _showGrams = false),
                            child: Text(piece == null
                                ? 'Use a share instead'
                                : 'Count ${piece.many} instead')))
                  else
                    Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                            key: const ValueKey('portion-weigh'),
                            onPressed: _openGrams,
                            child: const Text('Weighed it? Enter grams'))),
                  Tooltip(
                      message: 'Restore photo estimate',
                      child: TextButton.icon(
                          key: const ValueKey('portion-restore'),
                          onPressed: _restore,
                          icon: const Icon(Icons.restore, size: 18),
                          label: const Text('Use original'))),
                ])),
        actions: [
          TextButton(
              onPressed: () {
                if (_closed) return;
                _closed = true;
                Navigator.of(context).pop();
              },
              child: const Text('Cancel')),
          FilledButton(
              onPressed: _apply, child: const Text('Apply portion')),
        ]);
  }
}

