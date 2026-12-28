// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:flutter/material.dart';

import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/reading_stats.dart';
import '../../services/drama_feature_preferences.dart';
import '../settings/settings_widgets.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 手机首页显示周报，统计详情页和宽屏保留独立摘要。
class ClassicMineSummary extends StatelessWidget {
  final ReadingStats stats;
  final DateTime today;
  final VoidCallback? onOpenStatistics;

  const ClassicMineSummary({
    super.key,
    required this.stats,
    required this.today,
    this.onOpenStatistics,
  });

  @override
  Widget build(BuildContext context) {
    if (onOpenStatistics case final open?) {
      return _ReadingWeek(stats: stats, today: today, onOpen: open);
    }
    final palette = HomePalette.of(context);
    final todayMinutes = stats.minutesOn(today);
    final week = stats.weekMinutes(today);
    final streak = stats.streakDays(today);
    final detail = stats.isEmpty
        ? '读书、听书、看剧的时长都会记在这里'
        : [
            '本周 ${formatReadingDuration(week)}',
            '累计 ${formatReadingDuration(stats.totalMinutes)}',
            if (streak > 0) '连续 $streak 天',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 8, homeGutter, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '今日阅读',
            style: TextStyle(fontSize: 13, height: 1.3, color: palette.muted),
          ),
          const SizedBox(height: 4),
          Text(
            todayMinutes > 0 ? formatReadingDuration(todayMinutes) : '还没开始',
            key: const ValueKey('mine-today-minutes'),
            style: TextStyle(
              fontSize: 30,
              height: 1.2,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: palette.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
          ),
        ],
      ),
    );
  }
}

