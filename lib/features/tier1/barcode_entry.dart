import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'barcode_scanner.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';
import 'off_lookup.dart';
import 'product_lookup.dart';
import 'motion.dart';

/// Enter a product identifier, confirm its label, and save a local serving.
class BarcodeEntry extends StatefulWidget {
  const BarcodeEntry(
      {super.key,
      required this.store,
      required this.now,
      this.meal,
      this.lookup,
      this.scan,
      this.initialCode,
      this.initialChoice});
  final Tier1MealStore store;
  final DateTime Function() now;
  final Tier1Meal? meal;
  final ProductLookup? lookup;
  final Future<String?> Function()? scan;

  /// A code found elsewhere (a meal photo's barcode): looked up at once, and
  /// its label saved onto [meal].
  final String? initialCode;

  /// A shop product chosen elsewhere (Add food): its label is fetched through
  /// [pick] at once, so only the serving remains to enter.
  final ProductChoice? initialChoice;
  @override
  State<BarcodeEntry> createState() => _BarcodeEntryState();
}

class _BarcodeEntryState extends State<BarcodeEntry> {
  final code = TextEditingController();
  final amount = TextEditingController();
  BarcodeProduct? product;
  List<ProductChoice> choices = const [];
  late final ProductLookup _lookup = widget.lookup ?? StandardProductLookup();
  String? message;
  bool busy = false;
  bool unreachable = false;
  bool saving = false;

  /// The last lookup was by name: its choices are search results.
  bool named = false;
  bool get _names => _lookup.searchesNames;

  /// Looking a code up, not editing a saved label's serving.
  bool get _entry =>
      widget.meal == null ||
      widget.initialCode != null ||
      widget.initialChoice != null;

