import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'manual_nutrient_catalog.dart';
import 'swiss_foods.dart';

const _gridSpacing = 10.0;
const _targetColumnWidth = 170.0;

/// The measured layout of one photo-first grid, shared by built-in foods and
/// shop products so both sections line up in the same scroll view.
class FoodPictureGridSpec {
  const FoodPictureGridSpec({
    required this.columns,
    required this.columnWidth,
    required this.mainAxisExtent,
  });

  final int columns;
  final double columnWidth;
  final double mainAxisExtent;

  SliverGridDelegateWithFixedCrossAxisCount get gridDelegate =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: _gridSpacing,
        mainAxisSpacing: _gridSpacing,
        mainAxisExtent: mainAxisExtent,
      );
}

typedef FoodPictureSliversBuilder = List<Widget> Function(
    FoodPictureGridSpec spec);

/// A photo-first grid shared by the manual picker, food replacement dialog and
/// Add food. Add food passes [addFoods] (or [addFoodGroups]); the Change food
/// dialog keeps using [records].
class FoodPictureGrid extends StatelessWidget {
  const FoodPictureGrid({
    super.key,
    this.records = const [],
    this.onSelected,
    this.selectedId,
    this.enabled = true,
    this.padding = EdgeInsets.zero,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.manual,
    this.trailingSlivers,
    this.addFoods = const [],
    this.addFoodGroups,
    this.onAddFoodSelected,
  }) : assert(onSelected != null || onAddFoodSelected != null);

  final List<ManualFoodRecord> records;
  final ValueChanged<ManualFoodRecord>? onSelected;
  final String? selectedId;
  final bool enabled;
  final EdgeInsetsGeometry padding;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;

  /// Extra sections below the foods, in the same scroll view.
  final FoodPictureSliversBuilder? trailingSlivers;

  final List<AddFood> addFoods;
  final List<AddFoodGroup>? addFoodGroups;
  final ValueChanged<AddFood>? onAddFoodSelected;

  bool get _addMode => onAddFoodSelected != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
        // Two pictures side by side even in the narrower Change food dialog.
        var columns = math.max(2, (width / _targetColumnWidth).floor());
        if (textScaler.scale(1) >= 2 && width < 400) {
          columns = 1;
        }

        final horizontalPadding = padding.horizontal;
        final usableWidth = math.max(1.0, width - horizontalPadding);
        final columnWidth = math.max(
          1.0,
          (usableWidth - _gridSpacing * (columns - 1)) / columns,
        );
        final photoHeight = columnWidth * 3 / 4;
        final titleFontSize = theme.textTheme.titleSmall?.fontSize ?? 14;
        final bodyFontSize = theme.textTheme.bodySmall?.fontSize ?? 12;
        final textHeight = _addMode
            ? 10 +
                textScaler.scale(titleFontSize) * 1.45 * 2 +
                textScaler.scale(bodyFontSize) * 1.45 * 2 +
                18
            : 10 +
                textScaler.scale(titleFontSize) * 1.45 * 2 +
                6 +
                textScaler.scale(bodyFontSize) * 1.45 +
                10;
        final cacheWidth = math.max(
          1,
          math.min(2048, (columnWidth * devicePixelRatio).round()),
        );
        final spec = FoodPictureGridSpec(
          columns: columns,
          columnWidth: columnWidth,
          mainAxisExtent: photoHeight + textHeight + 4,
        );
        final extra = trailingSlivers?.call(spec) ?? const <Widget>[];

        final List<Widget> foodSlivers;
        if (_addMode) {
          foodSlivers = _addFoodSlivers(context, spec, cacheWidth);
        } else {
          foodSlivers = [
            SliverGrid.builder(
              gridDelegate: spec.gridDelegate,
              itemCount: records.length,
              itemBuilder: (context, index) {
                final record = records[index];
                final photo = foodPhotoFor(record);
                final shortName = foodShortName(record);
                final kcal = record.per100['kcal']!.round();
                final kcalLabel = '$kcal kcal / 100 g';
                return FoodPictureTile(
                  tileKey: ValueKey('food-picture-tile-${record.id}'),
                  image: photo == null
                      ? FoodPhotoFallback(theme: theme)
                      : Image.asset(
                          photo.asset,
                          fit: BoxFit.cover,
                          cacheWidth: cacheWidth,
                          errorBuilder: (_, __, ___) =>
                              FoodPhotoFallback(theme: theme),
                        ),
                  title: shortName,
                  subtitle: kcalLabel,
                  semanticsLabel:
                      '$shortName, $kcalLabel, ${record.description}',
                  selected: record.id == selectedId,
                  enabled: enabled,
                  onTap: () => onSelected!(record),
                );
              },
            ),
          ];
        }

