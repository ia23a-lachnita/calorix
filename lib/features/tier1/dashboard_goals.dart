import '../../core/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'targets.dart';
import 'local_meal.dart';
import 'motion.dart';
import 'package:intl/intl.dart';

List<int> _macroCaloriePercentages(int proteinG, int carbsG, int fatG) {
  final weights = [proteinG * 4, carbsG * 4, fatG * 9];
  final total = weights.fold<int>(0, (sum, weight) => sum + weight);
  if (total <= 0) return const [];
  final raw = [for (final weight in weights) weight * 100 / total];
  final floors = [for (final value in raw) value.floor()];
  final remainders = [for (final value in raw) value - value.floor()];
  final order = [0, 1, 2]..sort((a, b) {
      final byRemainder = remainders[b].compareTo(remainders[a]);
      return byRemainder != 0 ? byRemainder : a.compareTo(b);
    });
  final missing = 100 - floors.fold<int>(0, (sum, value) => sum + value);
  for (var i = 0; i < missing; i++) {
    floors[order[i % order.length]]++;
  }
  return floors;
}

/// Displays the persisted daily targets and delegates changes to the existing
/// validated target editor. No body plan or weight history is fabricated.
class DashboardGoals extends StatefulWidget {
  const DashboardGoals(
      {super.key,
      required this.targets,
      required this.onEdit,
      this.meals = const [],
      required this.now});
  final Tier1Targets targets;
  final VoidCallback onEdit;
  final List<Tier1Meal> meals;
  final DateTime now;
  @override
  State<DashboardGoals> createState() => _DashboardGoalsState();
}

class _GoalPeriod {
  const _GoalPeriod(this.key, this.label, this.start, this.end);
  final String key, label;
  final DateTime start, end;
}