  @override
  void initState() {
    super.initState();
    if (widget.initialChoice != null) {
      final choice = widget.initialChoice!;
      code.text = choice.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) pick(choice);
      });
      return;
    }
    if (widget.initialCode != null) {
      code.text = widget.initialCode!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) lookup();
      });
      return;
    }
    final saved = widget.meal?.metadata['barcodeLabel'];
    if (saved is Map) {
      try {
        product = BarcodeProduct.fromJson(saved['product']);
        final selected = BarcodeQuantity.fromJson(saved['quantity']);
        product!.scale(selected);
        code.text = product!.code;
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
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => message = error.code == 'scanner_module_unavailable'
            ? 'Scanner is not ready. Check your connection and try Scan barcode again, or enter the number below.'
            : 'Scanner unavailable. Enter the barcode below.');
      }
    } catch (_) {
      if (mounted) {
        setState(
            () => message = 'Scanner unavailable. Enter the barcode below.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> lookup() {
    final text = code.text.trim();
    final digits = productCode(text);
    named = digits == null && _names && text.length >= 2;
    return _show(() => digits != null
        ? _lookup.find(digits)
        : named
            ? _lookup.search(text)
            : Future.value(
                const ProductLookupResult(ProductLookupStatus.invalid)));
  }

  /// A product picked by name is saved under its article number.
  Future<void> pick(ProductChoice choice) =>
      _show(() => _lookup.choose(productCode(code.text) ?? choice.id, choice),
          back: choices);

  /// [back]: the choices to offer again when the picked one has no label.
  Future<void> _show(Future<ProductLookupResult> Function() run,
      {List<ProductChoice> back = const []}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
      product = null;
    });
    ProductLookupResult result;
    try {
      result = await run();
    } catch (_) {
      // A lookup that throws must not leave the page stuck on busy.
      result = const ProductLookupResult(ProductLookupStatus.unavailable);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      product = result.product;
      unreachable = result.status == ProductLookupStatus.unavailable;
      choices = result.product == null && result.choices.isEmpty
          ? back
          : result.choices;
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
          ProductLookupStatus.several =>
            named ? 'Pick the product.' : 'Several products have this number.',
          _
              when back.isNotEmpty &&
                  result.status != ProductLookupStatus.unavailable =>
            'That product has no nutrition label. Pick another.',
          ProductLookupStatus.invalid => _names
              ? 'Enter a barcode, an article number or a product name.'
              : 'Enter a valid barcode number.',
          ProductLookupStatus.notFound => named
              ? 'No Migros or Coop product found. Try other words or use manual entry.'
              : 'Product not found. Check the number or use manual entry.',
          ProductLookupStatus.unavailable =>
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
    var popped = false;
    try {
      // Let the back guard take effect before beginning the local write.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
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
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        popped = true;
        Navigator.pop(context, true);
      }
    } catch (_) {
      if (mounted) {
        setState(
            () => message = 'Could not save. Existing history was preserved.');
      }
    } finally {
      if (mounted && !popped) {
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
    final pack = p?.productQuantity;
    return PopScope<Object?>(
      canPop: !saving,
      child: Scaffold(
      appBar: AppBar(title: Text(_entry ? 'Add product' : 'Edit serving')),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
        // A product chosen in Add food needs no lookup, only its amount.
        if (widget.initialChoice != null) ...[
          if (busy && !saving) const Center(child: CircularProgressIndicator())
        ] else if (_entry) ...[
          if (p == null) ...[
            Text(_names
                ? 'Scan a barcode, or enter it, a Migros or Coop article number or a product name. What you enter is sent to Swiss Shopping, a barcode also to Open Food Facts; pictures load from the shops.'
                : 'Scan a barcode or enter its number. The number is sent to Open Food Facts to find the label.'),
            const SizedBox(height: 12),
          ],
          OutlinedButton.icon(
              onPressed: busy ? null : scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan barcode')),
          TextField(
              controller: code,
              enabled: !busy,
              keyboardType: _names ? TextInputType.text : TextInputType.number,
              textInputAction: TextInputAction.search,
              inputFormatters:
                  _names ? null : [FilteringTextInputFormatter.digitsOnly],
              onSubmitted: (_) => lookup(),
              decoration: InputDecoration(
                  labelText: _names
                      ? 'Barcode, article number or name'
                      : 'Barcode number'),
              onChanged: (_) => setState(() {
                    product = null;
                    choices = const [];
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
                  for (final c in choices)
                    ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: ProductPicture(url: c.imageUrl, size: 48),
                        title: Text(c.name),
                        subtitle: Text(
                            c.size == null ? c.shop : '${c.shop} · ${c.size}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: busy ? null : () => pick(c)),
                  if (widget.initialChoice != null &&
                      product == null &&
                      unreachable)
                    TextButton(
                        onPressed:
                            busy ? null : () => pick(widget.initialChoice!),
                        child: const Text('Try again')),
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
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ProductPicture(url: p.imageUrl, size: 80),
            const SizedBox(width: 16),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(p.displayName,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text('${p.shop ?? p.source} · ${p.code}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                ])),
          ]),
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
          if (pack != null && pack.unit == basis.quantity.unit) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (label, part) in [
                ('Whole pack', pack.amount),
                ('Half pack', pack.amount / 2)
              ])
                ChoiceChip(
                    label: Text('$label · ${fmt(part)} ${unit(pack.unit)}'),
                    selected: q != null && fmt(q.amount) == fmt(part),
                    onSelected: busy
                        ? null
                        : (_) => setState(() => amount.text = fmt(part))),
            ]),
          ],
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
    ));
  }
}

/// A product's packshot, on white as the shops show them; a pack icon when
/// there is none or it will not load (offline, a moved picture).
class ProductPicture extends StatelessWidget {
  const ProductPicture(
      {super.key, required this.url, required this.size, this.radius});
  final String? url;
  final double size;
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final none = ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.inventory_2_outlined,
            size: size * 0.45, color: scheme.onSurfaceVariant));
    final address = url;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius ?? size / 6),
      child: SizedBox.square(
        dimension: size,
        child: address == null
            ? none
            : ColoredBox(
                color: Colors.white,
                child: Image.network(address,
                    fit: BoxFit.contain,
                    cacheWidth:
                        (size * MediaQuery.devicePixelRatioOf(context)).round(),
                    semanticLabel: 'Product picture',
                    errorBuilder: (_, __, ___) => none,
                    frameBuilder: (_, child, frame, sync) => sync
                        ? child
                        : AnimatedOpacity(
                            opacity: frame == null ? 0 : 1,
                            duration: Motion.of(context, Motion.medium),
                            child: child)),
              ),
      ),
    );
  }
}
