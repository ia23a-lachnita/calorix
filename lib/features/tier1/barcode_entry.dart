import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'barcode_scanner.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';
import 'off_lookup.dart';
import 'motion.dart';

/// Enter a product identifier, confirm its label, and save a local serving.
class BarcodeEntry extends StatefulWidget {
  const BarcodeEntry(
      {super.key,
      required this.store,
      required this.now,
      this.meal,
      this.lookup,
      this.scan});
  final Tier1MealStore store;
  final DateTime Function() now;
  final Tier1Meal? meal;
  final OffLookup? lookup;
  final Future<String?> Function()? scan;
  @override
  State<BarcodeEntry> createState() => _BarcodeEntryState();
}

class _BarcodeEntryState extends State<BarcodeEntry> {
  final code = TextEditingController();
  final amount = TextEditingController();
  BarcodeProduct? product;
  String? message;
  bool busy = false;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    final saved = widget.meal?.metadata['barcodeLabel'];
    if (saved is Map) {
      try {
        product = BarcodeProduct.fromJson(saved['product']);
        final selected = BarcodeQuantity.fromJson(saved['quantity']);
        product!.scale(selected);
        code.text = product!.gtin.digits;
        amount.text = selected.amount.toString();
      } catch (_) {
        message = 'Saved label could not be opened.';
      }
    }
  }

  @override
  void dispose() {
    code.dispose();
    amount.dispose();
    super.dispose();
  }

  String unit(BarcodeUnit value) => value == BarcodeUnit.g ? 'g' : 'mL';
  String fmt(double value) => value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
  BarcodeQuantity? get quantity {
    final value = double.tryParse(amount.text.trim().replaceAll(',', '.'));
    if (value == null || product == null) return null;
    final q =
        BarcodeQuantity(amount: value, unit: product!.basis.quantity.unit);
    try {
      product!.scale(q);
      return q;
    } catch (_) {
      return null;
    }
  }

  Future<void> scan() async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final result = await (widget.scan ?? scanRetailBarcode)();
      if (!mounted || result == null) return;
      code.text = result;
      setState(() => busy = false);
      await lookup();
    } catch (_) {
      if (mounted) {
        setState(
            () => message = 'Scanner unavailable. Enter the barcode below.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> lookup() async {
    if (busy) return;
    Gtin gtin;
    try {
      gtin = Gtin.parse(code.text.trim());
    } catch (_) {
      setState(() {
        product = null;
        message = 'Enter a valid barcode number.';
      });
      return;
    }
    setState(() {
      busy = true;
      message = null;
      product = null;
    });
    OffLookupResult result;
    try {
      result = await (widget.lookup ?? OffLookup()).lookup(gtin);
    } catch (_) {
      // A lookup that throws must not leave the page stuck on busy.
      result = const OffLookupResult(OffLookupStatus.unavailable);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      product = result.product;
      if (product != null) {
        // A small pack is usually eaten whole; otherwise the label's
        // serving, when it is a real portion (Open Food Facts lists a 2.35 g
        // "serving" for a 23.5 g pack of rice cakes).
        final unit = product!.basis.quantity.unit;
        final pack = product!.productQuantity;
        final serving = product!.servingQuantity;
        final amountGuess =
            pack != null && pack.unit == unit && pack.amount <= 150
                ? pack.amount
                : serving != null && serving.unit == unit && serving.amount >= 5
                    ? serving.amount
                    : null;
        amount.text = amountGuess == null ? '' : fmt(amountGuess);
      } else {
        message = switch (result.status) {
          OffLookupStatus.notFound =>
            'Product not found. Check the number or use manual entry.',
          OffLookupStatus.unavailable =>
            'Could not look up this product. Check your connection and try again.',
          _ =>
            'This product has no usable nutrition label. Use manual entry instead.',
        };
      }
    });
  }

  Future<void> save() async {
    final q = quantity, p = product;
    if (q == null || p == null || busy) {
      setState(() => message = 'Enter a valid serving amount.');
      return;
    }
    setState(() {
      busy = true;
      saving = true;
      message = null;
    });
    try {
      final old = widget.meal;
      final base = old ??
          Tier1Meal(
              id: const Uuid().v4(), capturedAt: widget.now(), name: p.name);
      final updated = base.withBarcodeLabel(p, q);
      if (old == null) {
        await widget.store.save(updated);
      } else if (!await widget.store.replaceIfRevision(updated, old.revision)) {
        if (mounted) {
          setState(
              () => message = 'Meal changed. Reopen it to edit the serving.');
        }
        return;
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(
            () => message = 'Could not save. Existing history was preserved.');
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          saving = false;
        });
      }
    }
  }

  // Whole kcal and one decimal for grams: label figures are not more precise.
  String grams(double value) =>
      value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  String nutrition(Tier1Nutrients n) =>
      "${n.kcal.round()} kcal${n.proteinG == null ? '' : ' · ${grams(n.proteinG!)} g protein'}${n.carbsG == null ? '' : ' · ${grams(n.carbsG!)} g carbs'}${n.fatG == null ? '' : ' · ${grams(n.fatG!)} g fat'}";

  @override
  Widget build(BuildContext context) {
    final p = product, q = quantity;
    final total = p != null && q != null ? p.scale(q) : null;
    final basis = p?.basis;
    return Scaffold(
      appBar:
          AppBar(title: Text(widget.meal == null ? 'Barcode' : 'Edit serving')),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
        if (widget.meal == null) ...[
          const Text(
              'Scan a barcode or enter its number. The number is sent to Open Food Facts to find the label.'),
          const SizedBox(height: 12),
          OutlinedButton.icon(
              onPressed: busy ? null : scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan barcode')),
          TextField(
              controller: code,
              enabled: !busy,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Barcode number'),
              onChanged: (_) => setState(() {
                    product = null;
                    message = null;
                  })),
          const SizedBox(height: 12),
          FilledButton(
              onPressed: busy ? null : lookup,
              child: Text(busy && !saving ? 'Looking up…' : 'Find product')),
        ],
        AnimatedSwitcher(
          duration: Motion.of(context, Motion.medium),
          child: message == null
              ? const SizedBox.shrink(key: ValueKey('no-message'))
              : Column(key: ValueKey(message), children: [
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(message!,
                          key: const ValueKey('barcode-message'))),
                  if (widget.meal == null && product == null)
                    TextButton(
                        onPressed: busy
                            ? null
                            : () => Navigator.pop(context, 'manual'),
                        child: const Text('Add manually')),
                ]),
        ),
        if (p != null && basis != null) ...[
          const SizedBox(height: 24),
          // Open Food Facts names often carry the barcode itself: not shown.
          Text(p.name.replaceAll(RegExp(r'\s*\b\d{8,14}\b\s*'), ' ').trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('Open Food Facts · ${p.gtin.digits}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          Text(
              'Label per ${fmt(basis.quantity.amount)} ${unit(basis.quantity.unit)}'),
          Text(nutrition(basis.nutrients)),
          const SizedBox(height: 16),
          TextField(
              key: const ValueKey('barcode-serving'),
              controller: amount,
              enabled: !busy,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                  labelText: 'Serving (${unit(basis.quantity.unit)})'),
              onChanged: (_) => setState(() {})),
          const SizedBox(height: 12),
          Text(
              total == null
                  ? 'Enter a serving to see its nutrition.'
                  : nutrition(total),
              key: const ValueKey('barcode-total')),
          const SizedBox(height: 20),
          FilledButton(
              onPressed: busy ? null : save,
              child: Text(saving ? 'Saving…' : 'Save meal')),
        ]
      ])),
    );
  }
}