/// A single week, Monday through Sunday. Future days keep their place in the
/// chart but cannot contribute to this week's totals.
class _ReadingWeek extends StatelessWidget {
  const _ReadingWeek({
    required this.stats,
    required this.today,
    required this.onOpen,
  });
  final ReadingStats stats;
  final DateTime today;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final days = List.generate(
      7,
      (i) =>
          DateTime(today.year, today.month, today.day - today.weekday + 1 + i),
    );
    // Hiding drama changes the visible category, not historical time.
    // Keep the bars and tooltips in sync with the heatmap and daily totals.
    final showDrama = DramaFeaturePreferences.visible;
    const activities = ReadingActivity.values;
    final amounts = [
      for (final day in days)
        [
          for (final activity in activities)
            day.isAfter(today) ? 0.0 : stats.activityMinutesOn(day, activity),
        ],
    ];
    final totals = [
      for (final day in days) day.isAfter(today) ? 0.0 : stats.minutesOn(day),
    ];
    final weekly = [
      for (final activity in activities)
        amounts.fold<double>(0, (sum, day) => sum + day[activity.index]),
    ];
    final peak = totals.reduce((a, b) => a > b ? a : b);
    final colors = palette.eink
        ? const [Colors.black, Color(0xff777777), Color(0xffaaaaaa)]
        : [
            palette.custom?.accent ??
                (palette.dark
                    ? const Color(0xffdcb68d)
                    : const Color(0xff926843)),
            palette.dark ? const Color(0xff89bcb1) : const Color(0xff62968c),
            !showDrama
                ? palette.muted
                : palette.dark
                ? const Color(0xffa1b5d0)
                : const Color(0xff8095b1),
          ];
    final label = TextStyle(
      fontSize: 13,
      height: 1.25,
      color: palette.muted,
      fontWeight: FontWeight.w500,
    );
    final largeType = MediaQuery.textScalerOf(context).scale(14) > 19;
    final title = TextStyle(
      color: palette.ink,
      fontSize: 17,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final todayMinutes = stats.minutesOn(today);
    final metrics = [
      ('今日阅读', formatReadingDuration(todayMinutes)),
      ('累计阅读', formatReadingDuration(stats.totalMinutes)),
      ('连续阅读', '${stats.streakDays(today)}天'),
    ];
    Widget metric(int index) {
      final (name, value) = metrics[index];
      final number = FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          key: index == 0 ? const ValueKey('mine-today-minutes') : null,
          style: title,
        ),
      );
      if (largeType) {
        return Row(
          spacing: 12,
          children: [
            Text(name, style: label),
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: number),
            ),
          ],
        );
      }
      return Expanded(
        child: Column(
          spacing: 4,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: number,
            ),
            Text(name, style: label.copyWith(fontSize: 12)),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 6, homeGutter, 0),
      child: SurfacePanel(
        radius: 18,
        ink: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: Text('本周', style: label)),
                  TextButton(
                    key: const ValueKey('mine-open-statistics'),
                    onPressed: onOpen,
                    style: TextButton.styleFrom(
                      foregroundColor: palette.muted,
                      padding: EdgeInsets.zero,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('阅读统计', style: label),
                        const SizedBox(width: 3),
                        const Icon(LucideIcons.chevron_right, size: 15),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                spacing: 8,
                children: [
                  for (final (index, activity) in activities.indexed)
                    if (activity != ReadingActivity.watching ||
                        showDrama ||
                        weekly[index] > 0)
                      Expanded(
                        child: _WeekTotal(
                          name: switch (activity) {
                            ReadingActivity.reading => '读',
                            ReadingActivity.listening => '听',
                            ReadingActivity.watching => showDrama ? '看' : '其他',
                          },
                          color: colors[index],
                          minutes: weekly[index].round(),
                          stacked: largeType,
                          label: label,
                          title: title,
                        ),
                      ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: _WeekDay(
                        key: ValueKey('mine-week-day-$i'),
                        date: days[i],
                        today: today,
                        peak: peak,
                        total: totals[i],
                        amounts: amounts[i],
                        colors: colors,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 13),
              Divider(height: 1, thickness: .65, color: palette.line),
              const SizedBox(height: 13),
              Flex(
                direction: largeType ? Axis.vertical : Axis.horizontal,
                mainAxisSize: MainAxisSize.min,
                spacing: largeType ? 8 : 0,
                children: [
                  for (var i = 0; i < metrics.length; i++) ...[
                    if (!largeType && i > 0)
                      Container(width: .65, height: 34, color: palette.line),
                    metric(i),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WeekTotal extends StatelessWidget {
  const _WeekTotal({
    required this.name,
    required this.color,
    required this.minutes,
    required this.stacked,
    required this.label,
    required this.title,
  });
  final String name;
  final Color color;
  final int minutes;
  final bool stacked;
  final TextStyle label;
  final TextStyle title;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$name$minutes分钟',
      container: true,
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text.rich(
          TextSpan(
            style: label,
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              TextSpan(text: stacked ? ' $name\n' : ' $name '),
              TextSpan(
                text: '$minutes',
                style: title.copyWith(fontSize: 25, height: 1.2),
              ),
              const TextSpan(text: ' 分'),
            ],
          ),
        ),
      ),
    );
  }
}

class _WeekDay extends StatelessWidget {
  const _WeekDay({
    super.key,
    required this.date,
    required this.today,
    required this.peak,
    required this.total,
    required this.amounts,
    required this.colors,
  });

  final DateTime date;
  final DateTime today;
  final double peak;
  final double total;
  final List<double> amounts;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final selected = date == today;
    final future = date.isAfter(today);
    final value = future ? '尚未到来' : formatReadingDuration(total);
    final message = '${date.month}月${date.day}日 · $value';
    final large = MediaQuery.textScalerOf(context).scale(12) > 16;
    final height = peak > 0 ? 54.0 : 30.0;
    return Tooltip(
      message: message,
      child: Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Container(
              width: 13,
              height: height,
              color: palette.eink
                  ? Colors.white
                  : palette.soft.withValues(alpha: future ? .42 : .85),
              alignment: Alignment.bottomCenter,
              child: total > 0
                  ? SizedBox(
                      height: (height * total / peak).clamp(2.0, height),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Column(
                          verticalDirection: VerticalDirection.up,
                          children: [
                            for (final (i, amount) in amounts.indexed)
                              if (amount > 0)
                                Expanded(
                                  flex: (amount * 60).ceil(),
                                  child: ColoredBox(
                                    color: colors[i],
                                    child: const SizedBox.expand(),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            selected ? (large ? '今' : '今天') : '一二三四五六日'[date.weekday - 1],
            style: TextStyle(
              color: selected ? palette.ink : palette.muted,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              fontSize: 12,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}
