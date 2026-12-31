import 'dart:io';
import 'package:flutter/material.dart';
import 'food_photos.dart';
import 'local_meal.dart';
import 'manual_nutrient_catalog.dart';

const _unavailable = 'Saved photo is unavailable';

/// The built-in food's photo for a manual meal that has no photo of its own.
FoodPhoto? mealFoodPhoto(Tier1Meal meal) {
  if (meal.photoPath != null) return null;
  final food = savedManualFood(meal.metadata);
  return food == null ? null : foodPhotoFor(food);
}

/// A meal row's leading square: its photo, or an icon tile of the same size so
/// rows with and without a photo start their text at the same place.
class MealThumb extends StatelessWidget {
  const MealThumb({super.key, this.photoPath, this.foodPhoto});
  final String? photoPath;
  final FoodPhoto? foodPhoto;

  static const size = 48.0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget tile(IconData icon) => ColoredBox(
        color: colors.surfaceContainerHighest,
        child: Icon(icon, color: colors.onSurfaceVariant));
    final cacheWidth =
        (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox.square(
            dimension: size,
            child: photoPath != null
                ? Image.file(File(photoPath!),
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    excludeFromSemantics: true,
                    errorBuilder: (_, __, ___) =>
                        tile(Icons.image_not_supported_outlined))
                : foodPhoto != null
                    ? Image.asset(foodPhoto!.asset,
                        fit: BoxFit.cover,
                        cacheWidth: cacheWidth,
                        excludeFromSemantics: true,
                        errorBuilder: (_, __, ___) => tile(Icons.restaurant))
                    : tile(Icons.restaurant)));
  }
}

/// Height of the uncropped photo above a meal's details.
const mealPhotoHeight = 220.0;

/// Read-only photo inspection; the editor and its unsaved fields stay underneath.
class MealPhotoPreview extends StatelessWidget {
  const MealPhotoPreview(
      {super.key,
      required this.photoPath,
      this.heroTag,
      this.flightShuttleBuilder});
  final String photoPath;
  final Object? heroTag;
  final HeroFlightShuttleBuilder? flightShuttleBuilder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    void open() => showMealPhoto(context, photoPath);
    Widget preview = Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
            onTap: open,
            child: SizedBox(
                height: mealPhotoHeight,
                width: double.infinity,
                child: Stack(fit: StackFit.expand, children: [
                  Image.file(File(photoPath),
                      fit: BoxFit.contain,
                      cacheHeight:
                          (mealPhotoHeight *
                                  MediaQuery.devicePixelRatioOf(context))
                              .ceil(),
                      excludeFromSemantics: true,
                      errorBuilder: (_, __, ___) =>
                          const Center(child: Text(_unavailable))),
                  Positioned(
                      right: 12,
                      bottom: 12,
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              color: colors.surface, shape: BoxShape.circle),
                          child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Icon(Icons.fullscreen,
                                  color: colors.onSurface))))
                ]))));
    if (heroTag != null) {
      preview = Hero(
          tag: heroTag!,
          flightShuttleBuilder: flightShuttleBuilder,
          child: preview);
    }
    return Semantics(
        button: true,
        label: 'View full photo',
        child: Tooltip(
            message: 'View full photo',
            excludeFromSemantics: true,
            child: preview));
  }
}

/// Opens the full-screen viewer for one saved photo.
Future<void> showMealPhoto(BuildContext context, String photoPath) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => MealPhotoViewer(photoPath: photoPath)));

class MealPhotoViewer extends StatelessWidget {
  const MealPhotoViewer({super.key, required this.photoPath});
  final String photoPath;

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Meal photo')),
      body: SafeArea(
          child: LayoutBuilder(
              builder: (context, constraints) => InteractiveViewer(
                  minScale: 1,
                  maxScale: 5,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      child: Image.file(File(photoPath),
                          fit: BoxFit.contain,
                          semanticLabel: 'Meal photo',
                          errorBuilder: (_, __, ___) =>
                              const Center(child: Text(_unavailable))))))));
}
