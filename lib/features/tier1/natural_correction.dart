import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'analysis_failure.dart' show validEstimateReference;
import 'local_meal.dart';
import 'local_meal_store.dart';

/// Only the instruction and the displayed component names and weights leave the phone.
abstract class Tier1CorrectionService {
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input);
}

class FirebaseTier1CorrectionService implements Tier1CorrectionService {
  FirebaseTier1CorrectionService(this.initialize);
  final Future<void> Function() initialize;
  @override
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input) async {
    await initialize();
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
    final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('proposeTier1Correction',
            options: HttpsCallableOptions(timeout: const Duration(seconds: 45)))
        .call(input);
    return Map<String, dynamic>.from(result.data as Map);
  }
}

String correctionFailureMessage(Object error) {
  var message =
      'Could not prepare a correction. Try again or edit the portions manually.';
  if (error is FirebaseFunctionsException) {
    if (error.code == 'resource-exhausted') {
      message = 'Too many correction requests. Please try again later.';
    }
    final details = error.details;
    final reference = details is Map ? details['reference'] : null;
    if (validEstimateReference(reference)) {
      message += '\nSupport reference $reference';
    }
  }
  return message;
}

class Tier1CorrectionScreen extends StatefulWidget {
  const Tier1CorrectionScreen(
      {super.key,
      required this.meal,
      required this.store,
      required this.service,
      required this.now});
  final Tier1Meal meal;
  final Tier1MealStore store;
  final Tier1CorrectionService service;
  final DateTime Function() now;
  @override
  State<Tier1CorrectionScreen> createState() => _Tier1CorrectionScreenState();
}

class _Tier1CorrectionScreenState extends State<Tier1CorrectionScreen> {
  final instruction = TextEditingController();
  late Tier1Meal current = widget.meal;
  Tier1Meal? preview, undo;
  String? message;

  /// Weights the service assumed, such as "10 slices at about 7 g each".
  String note = '';
  bool busy = false, writing = false;

  @override
  void dispose() {
    instruction.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> components(Tier1Meal meal) {
    final count = (meal.analysis!['components'] as List).length;
    if (count == 0 || count > 20) throw const FormatException();
    return List.generate(count, (i) {
      final name = meal.componentName(i).trim(), grams = meal.componentMassG(i);
      if (name.isEmpty ||
          name.length > 160 ||
          !grams.isFinite ||
          grams < 0 ||
          grams > 100000) {
        throw const FormatException();
      }
      return {'index': i, 'name': name, 'grams': grams};
    });
  }

  Future<void> send() async {
    final text = instruction.text.trim();
    if (busy) return;
    if (text.isEmpty || text.length > 500) {
      setState(() => message = 'Enter a correction of up to 500 characters.');
      return;
    }
    setState(() {
      busy = true;
      preview = null;
      message = null;
    });
    try {
      final original = current;
      final items = components(original);
      final result = await widget.service.propose({
        'consent': 'tier1-correction-v1',
        'instruction': text,
        'components': items,
        'explain': true
      });
      if (!mounted) return;
      final assumed = result['note'] ?? '';
      if (result.keys.any((key) => key != 'changes' && key != 'note') ||
          result['changes'] is! List ||
          assumed is! String ||
          assumed.length > 200) {
        throw const FormatException();
      }
      final changes = result['changes'] as List;
      if (changes.length > items.length) throw const FormatException();
      var candidate = original;
      final seen = <int>{};
      for (final value in changes) {
        if (value is! Map ||
            value.length != 2 ||
            !value.containsKey('index') ||
            !value.containsKey('grams')) {
          throw const FormatException();
        }
        final index = value['index'], grams = value['grams'];
        if (index is! int ||
            index < 0 ||
            index >= items.length ||
            !seen.add(index) ||
            grams is! num ||
            !grams.isFinite ||
            grams < 0 ||
            grams > 100000) {
          throw const FormatException();
        }
        if (grams.toDouble() != original.componentMassG(index)) {
          candidate = candidate.correctPortion(index, grams.toDouble(),
              at: widget.now());
        }
      }
      setState(() {
        if (identical(candidate, original)) {
          message =
              'Nothing to change yet. Say how much you ate, for example "10 slices", "half" or "120 g".';
        } else {
          note = assumed.trim();
          preview = candidate;
        }
      });
    } catch (error) {
      if (mounted) setState(() => message = correctionFailureMessage(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> write({required bool restore}) async {
    if (busy) return;
    final desired = restore ? undo : preview;
    if (desired == null) return;
    final previous = current;
    setState(() {
      busy = true;
      writing = true;
      message = null;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (!await widget.store.replaceIfRevision(desired, previous.revision)) {
        if (mounted) {
          setState(() {
            preview = null;
            undo = null;
            message = 'Meal changed. Reopen it to review the latest values.';
          });
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        current = desired.withRevision(previous.revision + 1);
        preview = null;
        undo = restore ? null : previous;
        message = restore ? 'Correction undone.' : 'Correction saved.';
      });
    } catch (_) {
      if (mounted) {
        setState(() => message =
            'Could not save the correction. Reopen the meal to check its values.');
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          writing = false;
        });
      }
    }
  }

  String fmt(double n) => n
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
  @override
  Widget build(BuildContext context) {
    final candidate = preview;
    return PopScope<Object?>(
        canPop: !writing,
        child: Scaffold(
          appBar: AppBar(title: const Text('Describe a correction')),
          body: SafeArea(
              child: ListView(padding: const EdgeInsets.all(20), children: [
            const Text(
                'Sending shares your correction and the displayed food names and amounts for this meal. No photo is sent.'),
            const SizedBox(height: 12),
            TextField(
                key: const ValueKey('correction-instruction'),
                controller: instruction,
                onChanged: (_) {
                  if (preview != null) setState(() => preview = null);
                },
                enabled: !busy,
                maxLength: 500,
                maxLines: 3,
                decoration: const InputDecoration(
                    labelText: 'What would you like to change?')),
            FilledButton(
                onPressed: busy ? null : send,
                child:
                    Text(busy && !writing ? 'Preparing…' : 'Send correction')),
            if (message != null)
              Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(message!)),
            AnimatedSize(
                duration: const Duration(milliseconds: 200),
                child: candidate == null
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                            const SizedBox(height: 16),
                            Text('Review suggested changes',
                                style: Theme.of(context).textTheme.titleLarge),
                            for (var i = 0; i < components(current).length; i++)
                              Text(
                                  '${current.componentName(i)}: ${fmt(current.componentMassG(i))} g → ${fmt(candidate.componentMassG(i))} g'),
                            if (note.isNotEmpty) Text('Assumed: $note'),
                            const SizedBox(height: 8),
                            Text(
                                'Total: ${fmt(current.served!.kcal)} → ${fmt(candidate.served!.kcal)} kcal'),
                            const Text(
                                'Applying recalculates the total and clears the eaten mark.'),
                            if (current.hasManualNutritionOverride)
                              const Text(
                                  'Manual totals will be replaced by the listed foods.'),
                            FilledButton(
                                onPressed:
                                    busy ? null : () => write(restore: false),
                                child: const Text('Apply correction')),
                            TextButton(
                                onPressed: busy
                                    ? null
                                    : () => setState(() => preview = null),
                                child: const Text('Cancel')),
                          ])),
            if (undo != null)
              OutlinedButton(
                  onPressed: busy ? null : () => write(restore: true),
                  child: const Text('Undo correction')),
          ])),
        ));
  }
}