class _DashboardGoalsState extends State<DashboardGoals> {
  String selected = 'daily';
  static DateTime day(DateTime t) {
    final local = DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch);
    return DateTime(local.year, local.month, local.day);
  }

  @override
  Widget build(BuildContext context) {
    final targets = widget.targets;
    final periods = <String, _GoalPeriod>{};
    void addPeriod(DateTime d) {
      final week = DateTime(d.year, d.month, d.day - d.weekday + 1);
      final month = DateTime(d.year, d.month);
      final weekEnd = DateTime(week.year, week.month, week.day + 7);
      final lastDay = DateTime(weekEnd.year, weekEnd.month, weekEnd.day - 1);
      final wk = 'w:${DateFormat('yyyy-MM-dd').format(week)}';
      final mk = 'm:${DateFormat('yyyy-MM').format(month)}';
      periods[wk] = _GoalPeriod(
          wk,
          '${DateFormat('MMM d').format(week)} – ${DateFormat('MMM d').format(lastDay)}, ${lastDay.year}',
          week,
          weekEnd);
      periods[mk] = _GoalPeriod(mk, DateFormat('MMMM yyyy').format(month),
          month, DateTime(month.year, month.month + 1));
    }

    final today = day(widget.now);
    addPeriod(today);
    for (final meal in widget.meals) {
      addPeriod(day(meal.capturedAt));
    }
    final weeks = periods.values.where((p) => p.key.startsWith('w:')).toList()
      ..sort((a, b) => b.start.compareTo(a.start));
    final months = periods.values.where((p) => p.key.startsWith('m:')).toList()
      ..sort((a, b) => b.start.compareTo(a.start));
    final period = periods[selected];
    final included = period == null
        ? widget.meals.where((m) => day(m.capturedAt) == today).toList()
        : widget.meals.where((m) {
            final d = day(m.capturedAt);
            return !d.isBefore(period.start) && d.isBefore(period.end);
          }).toList();
    final kcal = included
        .fold<double>(
            0,
            (sum, meal) =>
                sum + (meal.served?.kcal ?? 0) * (meal.consumedFraction ?? 1))
        .round();
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final label = theme.textTheme.labelSmall
        ?.copyWith(letterSpacing: 1.2, color: scheme.onSurfaceVariant);
    final macroPercentages = _macroCaloriePercentages(
        targets.proteinG, targets.carbsG, targets.fatG);
    final macroTargets = [
      (name: 'Protein', value: targets.proteinG, color: AppColors.protein),
      (name: 'Carbs', value: targets.carbsG, color: AppColors.carbs),
      (name: 'Fat', value: targets.fatG, color: AppColors.fat),
    ];
    Widget card(Widget child, {Key? key}) => Container(
        key: key,
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.outlineVariant)),
        child: child);
    final periodSummary = period == null
        ? card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            MotionLabel(
                key: const Key('tier1-goals-period-kcal'),
                valueKey: 'daily-$kcal',
                text: 'Today: $kcal kcal logged',
                semanticLabel: 'Today: $kcal kcal logged',
                style: theme.textTheme.titleMedium),
            Text('Current daily target: ${targets.kcal} kcal',
                style: theme.textTheme.bodySmall),
            if (included.any((m) => m.served == null))
              const Text(
                  'Some meals have no nutrition yet; only known values are included.'),
          ]))
        : card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('LOGGED IN THIS PERIOD', style: label),
            const SizedBox(height: 4),
            MotionLabel(
                key: const Key('tier1-goals-period-kcal'),
                valueKey: '${period.key}-$kcal',
                text: '$kcal kcal',
                semanticLabel:
                    '$kcal kcal logged in this period',
                style: theme.textTheme.headlineSmall),
            Text(
                '${included.length} ${included.length == 1 ? 'meal' : 'meals'} · Current daily target: ${targets.kcal} kcal',
                style: theme.textTheme.bodySmall),
            if (included.any((m) => m.served == null))
              const Text(
                  'Some meals have no nutrition yet; only known values are included.'),
          ]));
    return ListView(children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  PopupMenuButton<String>(
                      tooltip: 'Target period',
                      onSelected: (value) => setState(() => selected = value),
                      itemBuilder: (_) => [
                            const PopupMenuItem(
                                value: 'daily', child: Text('Daily targets')),
                            if (weeks.isNotEmpty)
                              const PopupMenuItem<String>(
                                  enabled: false, child: Text('WEEKS')),
                            for (final p in weeks)
                              PopupMenuItem(value: p.key, child: Text(p.label)),
                            if (months.isNotEmpty)
                              const PopupMenuItem<String>(
                                  enabled: false, child: Text('MONTHS')),
                            for (final p in months)
                              PopupMenuItem(value: p.key, child: Text(p.label)),
                          ],
                      child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                              border: Border.all(color: scheme.outlineVariant),
                              borderRadius: BorderRadius.circular(20)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Flexible(
                                child: MotionLabel(
                                    key: const Key('tier1-goals-period-label'),
                                    valueKey: selected,
                                    text: period?.label ?? 'Daily targets',
                                    semanticLabel:
                                        period?.label ?? 'Daily targets',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                            const Icon(Icons.keyboard_arrow_down, size: 18)
                          ]))),
                  const SizedBox(height: 8),
                  Text('Goals', style: theme.textTheme.headlineMedium),
                ])),
            OutlinedButton.icon(
                onPressed: widget.onEdit,
                icon: const Icon(Icons.tune, size: 16),
                label: const Text('Adjust'))
          ])),
      if (MediaQuery.disableAnimationsOf(context))
        periodSummary
      else
        AnimatedSize(
            key: const Key('tier1-goals-period-summary'),
            duration: Motion.of(context, Motion.medium),
            curve: Motion.curve,
            alignment: Alignment.topCenter,
            child: periodSummary),
      card(
          key: const Key('tier1-goals-calorie-card'),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('DAILY CALORIE TARGET', style: label),
            const SizedBox(height: 8),
            Wrap(
                spacing: 5,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  MotionLabel(
                      key: const Key('tier1-goals-kcal-target'),
                      valueKey: targets.kcal,
                      text: '${targets.kcal}',
                      semanticLabel:
                          '${targets.kcal} kilocalorie daily target',
                      style: theme.textTheme.headlineMedium),
                  const Text('kcal')
                ]),
            const SizedBox(height: 8),
            TextButton.icon(
                key: const Key('tier1-goals-adjust-calories'),
                onPressed: widget.onEdit,
                style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    alignment: Alignment.centerLeft),
                icon: const Icon(Icons.tune, size: 16),
                label: const Text('Adjust calories'))
          ])),
      card(
          key: const Key('tier1-goals-macros-card'),
          Column(
              key: const Key('tier1-goals-macros-content'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(flex: 3, child: Text('MACRO TARGETS', style: label)),
                  if (macroPercentages.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                        flex: 2,
                        child: Align(
                            alignment: Alignment.centerRight,
                            child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                    macroPercentages
                                        .map((value) => '$value%')
                                        .join(' / '),
                                    semanticsLabel:
                                        '${macroPercentages[0]}% protein, ${macroPercentages[1]}% carbs, ${macroPercentages[2]}% fat',
                                    key: const Key(
                                        'tier1-goals-macro-percentages'),
                                    style:
                                        label?.copyWith(letterSpacing: .3)))))
                  ]
                ]),
                if (macroPercentages.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Semantics(
                      key: const Key('tier1-goals-macro-split'),
                      label: 'Target macro calorie composition',
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: SizedBox(
                              height: 6,
                              child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final (weight, color) in [
                                      (targets.proteinG * 4, AppColors.protein),
                                      (targets.carbsG * 4, AppColors.carbs),
                                      (targets.fatG * 9, AppColors.fat)
                                    ])
                                      if (weight > 0)
                                        Expanded(
                                            flex: weight,
                                            child: ColoredBox(color: color))
                                  ]))))
                ],
                const SizedBox(height: 12),
                LayoutBuilder(builder: (context, constraints) {
                  final stackTiles =
                      MediaQuery.textScalerOf(context).scale(1) >= 1.6;
                  return Wrap(spacing: 8, runSpacing: 8, children: [
                    for (var i = 0; i < macroTargets.length; i++)
                      SizedBox(
                        width: stackTiles
                            ? constraints.maxWidth
                            : (constraints.maxWidth - 16) / 3,
                        child: Container(
                            key:
                                Key('tier1-goals-tile-${macroTargets[i].name}'),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                                color: scheme.surface,
                                borderRadius: BorderRadius.circular(12)),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(children: [
                                    Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: macroTargets[i].color)),
                                    const SizedBox(width: 4),
                                    Flexible(
                                        child: Text(macroTargets[i].name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: label))
                                  ]),
                                  const SizedBox(height: 4),
                                  FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: MotionLabel(
                                          key: Key(
                                              'tier1-goals-target-${macroTargets[i].name}'),
                                          valueKey: macroTargets[i].value,
                                          text: '${macroTargets[i].value} g',
                                          semanticLabel:
                                              '${macroTargets[i].name} target: ${macroTargets[i].value} grams',
                                          style: theme.textTheme.titleMedium))
                                ])))
                  ]);
                })
              ])),
      const SizedBox(height: 24),
    ]);
  }
}
