import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../shared/services/camera_service.dart';
import 'analysis_failure.dart' show AnalysisFailure, EstimateFailure, validEstimateReference;
import 'extra_photo_camera.dart';
import 'local_meal.dart';
import 'local_meal_store.dart';
import 'meal_enrichment.dart';
import 'tier1_cloud.dart';

/// Only the instruction and the displayed component names and weights leave the phone.
abstract class Tier1CorrectionService {
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input);

  Future<Map<String, dynamic>> proposeWithPhotos(Map<String, dynamic> input) =>
      throw UnsupportedError('Photo correction is not supported by this service.');
}

class FirebaseTier1CorrectionService implements Tier1CorrectionService {
  FirebaseTier1CorrectionService(this.initialize);
  final Future<void> Function() initialize;

  Future<Map<String, dynamic>> _call(
      Map<String, dynamic> input, Duration timeout) async {
    await initialize();
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
    final result = await FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('proposeTier1Correction',
            options: HttpsCallableOptions(timeout: timeout))
        .call(input);
    return Map<String, dynamic>.from(result.data as Map);
  }

  @override
  Future<Map<String, dynamic>> propose(Map<String, dynamic> input) =>
      _call(input, const Duration(seconds: 45));

  @override
  Future<Map<String, dynamic>> proposeWithPhotos(Map<String, dynamic> input) =>
      _call(input, const Duration(seconds: 60));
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

class _SelectedPhoto {
  const _SelectedPhoto(this.bytes);
  final Uint8List bytes;
}

class Tier1CorrectionScreen extends StatefulWidget {
  const Tier1CorrectionScreen(
      {super.key,
      required this.meal,
      required this.store,
      required this.service,
      required this.now,
      this.camera,
      this.maySendPhotos});
  final Tier1Meal meal;
  final Tier1MealStore store;
  final Tier1CorrectionService service;
  final DateTime Function() now;
  final CameraService? camera;
  final Future<bool> Function()? maySendPhotos;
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
  bool busy = false, writing = false, _picking = false;
  final List<_SelectedPhoto> _photos = [];
  int _inputEpoch = 0;
  bool _previewLegacy = false;
  List<MealChange> _previewChanges = const [];
  List<Uint8List> _previewPhotoBytes = const [];
  List<String> _undoPhotos = const [];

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

  /// Adds the weight of one piece, so "two slices" uses this meal's own slice.
  String _nameWithPiece(Tier1Meal meal, int index, String name) {
    final piece = meal.componentPiece(index);
    final grams = meal.componentPieceGrams(index);
    if (piece == null || grams == null) return name;
    final text = '$name, 1 ${piece.one} = ${fmt(grams)} g';
    return text.length <= 160 ? text : name;
  }

  void _changed() {
    _inputEpoch++;
    preview = null;
    _previewChanges = const [];
    _previewPhotoBytes = const [];
    _previewLegacy = false;
  }

  void _cancelPreview() => setState(() {
        preview = null;
        _previewChanges = const [];
        _previewPhotoBytes = const [];
        _previewLegacy = false;
      });

  Future<void> _addPhotoBytes(Uint8List bytes) async {
    if (_photos.length >= extraPhotoLimit) return;
    setState(() {
      _changed();
      _photos.add(_SelectedPhoto(bytes));
      message = null;
    });
  }

  void _removePhoto(int index) {
    if (busy) return;
    setState(() {
      _changed();
      _photos.removeAt(index);
    });
  }

