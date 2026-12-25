import 'dart:math' as math;
import '../../core/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'local_meal.dart';
import 'meal_photo.dart';
import 'motion.dart';
import 'targets.dart';

const double _trendHeight = 92;
const double _trendTopPadding = 18;
const double _trendBottomPadding = 4;

double _trendScale(List<double?> values, double target) {
  final maximum = values.whereType<double>().fold<double>(target, math.max);
  return math.max(maximum * 1.05, 1);
}

double _trendY(double height, double value, double scale) {
  final usableHeight =
      math.max(height - _trendTopPadding - _trendBottomPadding, 0.0);
  return _trendTopPadding + usableHeight * (1 - value / scale);
}

/// Calendar and summaries of actual local records; opening a meal is delegated
/// to the existing editor so the record and its revision remain authoritative.
class DashboardHistory extends StatefulWidget {
  const DashboardHistory(
      {super.key,
      required this.meals,
      required this.now,
      required this.targets,
      required this.onOpenMeal});
  final List<Tier1Meal> meals;
  final DateTime now;
  final Tier1Targets targets;
  final ValueChanged<Tier1Meal>? onOpenMeal;
  @override
  State<DashboardHistory> createState() => _DashboardHistoryState();
}

class _DashboardHistoryState extends State<DashboardHistory> {
  late DateTime anchor = _day(widget.now);
  bool month = false;
  DateTime? expanded;
  static DateTime _day(DateTime value) {
    final d = DateTime.fromMillisecondsSinceEpoch(value.millisecondsSinceEpoch);
    return DateTime(d.year, d.month, d.day);
  }

