import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'manual_nutrient_catalog.dart';

const _gridSpacing = 10.0;
const _targetColumnWidth = 170.0;

/// The measured layout of one photo-first grid, shared by built-in foods and
/// shop products so both sections line up in the same scroll view.
class FoodPictureGridSpec {
  const FoodPictureGridSpec({
    required this.columns,
    required this.columnWidth,
    required this.photoHeight,
    required this.textHeight,
    required this.mainAxisExtent,
    required this.cacheWidth,
  });

  final int columns;
  final double columnWidth;
  final double photoHeight;
  final double textHeight;
  final double mainAxisExtent;
  final int cacheWidth;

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

/// A photo-first grid shared by the manual picker and food replacement dialog.
class FoodPictureGrid extends StatelessWidget {
  const FoodPictureGrid({
    super.key,
    required this.records,
    required this.onSelected,
    this.selectedId,
    this.enabled = true,
    this.padding = EdgeInsets.zero,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.manual,
    this.trailingSlivers,
  });

  final List<ManualFoodRecord> records;
  final ValueChanged<ManualFoodRecord> onSelected;
  final String? selectedId;
  final bool enabled;
  final EdgeInsetsGeometry padding;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;

  /// Extra sections below the built-in foods, in the same scroll view.
  final FoodPictureSliversBuilder? trailingSlivers;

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
        final textHeight = 10 +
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
          photoHeight: photoHeight,
          textHeight: textHeight,
          mainAxisExtent: photoHeight + textHeight + 4,
          cacheWidth: cacheWidth,
        );
        final extra = trailingSlivers?.call(spec) ?? const <Widget>[];

        return CustomScrollView(
          keyboardDismissBehavior: keyboardDismissBehavior,
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverMainAxisGroup(
                slivers: [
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
                            ? _PhotoFallback(theme: theme)
                            : Image.asset(
                                photo.asset,
                                fit: BoxFit.cover,
                                cacheWidth: cacheWidth,
                                errorBuilder: (_, __, ___) =>
                                    _PhotoFallback(theme: theme),
                              ),
                        title: shortName,
                        subtitle: kcalLabel,
                        semanticsLabel:
                            '$shortName, $kcalLabel, ${record.description}',
                        selected: record.id == selectedId,
                        enabled: enabled,
                        onTap: () => onSelected(record),
                      );
                    },
                  ),
                  ...extra,
                ],
              ),
            ),
          ],
        );
      },
    );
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

class _PhotoFallback extends StatelessWidget {
  const _PhotoFallback({required this.theme});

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