  /// One photo at a time; nothing else can start until it is added.
  Future<void> _pick(Future<void> Function() add) async {
    if (busy || _picking || _photos.length >= extraPhotoLimit) return;
    setState(() => _picking = true);
    try {
      await add();
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _takePhoto() async {
    final camera = widget.camera;
    if (camera == null) {
      setState(() => message = 'Camera unavailable.');
      return;
    }
    final file = await Navigator.of(context).push<XFile>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ExtraPhotoCameraPage(camera: camera)));
    if (file == null || !mounted) return;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length < 2 || bytes[0] != 255 || bytes[1] != 216) {
        throw const FormatException('JPEG capture required');
      }
      if (!mounted) return;
      await _addPhotoBytes(bytes);
    } catch (_) {
      if (mounted) {
        setState(() => message = 'Could not use this photo. Try another one.');
      }
    } finally {
      try {
        final captured = File(file.path);
        if (await captured.exists()) await captured.delete();
      } catch (_) {
        // The capture is already in memory; cleanup must not fail the step.
      }
    }
  }

  Future<void> _choosePhoto() async {
    final camera = widget.camera;
    if (camera == null) {
      setState(() => message = 'Camera unavailable.');
      return;
    }
    try {
      final photo =
          await pickExtraPhotoFromGallery(camera: camera, store: widget.store);
      if (photo == null || !mounted) return;
      await _addPhotoBytes(photo.bytes);
    } catch (_) {
      if (mounted) {
        setState(() => message = 'Could not use this photo. Try another one.');
      }
    }
  }

  Future<Uint8List> _compressBytes(Uint8List bytes) async {
    final directory = await Directory.systemTemp.createTemp('calorix-extra-');
    final file = File('${directory.path}/photo.jpg');
    try {
      await file.writeAsBytes(bytes, flush: true);
      final result =
          await compressedPhotoWithin(file.path, extraPhotoByteLimit);
      if (result == null) throw const AnalysisFailure(EstimateFailure.photo);
      return result;
    } finally {
      try {
        await directory.delete(recursive: true);
      } catch (_) {
        // A leftover temp file must not hide the real result.
      }
    }
  }

  bool _changesSomething(Tier1Meal meal, MealChange change) {
    final index = change.index;
    if (index == null) return true;
    if (change.nutrients != null) return true;
    if (!meal.canCorrectPortions) {
      return index != 0 || change.grams != knownMealGrams(meal);
    }
    if (index >= (meal.analysis!['components'] as List).length) return true;
    return change.grams != meal.componentMassG(index) ||
        (change.weighed && !meal.isWeighedComponent(index));
  }

  Future<void> send() async {
    if (busy || _picking) return;
    final text = instruction.text.trim();
    if (text.length > 500) {
      setState(() => message = 'Enter a correction of up to 500 characters.');
      return;
    }
    if (_photos.isEmpty && text.isEmpty) {
      setState(() => message = 'Enter a correction of up to 500 characters.');
      return;
    }
    final original = current;
    final legacy = _photos.isEmpty && original.canCorrectPortions;
    final epoch = _inputEpoch;
    setState(() {
      busy = true;
      preview = null;
      _previewChanges = const [];
      _previewPhotoBytes = const [];
      _previewLegacy = legacy;
      message = null;
    });
    try {
      if (legacy) {
        final items = components(original);
        for (final item in items) {
          item['name'] = _nameWithPiece(
              original, item['index'] as int, item['name'] as String);
        }
        final result = await widget.service.propose({
          'consent': 'tier1-correction-v1',
          'instruction': text,
          'components': items,
          'explain': true
        });
        if (!mounted || epoch != _inputEpoch) return;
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
            _previewLegacy = true;
            _previewChanges = const [];
            _previewPhotoBytes = const [];
          }
        });
        return;
      }

      if (_photos.isNotEmpty) {
        final maySend = widget.maySendPhotos;
        final allowed = maySend != null && await maySend();
        if (!mounted || epoch != _inputEpoch) return;
        if (!allowed) {
          setState(() => message = 'Nothing was sent.');
          return;
        }
      }
      final compressed = <Uint8List>[];
      for (final photo in _photos) {
        compressed.add(await _compressBytes(photo.bytes));
        if (!mounted || epoch != _inputEpoch) return;
      }
      final encodedPhotos = [for (final bytes in compressed) base64Encode(bytes)];
      String? mealPhoto;
      final mealPhotoPath = original.photoPath;
      if (_photos.isNotEmpty && mealPhotoPath != null) {
        if (await File(mealPhotoPath).exists()) {
          final bytes =
              await compressedPhotoWithin(mealPhotoPath, extraPhotoByteLimit);
          if (bytes == null) throw const AnalysisFailure(EstimateFailure.photo);
          mealPhoto = base64Encode(bytes);
        }
      }
      if (!mounted || epoch != _inputEpoch) return;
      final request = buildPhotoCorrectionRequest(original,
          instruction: text, photos: encodedPhotos, mealPhoto: mealPhoto);
      final result = await widget.service.proposeWithPhotos(request);
      if (!mounted || epoch != _inputEpoch) return;
      final correction = MealCorrection.fromJson(result);
      final effective = correction.changes
          .where((change) => _changesSomething(original, change))
          .toList();
      final assumed = correction.note.trim();
      if (effective.isEmpty) {
        setState(() {
          note = assumed;
          message = assumed.isNotEmpty
              ? assumed
              : 'Nothing to change from this. Try a closer photo or say what it shows.';
        });
        return;
      }
      final candidate = original.enrich(effective, at: widget.now());
      setState(() {
        note = assumed;
        preview = candidate;
        _previewLegacy = false;
        _previewChanges = effective;
        _previewPhotoBytes = compressed;
      });
    } catch (error) {
      if (mounted && epoch == _inputEpoch) {
        setState(() => message = correctionFailureMessage(error));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> write({required bool restore}) async {
    if (busy || _picking) return;
    final desiredPreview = restore ? undo : preview;
    if (desiredPreview == null) return;
    final previous = current, legacy = _previewLegacy;
    setState(() {
      busy = true;
      writing = true;
      message = null;
    });
    final retained = <String>[];
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      late final Tier1Meal desired;
      if (restore) {
        desired = desiredPreview;
      } else if (_previewLegacy || _previewPhotoBytes.isEmpty) {
        desired = desiredPreview;
      } else {
        for (final bytes in _previewPhotoBytes) {
          retained.add(await widget.store.retainExtraPhoto(previous.id, bytes));
        }
        desired =
            previous.enrich(_previewChanges, at: widget.now(), photos: retained);
      }
      final written =
          await widget.store.replaceIfRevision(desired, previous.revision);
      if (!written) {
        if (retained.isNotEmpty) {
          try {
            await widget.store.deleteExtraPhotos(retained);
          } catch (_) {}
        }
        if (mounted) {
          setState(() {
            preview = null;
            _previewChanges = const [];
            _previewPhotoBytes = const [];
            _previewLegacy = false;
            undo = null;
            _undoPhotos = const [];
            message = 'Meal changed. Reopen it to review the latest values.';
          });
        }
        return;
      }
      if (restore && _undoPhotos.isNotEmpty) {
        try {
          await widget.store.deleteExtraPhotos(_undoPhotos);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        current = desired.withRevision(previous.revision + 1);
        preview = null;
        _previewChanges = const [];
        _previewPhotoBytes = const [];
        _previewLegacy = false;
        undo = restore ? null : previous;
        // What was applied is part of the meal now; sending it again would
        // count it twice.
        if (!restore && !legacy) {
          _photos.clear();
          instruction.clear();
        }
        _undoPhotos = restore ? const [] : retained;
        message = restore ? 'Correction undone.' : 'Correction saved.';
      });
    } catch (_) {
      if (retained.isNotEmpty) {
        try {
          await widget.store.deleteExtraPhotos(retained);
        } catch (_) {}
      }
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

  String _changeLine(Tier1Meal before, Tier1Meal after, MealChange change) {
    final index = change.index;
    if (index == null) {
      final kcal = change.nutrients?.kcal;
      return 'New: ${change.name}: ${change.grams.round()} g${kcal == null ? '' : ' · ${kcal.round()} kcal'}';
    }
    final double? beforeGrams;
    final double? beforeKcal;
    if (before.canCorrectPortions) {
      beforeGrams = before.componentMassG(index);
      beforeKcal = before.componentKcal(index);
    } else {
      beforeGrams = knownMealGrams(before);
      beforeKcal = before.served?.kcal;
    }
    final afterGrams = after.componentMassG(index);
    final afterKcal = after.componentKcal(index);
    String amount(double? grams, double? kcal) => [
          if (grams != null) '${grams.round()} g',
          if (kcal != null) '${kcal.round()} kcal',
        ].join(' · ');
    return '${change.name}: ${amount(beforeGrams, beforeKcal)}'
        ' → ${amount(afterGrams, afterKcal)}';
  }

  Widget _previewWidget(Tier1Meal candidate) {
    if (_previewLegacy) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            Text('Review suggested changes',
                style: Theme.of(context).textTheme.titleLarge),
            for (var i = 0; i < components(current).length; i++)
              if (current.componentMassG(i) != candidate.componentMassG(i))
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
                onPressed: busy ? null : () => write(restore: false),
                child: const Text('Apply correction')),
            TextButton(
                onPressed: busy ? null : _cancelPreview,
                child: const Text('Cancel')),
          ]);
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text('Review suggested changes',
              style: Theme.of(context).textTheme.titleLarge),
          for (final change in _previewChanges)
            Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_changeLine(current, candidate, change)),
                      if (change.reason.isNotEmpty)
                        Text(change.reason,
                            style: Theme.of(context).textTheme.bodySmall),
                    ])),
          if (note.isNotEmpty) Text(note),
          const SizedBox(height: 8),
          Text(
              'Total: ${current.served!.kcal.round()} → ${candidate.served!.kcal.round()} kcal'),
          const Text(
              'Applying recalculates the total and clears the eaten mark.'),
          if (current.hasManualNutritionOverride)
            const Text('Manual totals will be replaced by the listed foods.'),
          FilledButton(
              onPressed: busy ? null : () => write(restore: false),
              child: const Text('Apply correction')),
          TextButton(
              onPressed: busy ? null : _cancelPreview,
              child: const Text('Cancel')),
        ]);
  }

  @override
  Widget build(BuildContext context) {
    final candidate = preview;
    final hasPhotos = _photos.isNotEmpty;
    return PopScope<Object?>(
        canPop: !writing,
        child: Scaffold(
          appBar: AppBar(title: const Text('Fix this meal')),
          body: SafeArea(
              child: ListView(padding: const EdgeInsets.all(20), children: [
            Row(children: [
              Expanded(
                  child: FilledButton.tonalIcon(
                      onPressed: busy || _picking || _photos.length >= extraPhotoLimit
                          ? null
                          : () => _pick(_takePhoto),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Take photo'))),
              const SizedBox(width: 12),
              Expanded(
                  child: FilledButton.tonalIcon(
                      onPressed: busy || _picking || _photos.length >= extraPhotoLimit
                          ? null
                          : () => _pick(_choosePhoto),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Gallery'))),
            ]),
            const SizedBox(height: 10),
            const Wrap(spacing: 12, runSpacing: 4, children: [
              _PhotoHint(icon: Icons.local_offer_outlined, label: 'Label'),
              _PhotoHint(icon: Icons.scale_outlined, label: 'Scale'),
              _PhotoHint(icon: Icons.restaurant_outlined, label: 'Leftovers'),
              _PhotoHint(icon: Icons.add_circle_outline, label: 'Missed food'),
              _PhotoHint(icon: Icons.screenshot_outlined, label: 'Screenshot'),
            ]),
            if (_photos.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < _photos.length; i++)
                  _SelectedThumb(
                      bytes: _photos[i].bytes,
                      onRemove: busy ? null : () => _removePhoto(i)),
              ]),
            ],
            const SizedBox(height: 12),
            Text(hasPhotos
                ? 'Sending shares the photos (without location data), food names and amounts for this meal with Google Cloud in the United States.'
                : 'Sending shares your correction and the displayed food names and amounts for this meal. No photo is sent.'),
            const SizedBox(height: 12),
            TextField(
                key: const ValueKey('correction-instruction'),
                controller: instruction,
                onChanged: (_) => setState(_changed),
                enabled: !busy,
                maxLength: 500,
                maxLines: 3,
                decoration: const InputDecoration(
                    labelText: 'What would you like to change?')),
            FilledButton(
                onPressed: busy || _picking ? null : send,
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
                    : _previewWidget(candidate)),
            if (undo != null)
              OutlinedButton(
                  onPressed: busy ? null : () => write(restore: true),
                  child: const Text('Undo correction')),
          ])),
        ));
  }
}

class _PhotoHint extends StatelessWidget {
  const _PhotoHint({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon,
            size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.bodySmall),
      ]);
}

class _SelectedThumb extends StatelessWidget {
  const _SelectedThumb({required this.bytes, required this.onRemove});
  final Uint8List bytes;
  final VoidCallback? onRemove;
  @override
  Widget build(BuildContext context) => SizedBox(
      width: 72,
      height: 72,
      child: Stack(clipBehavior: Clip.none, children: [
        ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(bytes,
                width: 72,
                height: 72,
                cacheWidth: (72 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, __, ___) => Container(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: const Icon(Icons.image_not_supported_outlined)))),
        Positioned(
            right: -8,
            top: -8,
            child: IconButton(
                tooltip: 'Remove photo',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: onRemove,
                // Readable on light and dark photos.
                icon: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                        color: Colors.black54, shape: BoxShape.circle),
                    child: const Icon(Icons.close, color: Colors.white)))),
      ]));
}