  DateTime get start => month
      ? DateTime(anchor.year, anchor.month)
      : DateTime(anchor.year, anchor.month, anchor.day - anchor.weekday + 1);
  DateTime get end => month
      ? DateTime(anchor.year, anchor.month + 1)
      : DateTime(start.year, start.month, start.day + 7);
  int _kcal(List<Tier1Meal> meals) => meals
      .fold<double>(
          0, (s, m) => s + (m.served?.kcal ?? 0) * (m.consumedFraction ?? 1))
      .round();
  void _move(int delta) => setState(() {
        anchor = month
            ? DateTime(anchor.year, anchor.month + delta, 1)
            : DateTime(anchor.year, anchor.month, anchor.day + delta * 7);
        expanded = null;
      });
  @override
  void didUpdateWidget(covariant DashboardHistory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_day(oldWidget.now) != _day(widget.now) &&
        anchor == _day(oldWidget.now)) {
      anchor = _day(widget.now);
    }
  }

  @override
  Widget build(BuildContext context) {
    double targetFraction(num calories) => widget.targets.kcal > 0
        ? (calories / widget.targets.kcal).clamp(0.0, 1.0)
        : 0;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final byDay = <DateTime, List<Tier1Meal>>{};
    for (final meal in widget.meals) {
      (byDay[_day(meal.capturedAt)] ??= []).add(meal);
    }
    List<Tier1Meal> on(DateTime date) => byDay[date] ?? const [];
    final recent = [...widget.meals]
      ..sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    final days = <DateTime>[];
    for (var d = start;
        d.isBefore(end);
        d = DateTime(d.year, d.month, d.day + 1)) {
      days.add(d);
    }
    final logged =
        days.where((d) => on(d).isNotEmpty).toList().reversed.toList();
    final nutritionDays = days
        .where((d) => on(d).isNotEmpty && on(d).every((m) => m.served != null))
        .toList();
    final average = nutritionDays.isEmpty
        ? 0
        : (nutritionDays.fold<int>(0, (n, d) => n + _kcal(on(d))) /
                nutritionDays.length)
            .round();
    final chartValues = days.map<double?>((d) {
      final meals = on(d);
      if (meals.isEmpty || meals.any((m) => m.served == null)) return null;
      return _kcal(meals).toDouble();
    }).toList();
    bool hasNutrition(DateTime d) => on(d).any((m) => m.served != null);
    String macroAverage(double? Function(Tier1Nutrients) pick) {
      final validDays = days.where((d) {
        final meals = on(d);
        return meals.isNotEmpty &&
            meals.every((m) => m.served != null && pick(m.served!) != null);
      }).toList();
      if (validDays.isEmpty) return '—';
      final total = validDays.fold<double>(
          0,
          (sum, d) =>
              sum +
              on(d).fold<double>(
                  0,
                  (value, m) =>
                      value + pick(m.served!)! * (m.consumedFraction ?? 1)));
      return '${(total / validDays.length).round()}';
    }

    final target = widget.targets.kcal.toDouble();
    final chartScale = _trendScale(chartValues, target);
    final targetY = _trendY(_trendHeight, target, chartScale);
    final hasAverage = nutritionDays.isNotEmpty;
    final targetShare = hasAverage && widget.targets.kcal > 0
        ? (average / widget.targets.kcal * 100).round()
        : null;
    final macros = <(String, double? Function(Tier1Nutrients), Color)>[
      ('Protein', (n) => n.proteinG, AppColors.protein),
      ('Carbs', (n) => n.carbsG, AppColors.carbs),
      ('Fat', (n) => n.fatG, AppColors.fat),
    ];
    double dayMacroTotal(
            DateTime date, double? Function(Tier1Nutrients) pick) =>
        on(date).fold<double>(0, (sum, meal) {
          final nutrients = meal.served;
          final value = nutrients == null ? null : pick(nutrients);
          return value == null
              ? sum
              : sum + value * (meal.consumedFraction ?? 1);
        });
    bool hasDayMacro(DateTime date, double? Function(Tier1Nutrients) pick) =>
        on(date)
            .any((meal) => meal.served != null && pick(meal.served!) != null);

    final label = theme.textTheme.labelSmall
        ?.copyWith(letterSpacing: 1.2, color: scheme.onSurfaceVariant);
    Widget card(Widget child,
            {Key? key,
            EdgeInsetsGeometry padding = const EdgeInsets.all(14)}) =>
        Container(
            key: key,
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            padding: padding,
            decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: scheme.outlineVariant)),
            child: child);
    Widget dayDetails(DateTime date) => expanded == date
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final meal in on(date))
                ListTile(
                    title: Text(meal.name),
                    subtitle: Text(meal.served == null
                        ? 'Nutrition not available'
                        : '${((meal.served!.kcal) * (meal.consumedFraction ?? 1)).round()} kcal'),
                    onTap: widget.onOpenMeal == null
                        ? null
                        : () => widget.onOpenMeal?.call(meal)),
            ],
          )
        : const SizedBox.shrink();
    final calendar = GridView.count(
        crossAxisCount: 7,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: (month ? 1.15 : .62) /
            MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0),
        children: [
          if (month)
            for (var i = 1; i < start.weekday; i++) const SizedBox.shrink(),
          for (final d in days)
            Builder(builder: (context) {
              final dateKey = DateFormat('yyyy-MM-dd').format(d);
              final hasData = hasNutrition(d);
              return InkWell(
                  onTap: () =>
                      setState(() => expanded = on(d).isEmpty ? null : d),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                      decoration: BoxDecoration(
                          color: d == _day(widget.now)
                              ? scheme.primary.withValues(alpha: .12)
                              : null,
                          borderRadius: BorderRadius.circular(12)),
                      child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (!month)
                              FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                      DateFormat('E').format(d).toUpperCase(),
                                      maxLines: 1,
                                      style: label)),
                            Text('${d.day}', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 5),
                            if (month)
                              Container(
                                  width: 4,
                                  height: 4,
                                  decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: on(d).isEmpty
                                          ? Colors.transparent
                                          : scheme.primary))
                            else
                              SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                      key: Key('history-week-ring-$dateKey'),
                                      strokeWidth: 3,
                                      value: hasData
                                          ? targetFraction(_kcal(on(d)))
                                          : 0,
                                      backgroundColor: scheme.outlineVariant
                                          .withValues(alpha: .55)))
                          ])));
            }),
        ]);
    return SingleChildScrollView(
        key: const PageStorageKey('tier1-history'),
        child: Column(children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(DateFormat('MMMM').format(anchor).toUpperCase(),
                        style: label),
                    Row(children: [
                      Expanded(
                          child: Text('History',
                              style: theme.textTheme.headlineMedium)),
                      IconButton(
                          tooltip: 'Previous period',
                          onPressed: () => _move(-1),
                          icon: const Icon(Icons.chevron_left)),
                      IconButton(
                          tooltip: 'Next period',
                          onPressed: () => _move(1),
                          icon: const Icon(Icons.chevron_right))
                    ]),
                  ])),
          card(
              key: const Key('history-calendar-card'),
              Column(key: const Key('history-calendar-content'), children: [
                Row(children: [
                  Expanded(
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: Builder(builder: (context) {
                            final text = month
                                ? DateFormat('MMMM yyyy')
                                    .format(anchor)
                                    .toUpperCase()
                                : (start ==
                                        DateTime(
                                            _day(widget.now).year,
                                            _day(widget.now).month,
                                            _day(widget.now).day -
                                                _day(widget.now).weekday +
                                                1)
                                    ? 'THIS WEEK'
                                    : '${DateFormat('MMM d').format(start)} – ${DateFormat('MMM d, yyyy').format(DateTime(end.year, end.month, end.day - 1))}'
                                        .toUpperCase());
                            return MotionLabel(
                                key: const Key('history-period-title'),
                                valueKey:
                                    '${month ? 'month' : 'week'}-${start.toIso8601String()}',
                                text: text,
                                semanticLabel: text,
                                style: label);
                          }))),
                  Container(
                      key: const Key('history-period-toggle'),
                      decoration: BoxDecoration(
                          color: scheme.surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: scheme.outlineVariant)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        for (final mode in [false, true])
                          SizedBox(
                              width: 44,
                              height: 44,
                              child: TextButton(
                                  key: Key(mode
                                      ? 'history-mode-month'
                                      : 'history-mode-week'),
                                  onPressed: () => setState(() {
                                        month = mode;
                                        expanded = null;
                                      }),
                                  style: TextButton.styleFrom(
                                      minimumSize: const Size(44, 44),
                                      padding: EdgeInsets.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      backgroundColor: month == mode
                                          ? scheme.surfaceContainerHighest
                                          : null,
                                      foregroundColor: month == mode
                                          ? scheme.onSurface
                                          : scheme.onSurfaceVariant,
                                      shape: const StadiumBorder(),
                                      textStyle: theme.textTheme.labelLarge
                                          ?.copyWith(
                                              fontWeight: FontWeight.w600)),
                                  child: Semantics(
                                      selected: month == mode,
                                      child: Text(mode ? 'M' : 'W',
                                          semanticsLabel: mode
                                              ? 'Month view'
                                              : 'Week view'))))
                      ]))
                ]),
                const SizedBox(height: 8),
                if (month)
                  Row(children: [
                    for (final d in ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                      Expanded(child: Center(child: Text(d, style: label)))
                  ]),
                if (MediaQuery.disableAnimationsOf(context))
                  calendar
                else
                  AnimatedSize(
                      key: const Key('history-calendar-grid'),
                      duration: Motion.of(context, Motion.medium),
                      curve: Motion.curve,
                      alignment: Alignment.topCenter,
                      child: calendar),
                const SizedBox(height: 10),
                Container(
                    width: 44,
                    height: 5,
                    decoration: BoxDecoration(
                        color: scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(10))),
              ])),
          card(
              key: const Key('history-average-card'),
              Column(
                  key: const Key('history-average-content'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                        width: double.infinity,
                        child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              MotionLabel(
                                  key: const Key('history-average-heading'),
                                  valueKey: month,
                                  text: month
                                      ? 'MONTHLY AVERAGE'
                                      : 'WEEKLY AVERAGE',
                                  semanticLabel: month
                                      ? 'MONTHLY AVERAGE'
                                      : 'WEEKLY AVERAGE',
                                  style: label),
                              if (targetShare != null)
                                Semantics(
                                    key: const Key('history-average-progress'),
                                    container: true,
                                    value: '$targetShare%',
                                    label: '$targetShare% of target',
                                    child: ExcludeSemantics(
                                        child: Container(
                                            key: const Key(
                                                'history-average-share'),
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 4),
                                            decoration: BoxDecoration(
                                                color: scheme.surface,
                                                borderRadius:
                                                    BorderRadius.circular(20),
                                                border: Border.all(
                                                    color:
                                                        scheme.outlineVariant)),
                                            child: MotionLabel(
                                                valueKey: targetShare,
                                                text: '$targetShare% of target',
                                                semanticLabel:
                                                    '$targetShare% of target',
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                        color: scheme
                                                            .onSurfaceVariant,
                                                        fontWeight:
                                                            FontWeight.w600)))))
                            ])),
                    const SizedBox(height: 4),
                    Wrap(
                        spacing: 5,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        children: [
                          MotionLabel(
                              key: const Key('history-average-value'),
                              valueKey:
                                  '$month-${start.toIso8601String()}-$average',
                              text: nutritionDays.isEmpty
                                  ? '—'
                                  : '$average',
                              semanticLabel: nutritionDays.isEmpty
                                  ? 'No average available'
                                  : '$average kcal average per logged day',
                              style: theme.textTheme.headlineSmall),
                          Text('kcal / logged day',
                              style: theme.textTheme.bodySmall),
                        ]),
                    const SizedBox(height: 16),
                    Semantics(
                        label:
                            'Calorie trend; gaps indicate days without complete calorie data',
                        child: SizedBox(
                            height: _trendHeight,
                            width: double.infinity,
                            child: AnimatedSwitcher(
                                key: const Key('history-trend-transition'),
                                duration: Motion.of(context, Motion.medium),
                                reverseDuration:
                                    Motion.of(context, Motion.medium),
                                layoutBuilder: (current, previous) =>
                                    Stack(fit: StackFit.expand, children: [
                                      for (final child in previous)
                                        ExcludeSemantics(
                                            child: IgnorePointer(child: child)),
                                      if (current != null) current,
                                    ]),
                                child: Stack(
                                    key: ValueKey(
                                        '$month:${start.toIso8601String()}:${chartValues.join(',')}:${widget.targets.kcal}'),
                                    fit: StackFit.expand,
                                    children: [
                                      CustomPaint(
                                          key: const Key('history-trend-chart'),
                                          painter: _CalorieTrendPainter(
                                              chartValues,
                                              target,
                                              scheme.primary,
                                              scheme.outlineVariant)),
                                      if (widget.targets.kcal > 0)
                                        Positioned(
                                            top: math.max(0, targetY - 15),
                                            right: 0,
                                            child: ExcludeSemantics(
                                                child: Text(
                                                '${widget.targets.kcal} kcal',
                                                key: const Key(
                                                    'history-trend-target'),
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                        color: scheme
                                                            .onSurfaceVariant,
                                                        fontWeight:
                                                            FontWeight.w500))))
                                    ])))),
                    const SizedBox(height: 14),
                    LayoutBuilder(builder: (context, constraints) {
                      final stackTiles =
                          MediaQuery.textScalerOf(context).scale(1) >= 1.6;
                      final tileWidth = stackTiles
                          ? constraints.maxWidth
                          : (constraints.maxWidth - 16) / 3;
                      return Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final (name, pick, color) in macros)
                          Builder(builder: (context) {
                            final value = macroAverage(pick);
                            return Semantics(
                                key: Key('history-macro-value-$name'),
                                container: true,
                                label: '$name: $value g/day',
                                child: ExcludeSemantics(
                                    child: Container(
                                        key: Key('history-macro-tile-$name'),
                                        width: tileWidth,
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                            color: scheme.surface,
                                            borderRadius:
                                                BorderRadius.circular(12)),
                                        child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(children: [
                                                Container(
                                                    width: 6,
                                                    height: 6,
                                                    decoration: BoxDecoration(
                                                        color: color,
                                                        shape:
                                                            BoxShape.circle)),
                                                const SizedBox(width: 4),
                                                Expanded(
                                                    child: Text(name,
                                                        key: Key(
                                                            'history-macro-label-$name'),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: label))
                                              ]),
                                              const SizedBox(height: 4),
                                              FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  alignment:
                                                      Alignment.centerLeft,
                                                  child: _AnimatedMacroText(
                                                      valueKey:
                                                          '$month:${start.toIso8601String()}:$value',
                                                      textKey: Key(
                                                          'history-macro-text-$name'),
                                                      value: value,
                                                      style: theme
                                                          .textTheme.titleMedium
                                                          ?.copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              fontFeatures: const [
                                                            FontFeature
                                                                .tabularFigures()
                                                          ]),
                                                      unitStyle: theme
                                                          .textTheme.labelSmall
                                                          ?.copyWith(
                                                              color: scheme
                                                                  .onSurfaceVariant,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w500)))
                                            ]))));
                          })
                      ]);
                    }),
                    Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text('Macro averages use complete logged days.',
                            style: theme.textTheme.bodySmall)),
                    if (days.any((d) => on(d).any((m) => m.served == null)))
                      const Text('Some meals have no nutrition yet.'),
                  ])),
          Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
              child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Day log', style: theme.textTheme.titleSmall))),
          if (logged.isEmpty)
            const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No meals logged in this period.')),
          for (final d in logged)
            Builder(builder: (context) {
              final dateKey = DateFormat('yyyy-MM-dd').format(d);
              final dayMeals = on(d);
              final dayHasNutrition = dayMeals.any((m) => m.served != null);
              final dayKcal = _kcal(dayMeals);
              final dayPercent = widget.targets.kcal > 0
                  ? (dayKcal / widget.targets.kcal * 100).round()
                  : 0;
              final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.4;
              final kcalText = Text(
                  dayHasNutrition ? '$dayKcal kcal' : '— kcal',
                  key: Key('history-day-kcal-$dateKey'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()]));
              final ring = Semantics(
                  label: dayHasNutrition
                      ? '$dayPercent percent of target'
                      : 'No nutrition data',
                  child: ExcludeSemantics(
                      child: SizedBox(
                          width: 40,
                          height: 40,
                          child: Stack(alignment: Alignment.center, children: [
                            SizedBox.expand(
                                child: CircularProgressIndicator(
                                    key: Key('history-day-ring-$dateKey'),
                                    value: dayHasNutrition
                                        ? targetFraction(dayKcal)
                                        : 0,
                                    strokeWidth: 4,
                                    backgroundColor: scheme.outlineVariant
                                        .withValues(alpha: .55))),
                            Padding(
                                padding: const EdgeInsets.all(7),
                                child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                        dayHasNutrition ? '$dayPercent' : '—',
                                        key:
                                            Key('history-day-percent-$dateKey'),
                                        maxLines: 1,
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                                fontWeight: FontWeight.w600))))
                          ]))));
              return card(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  Column(children: [
                    InkWell(
                        key: Key('history-day-row-$dateKey'),
                        borderRadius: BorderRadius.circular(16),
                        onTap: () =>
                            setState(() => expanded = expanded == d ? null : d),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(children: [
                              ring,
                              const SizedBox(width: 10),
                              Expanded(
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Row(children: [
                                      Expanded(
                                          child: Text(
                                              DateFormat('E · MMM d').format(d),
                                              maxLines: largeText ? null : 1,
                                              overflow: largeText
                                                  ? null
                                                  : TextOverflow.ellipsis,
                                              style:
                                                  theme.textTheme.titleMedium)),
                                      if (!largeText) ...[
                                        const SizedBox(width: 6),
                                        kcalText,
                                        const SizedBox(width: 2),
                                        const Icon(Icons.chevron_right,
                                            size: 20)
                                      ]
                                    ]),
                                    const SizedBox(height: 2),
                                    Wrap(
                                        spacing: 6,
                                        runSpacing: 2,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                              '${dayMeals.length} ${dayMeals.length == 1 ? 'meal' : 'meals'}'),
                                          if (dayHasNutrition)
                                            for (final (name, pick, color)
                                                in macros)
                                              if (hasDayMacro(d, pick))
                                                Row(
                                                    key: Key(
                                                        'history-day-macro-$dateKey-$name'),
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Container(
                                                          key: Key(
                                                              'history-day-macro-dot-$dateKey-$name'),
                                                          width: 6,
                                                          height: 6,
                                                          decoration:
                                                              BoxDecoration(
                                                                  color: color,
                                                                  shape: BoxShape
                                                                      .circle)),
                                                      const SizedBox(width: 3),
                                                      Text(
                                                          '${dayMacroTotal(d, pick).round()}g',
                                                          semanticsLabel:
                                                              '$name ${dayMacroTotal(d, pick).round()} grams')
                                                    ]),
                                          if (largeText) kcalText
                                        ])
                                  ]))
                            ]))),
                    if (MediaQuery.disableAnimationsOf(context))
                      dayDetails(d)
                    else
                      AnimatedSize(
                          key: Key('history-day-details-$dateKey'),
                          duration: Motion.of(context, Motion.medium),
                          curve: Motion.curve,
                          alignment: Alignment.topCenter,
                          child: dayDetails(d)),
                  ]));
            }),
          if (expanded == null && recent.isNotEmpty) ...[
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Recent meals',
                        style: theme.textTheme.titleSmall))),
            for (final meal in recent.take(10))
              card(ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: MealThumb(photoPath: meal.photoPath, foodPhoto: mealFoodPhoto(meal)),
                  title: Text(meal.name),
                  subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${DateFormat('E · MMM d, yyyy').format(_day(meal.capturedAt))} · ${meal.served == null ? 'Nutrition not available' : '${(meal.served!.kcal * (meal.consumedFraction ?? 1)).round()} kcal${meal.consumedFraction == null ? ' served' : ' eaten'}'}'),
                        if (meal.served != null)
                          Wrap(spacing: 10, children: [
                            for (final (name, grams) in [
                              ('Protein', meal.served!.proteinG),
                              ('Carbs', meal.served!.carbsG),
                              ('Fat', meal.served!.fatG)
                            ])
                              if (grams != null)
                                Text(
                                    '${(grams * (meal.consumedFraction ?? 1)).round()} g',
                                    semanticsLabel:
                                        '$name ${(grams * (meal.consumedFraction ?? 1)).round()} grams')
                          ])
                      ]),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: widget.onOpenMeal == null
                      ? null
                      : () => widget.onOpenMeal?.call(meal))),
            if (recent.length > 10)
              TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (context) => Scaffold(
                              appBar: AppBar(title: const Text('All meals')),
                              body: ListView.builder(
                                  itemCount: recent.length,
                                  itemBuilder: (context, index) {
                                    final meal = recent[index];
                                    return ListTile(
                                        title: Text(meal.name),
                                        subtitle: Text(
                                            DateFormat('E · MMM d, yyyy')
                                                .format(_day(meal.capturedAt))),
                                        onTap: widget.onOpenMeal == null
                                            ? null
                                            : () {
                                                Navigator.pop(context);
                                                widget.onOpenMeal?.call(meal);
                                              });
                                  })))),
                  child: const Text('See all meals')),
          ],
          const SizedBox(height: 24),
        ]));
  }
}