        return CustomScrollView(
          keyboardDismissBehavior: keyboardDismissBehavior,
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverMainAxisGroup(
                slivers: [
                  ...foodSlivers,
                  ...extra,
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _addFoodSlivers(
      BuildContext context, FoodPictureGridSpec spec, int cacheWidth) {
    Widget tile(AddFood food) => AddFoodPictureTile(
          food: food,
          cacheWidth: cacheWidth,
          enabled: enabled,
          onTap: () => onAddFoodSelected!(food),
        );
    final groups = addFoodGroups;
    if (groups != null) {
      final theme = Theme.of(context);
      return [
        for (final group in groups) ...[
          if (group.title.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                child: Text(
                  group.title,
                  key: ValueKey('add-food-group-${group.title}'),
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
          SliverGrid.builder(
            gridDelegate: spec.gridDelegate,
            itemCount: group.foods.length,
            itemBuilder: (context, index) => tile(group.foods[index]),
          ),
        ],
      ];
    }
    return [
      SliverGrid.builder(
        gridDelegate: spec.gridDelegate,
        itemCount: addFoods.length,
        itemBuilder: (context, index) => tile(addFoods[index]),
      ),
    ];
  }
}

/// One photo-first tile, shared by built-in foods and shop products.
class FoodPictureTile extends StatelessWidget {
  const FoodPictureTile({
    super.key,
    required this.tileKey,
    required this.image,
    required this.title,
    required this.subtitle,
    required this.semanticsLabel,
    required this.onTap,
    this.selected = false,
    this.enabled = true,
  });

  final Key tileKey;
  final Widget image;
  final String title;
  final String subtitle;
  final String semanticsLabel;
  final VoidCallback onTap;
  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final borderColor = selected ? scheme.primary : scheme.outlineVariant;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: BorderSide(
        color: borderColor,
        width: selected ? 2 : 1,
      ),
    );

    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: semanticsLabel,
      onTap: enabled ? onTap : null,
      excludeSemantics: true,
      child: Material(
        key: tileKey,
        color: scheme.surface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The photo takes whatever a short name leaves free.
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    image,
                    if (selected)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: scheme.onPrimary,
                              width: 2,
                            ),
                          ),
                          child: Icon(
                            Icons.check,
                            size: 18,
                            color: scheme.onPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A food tile for Add food: photo when there is one, otherwise a quiet
/// group icon with no text in the picture area.
class AddFoodPictureTile extends StatelessWidget {
  const AddFoodPictureTile({
    super.key,
    required this.food,
    required this.cacheWidth,
    required this.onTap,
    this.enabled = true,
  });

  final AddFood food;
  final int cacheWidth;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final subtitle = addFoodSubtitle(food);
    final photo = food.photo;
    final image = photo == null
        ? AddFoodIcon(food: food)
        : Image.asset(
            photo.asset,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            excludeFromSemantics: true,
            errorBuilder: (_, __, ___) => AddFoodIcon(food: food),
          );
    return Semantics(
      button: true,
      enabled: enabled,
      label:
          '${food.name}${food.shownGermanName.isEmpty ? '' : ', ${food.shownGermanName}'}, $subtitle',
      onTap: enabled ? onTap : null,
      excludeSemantics: true,
      child: Material(
        key: ValueKey('food-picture-tile-${food.id}'),
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // A fixed shape, so pictures in a row line up.
              AspectRatio(aspectRatio: 4 / 3, child: image),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      food.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (food.shownGermanName.isNotEmpty)
                      Text(
                        food.shownGermanName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData addFoodIconFor(AddFood food) {
  final text = '${food.name} ${food.germanName}'.toLowerCase();
  if (RegExp(r'soup|suppe|minestrone|bouillon').hasMatch(text)) {
    return Icons.soup_kitchen;
  }
  if (RegExp(r'burger|hamburger').hasMatch(text)) return Icons.lunch_dining;
  return switch (food.group) {
    'Bread' || 'Bread with toppings' => Icons.bakery_dining,
    'Sandwiches and take-away' => Icons.lunch_dining,
    'Dishes' => Icons.restaurant,
    'Breakfast and dairy' => Icons.breakfast_dining,
    'Toppings' => Icons.kitchen,
    'Fruit' => Icons.eco,
    'Sweets and snacks' => Icons.icecream,
    'Drinks' => Icons.local_cafe,
    _ => Icons.restaurant,
  };
}

/// A calm photo fallback with a fitting Material icon per group.
class AddFoodIcon extends StatelessWidget {
  const AddFoodIcon({super.key, required this.food, this.size = 36});
  final AddFood food;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          addFoodIconFor(food),
          color: scheme.onSurfaceVariant,
          size: size,
        ),
      ),
    );
  }
}

class FoodPhotoFallback extends StatelessWidget {
  const FoodPhotoFallback({super.key, required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: theme.colorScheme.surfaceContainerHighest,
        child: Center(
          child: Icon(
            Icons.restaurant,
            color: theme.colorScheme.onSurfaceVariant,
            size: 40,
          ),
        ),
      );
}
