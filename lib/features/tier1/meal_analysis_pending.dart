import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/motion/app_motion.dart';
import '../../core/theme/app_colors.dart';
import '../../shared/widgets/skeleton_shimmer.dart';

const _topActionsClearance = 64.0;

/// Local-first pending state for an explicitly requested photo estimate.
/// The photo stays visible while the service is held; no duration is implied.
class MealAnalysisPending extends StatefulWidget {
  const MealAnalysisPending({
    super.key,
    required this.photoPath,
    required this.alertsEnabled,
  });

  final String photoPath;
  final bool alertsEnabled;

  @override
  State<MealAnalysisPending> createState() => _MealAnalysisPendingState();
}

class _MealAnalysisPendingState extends State<MealAnalysisPending>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmer = AnimationController(
    vsync: this,
    duration: MotionDurations.skeletonShimmer,
  );
  bool? _reducedMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reducedMotion = AppMotion.reducedOf(context);
    if (_reducedMotion == reducedMotion) return;
    _reducedMotion = reducedMotion;
    if (reducedMotion) {
      _shimmer
        ..stop()
        ..value = 0;
    } else {
      _shimmer.repeat();
    }
  }

  @override
  void dispose() {
    _shimmer.dispose();
    super.dispose();
  }

  static const _retainedGuidance =
      'Your meal photo remains saved on this device while we wait for the estimate.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reduceMotion =
        _reducedMotion ?? MediaQuery.disableAnimationsOf(context);
    final closeGuidance = widget.alertsEnabled
        ? "We'll alert you when your estimate is ready."
        : 'Your estimate will be here when you come back.';
    final spokenStatus = [
      'Analyzing your photo.',
      'You can close the app.',
      closeGuidance,
      _retainedGuidance,
      if (reduceMotion) 'Waiting for the estimate.',
    ].join(' ');

    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          child: Image.file(
            File(widget.photoPath),
            fit: BoxFit.cover,
            errorBuilder: (context, error, stack) =>
                ColoredBox(color: theme.colorScheme.surfaceContainerHighest),
          ),
        ),
        ExcludeSemantics(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  AppColors.backgroundDark.withValues(alpha: .28),
                  AppColors.backgroundDark.withValues(alpha: .08),
                  AppColors.backgroundDark.withValues(alpha: .68),
                ],
                stops: const [0, .42, 1],
              ),
            ),
          ),
        ),
        Semantics(
          container: true,
          header: true,
          liveRegion: true,
          label: spokenStatus,
          child: ExcludeSemantics(
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(top: _topActionsClearance),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _AlertNotice(enabled: widget.alertsEnabled),
                      const SizedBox(height: 12),
                      _AnalysisSkeleton(
                        animation: reduceMotion ? null : _shimmer,
                        showWaiting: reduceMotion,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AlertNotice extends StatelessWidget {
  const _AlertNotice({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: const Key('meal-analysis-alerts-notice'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: .96),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: .8),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [scheme.primary, scheme.secondary],
              ),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              enabled
                  ? Icons.notifications_active_outlined
                  : Icons.schedule,
              size: 21,
              color: scheme.onPrimary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'You can close the app',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  enabled
                      ? "We'll alert you when your estimate is ready."
                      : 'Your estimate will be here when you come back.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AnalysisSkeleton extends StatelessWidget {
  const _AnalysisSkeleton({
    required this.animation,
    required this.showWaiting,
  });

  final Animation<double>? animation;
  final bool showWaiting;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      fontFamily: 'GeistMono',
      fontWeight: FontWeight.w600,
      letterSpacing: 1.2,
      color: scheme.onSurfaceVariant,
    );
    final labelColumnWidth =
        MediaQuery.textScalerOf(context).scale(64).clamp(64.0, 112.0);
    const macros = [
      ('PROTEIN', AppColors.protein),
      ('CARBS', AppColors.carbs),
      ('FAT', AppColors.fat),
    ];

    return Container(
      key: const Key('meal-analysis-skeleton'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: .96),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: .8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_outlined, size: 17, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text('ANALYZING IN CLOUD', style: labelStyle),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const SkeletonShimmer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SkeletonLine(widthFraction: .72, height: 16),
                SizedBox(height: 10),
                SkeletonLine(widthFraction: .48, height: 12),
              ],
            ),
          ),
          const SizedBox(height: 24),
          for (final macro in macros) ...[
            Row(
              key: Key('meal-analysis-${macro.$1.toLowerCase()}-track'),
              children: [
                SizedBox(
                  width: labelColumnWidth.toDouble(),
                  child: Text(
                    macro.$1,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: labelStyle,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _MacroPlaceholderTrack(
                    color: macro.$2,
                    animation: animation,
                  ),
                ),
              ],
            ),
            if (macro != macros.last) const SizedBox(height: 12),
          ],
          if (showWaiting) ...[
            const SizedBox(height: 20),
            Row(
              children: [
                Icon(
                  Icons.hourglass_empty,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Waiting for the estimate',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _MacroPlaceholderTrack extends StatelessWidget {
  const _MacroPlaceholderTrack({
    required this.color,
    required this.animation,
  });

  final Color color;
  final Animation<double>? animation;

  @override
  Widget build(BuildContext context) {
    final shimmer = animation;
    return SizedBox(
      height: 6,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final track = ColoredBox(
              color: color.withValues(alpha: shimmer == null ? .34 : .20),
            );
            if (shimmer == null) return track;
            final bandWidth =
                (width * .42).clamp(28.0, 96.0).toDouble();
            return Stack(
              fit: StackFit.expand,
              children: [
                track,
                AnimatedBuilder(
                  animation: shimmer,
                  builder: (context, _) {
                    final left =
                        -bandWidth + (width + bandWidth) * shimmer.value;
                    return Stack(
                      children: [
                        Positioned(
                          left: left,
                          top: 0,
                          bottom: 0,
                          width: bandWidth,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  color.withValues(alpha: 0),
                                  color.withValues(alpha: .68),
                                  color.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