class _AnimatedMacroText extends StatelessWidget {
  const _AnimatedMacroText(
      {required this.valueKey,
      required this.value,
      required this.textKey,
      this.style,
      this.unitStyle});

  final Object valueKey;
  final String value;
  final Key textKey;
  final TextStyle? style;
  final TextStyle? unitStyle;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
      duration: Motion.of(context, Motion.medium),
      reverseDuration: Motion.of(context, Motion.medium),
      switchInCurve: Motion.curve,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: KeyedSubtree(
          key: ValueKey(valueKey),
          child: Text.rich(
              TextSpan(children: [
                TextSpan(text: value),
                TextSpan(text: ' g/day', style: unitStyle),
              ]),
              key: textKey,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style)));
}

class _CalorieTrendPainter extends CustomPainter {
  _CalorieTrendPainter(this.values, this.target, this.color, this.track);
  final List<double?> values;
  final double target;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final scale = _trendScale(values, target);
    const pad = 5.0;
    final usableWidth = math.max(size.width - pad * 2, 0.0);
    Offset point(int i, double value) => Offset(
        pad + (values.length == 1 ? 0 : usableWidth * i / (values.length - 1)),
        _trendY(size.height, value, scale));

    final area = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: .20),
          color.withValues(alpha: 0),
        ],
      ).createShader(Offset.zero & size);
    for (var i = 0; i < values.length;) {
      if (values[i] == null) {
        i++;
        continue;
      }
      final first = i;
      while (i < values.length && values[i] != null) {
        i++;
      }
      final last = i - 1;
      if (last == first) continue;
      final firstPoint = point(first, values[first]!);
      final path = Path()..moveTo(firstPoint.dx, firstPoint.dy);
      for (var j = first + 1; j <= last; j++) {
        final p = point(j, values[j]!);
        path.lineTo(p.dx, p.dy);
      }
      final lastPoint = point(last, values[last]!);
      path
        ..lineTo(lastPoint.dx, size.height - _trendBottomPadding)
        ..lineTo(firstPoint.dx, size.height - _trendBottomPadding)
        ..close();
      canvas.drawPath(path, area);
    }

    final guide = Paint()
      ..color = track
      ..strokeWidth = 1;
    final targetY = _trendY(size.height, target, scale);
    const dashWidth = 5.0;
    const dashGap = 4.0;
    for (double x = pad;
        target > 0 && x < size.width - pad;
        x += dashWidth + dashGap) {
      final end = math.min(x + dashWidth, size.width - pad);
      if (end > x) {
        canvas.drawLine(Offset(x, targetY), Offset(end, targetY), guide);
      }
    }

    final line = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value == null) continue;
      final p = point(i, value);
      if (i > 0 && values[i - 1] != null) {
        canvas.drawLine(point(i - 1, values[i - 1]!), p, line);
      }
      canvas.drawCircle(p, 2.5, line);
    }
  }

  @override
  bool shouldRepaint(covariant _CalorieTrendPainter old) =>
      old.values != values ||
      old.target != target ||
      old.color != color ||
      old.track != track;
}
