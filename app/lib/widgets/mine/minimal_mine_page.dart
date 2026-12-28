import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../models/reading_stats.dart';
import '../../pages/about_page.dart';
import '../../pages/cached_library_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/reading_statistics_page.dart';
import '../../pages/rss_subscriptions_page.dart';
import '../../pages/settings_page.dart';
import '../home/home_design.dart';
import '../theme_backdrop.dart';
import '../home/home_shelf.dart';
import '../settings/settings_widgets.dart';
import 'classic_mine_top_books.dart';
import 'reading_rank_controls.dart';

void _ignoreRankQuery(String _) {}

void _ignoreRankSort(ReadingRankSort _) {}

/// 极简主题「我的」页：素净画布 + 无阴影分组卡片 + 中性线性图标。
class MinimalMinePage extends StatelessWidget {
  const MinimalMinePage({
    super.key,
    this.recent,
    required this.stats,
    required this.today,
    required this.rank,
    required this.onOpenEntry,
    required this.inDesktopFrame,
  });

  final Widget? recent;
  final ReadingStats stats;
  final DateTime today;
  final List<ReadingRankItem> rank;
  final ClassicMineOpenEntry onOpenEntry;
  final bool inDesktopFrame;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: inDesktopFrame
          ? null
          : AppBar(
              title: const Text('我的'),
              centerTitle: false,
              backgroundColor: palette.canvas,
              surfaceTintColor: Colors.transparent,
              scrolledUnderElevation: 0,
              actions: [
                IconButton(
                  key: const ValueKey('classic-mine-settings'),
                  tooltip: '应用设置',
                  icon: Icon(
                    LucideIcons.settings,
                    size: 20,
                    color: palette.ink,
                  ),
                  onPressed: () => _push(context, const SettingsPage()),
                ),
                const SizedBox(width: 4),
              ],
            ),
      body: ThemeBackdrop(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 920;
            final desktopHeader = inDesktopFrame
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        Text(
                          '我的',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: palette.ink,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          key: const ValueKey('classic-mine-settings'),
                          tooltip: '应用设置',
                          icon: Icon(
                            LucideIcons.settings,
                            size: 20,
                            color: palette.ink,
                          ),
                          onPressed: () => _push(context, const SettingsPage()),
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink();

            final overviewCard = MinimalReadingOverviewCard(
              stats: stats,
              today: today,
            );
            final heatmapCard = MinimalHeatmapCard(stats: stats, today: today);
            final topBooksCard = rank.isEmpty
                ? null
                : MinimalTopBooksCard(
                    rank: rank,
                    onOpen: onOpenEntry,
                    previewCount: wide ? 5 : 3,
                  );
            final toolsCard = SettingsGroupCard(
              indent: 48,
              children: [
                _MinimalMineRow(
                  icon: LucideIcons.rss,
                  title: 'RSS 订阅',
                  onTap: () => _push(context, const RssSubscriptionsPage()),
                ),
                _MinimalMineRow(
                  icon: LucideIcons.chart_bar,
                  title: '阅读统计',
                  onTap: () => _push(context, const ReadingStatisticsPage()),
                ),
                _MinimalMineRow(
                  icon: LucideIcons.hard_drive_download,
                  title: '离线缓存',
                  onTap: () => _showCacheChoices(context),
                ),
                _MinimalMineRow(
                  icon: LucideIcons.archive_restore,
                  title: '备份与导入',
                  onTap: () => _push(context, const LibraryBackupPage()),
                ),
              ],
            );
            final systemCard = SettingsGroupCard(
              indent: 48,
              children: [
                _MinimalMineRow(
                  icon: LucideIcons.settings,
                  title: '应用设置',
                  onTap: () => _push(context, const SettingsPage()),
                ),
                _MinimalMineRow(
                  icon: LucideIcons.info,
                  title: '关于',
                  onTap: () => _push(context, const AboutPage()),
                ),
              ],
            );

            if (wide) {
              return ListView(
                key: const PageStorageKey('my-page-minimal'),
                padding: EdgeInsets.fromLTRB(
                  24,
                  inDesktopFrame ? 16 : 8,
                  24,
                  homeBottomClearance(context),
                ),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          desktopHeader,
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 6,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    overviewCard,
                                    ?recent,
                                    const SizedBox(height: 12),
                                    heatmapCard,
                                    if (topBooksCard != null) ...[
                                      const SizedBox(height: 12),
                                      topBooksCard,
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                flex: 4,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    toolsCard,
                                    const SizedBox(height: 12),
                                    systemCard,
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }

            return ListView(
              key: const PageStorageKey('my-page-minimal'),
              padding: EdgeInsets.fromLTRB(
                16,
                inDesktopFrame ? 16 : 8,
                16,
                homeBottomClearance(context),
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        desktopHeader,
                        overviewCard,
                        ?recent,
                        const SizedBox(height: 12),
                        heatmapCard,
                        if (topBooksCard != null) ...[
                          const SizedBox(height: 12),
                          topBooksCard,
                        ],
                        const SizedBox(height: 12),
                        toolsCard,
                        const SizedBox(height: 12),
                        systemCard,
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class MinimalReadingOverviewCard extends StatelessWidget {
  const MinimalReadingOverviewCard({
    super.key,
    required this.stats,
    required this.today,
    this.showStatsLink = true,
  });

  final ReadingStats stats;
  final DateTime today;
  final bool showStatsLink;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final todayMinutes = stats.minutesOn(today);
    final week = stats.weekMinutes(today);
    final streak = stats.streakDays(today);
    return SurfacePanel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '今日阅读',
                style: TextStyle(fontSize: 12.5, color: palette.muted),
              ),
              if (showStatsLink) ...[
                const Spacer(),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _push(context, const ReadingStatisticsPage()),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '统计详情',
                        style: TextStyle(fontSize: 12.5, color: palette.muted),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        LucideIcons.chevron_right,
                        size: 15,
                        color: palette.muted,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            todayMinutes > 0 ? formatReadingDuration(todayMinutes) : '还没开始',
            key: const ValueKey('mine-today-minutes'),
            style: TextStyle(
              fontSize: 28,
              height: 1.2,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: palette.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 14),
          Divider(height: 1, thickness: 0.6, color: palette.line),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _MetricCell(
                  label: '本周',
                  value: week > 0 ? formatReadingDuration(week) : '0 分钟',
                ),
              ),
              Container(width: 0.6, height: 26, color: palette.line),
              Expanded(
                child: _MetricCell(
                  label: '累计',
                  value: stats.totalMinutes > 0
                      ? formatReadingDuration(stats.totalMinutes)
                      : '0 分钟',
                ),
              ),
              Container(width: 0.6, height: 26, color: palette.line),
              Expanded(
                child: _MetricCell(label: '连续', value: '$streak 天'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetricCell extends StatelessWidget {
  const _MetricCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14.5,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: palette.ink,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 3),
        Text(label, style: TextStyle(fontSize: 11.5, color: palette.muted)),
      ],
    );
  }
}

class MinimalHeatmapCard extends StatefulWidget {
  const MinimalHeatmapCard({
    super.key,
    required this.stats,
    required this.today,
  });

  final ReadingStats stats;
  final DateTime today;

  @override
  State<MinimalHeatmapCard> createState() => _MinimalHeatmapCardState();
}

class _MinimalHeatmapCardState extends State<MinimalHeatmapCard> {
  DateTime? _picked;
  static const _gap = 3.0;
  static const _weekdayLabels = ['一', '', '三', '', '五', '', ''];

  @override
  void didUpdateWidget(MinimalHeatmapCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final today = DateUtils.dateOnly(widget.today);
    final picked = _picked;
    if (picked == null ||
        DateUtils.isSameDay(today, DateUtils.dateOnly(oldWidget.today))) {
      return;
    }
    if (picked.isBefore(readingHeatmapDates(today).first) ||
        picked.isAfter(today)) {
      _picked = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final today = DateUtils.dateOnly(widget.today);
    final dates = readingHeatmapDates(today);
    final shown = _picked ?? today;
    final minutes = widget.stats.minutesOn(shown);
    final duration = minutes > 0 ? formatReadingDuration(minutes) : '未阅读';
    final labelStyle = TextStyle(
      fontSize: 10,
      height: 1.2,
      color: palette.muted,
    );
    final previous = DateTime(shown.year, shown.month, shown.day - 1);
    final next = DateTime(shown.year, shown.month, shown.day + 1);
    final canGoPrevious = !previous.isBefore(dates.first);
    final canGoNext = !next.isAfter(today);

    return SurfacePanel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '阅读热力图',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
              const Spacer(),
              for (final (i, date) in [
                dates.first,
                dates[56],
                dates.last,
              ].indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                Text('${date.month}月', style: labelStyle),
              ],
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              const weekdayWidth = 14.0;
              const labelGap = 6.0;
              const cols = 16;
              final gridAvail = (constraints.maxWidth - weekdayWidth - labelGap)
                  .clamp(120.0, double.infinity);
              final cellSize = ((gridAvail - _gap * (cols - 1)) / cols).clamp(
                10.0,
                24.0,
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: weekdayWidth,
                    child: Column(
                      children: [
                        for (var row = 0; row < 7; row++) ...[
                          if (row > 0) const SizedBox(height: _gap),
                          SizedBox(
                            height: cellSize,
                            child: Center(
                              child: Text(
                                _weekdayLabels[row],
                                style: labelStyle,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: labelGap),
                  Expanded(
                    child: Column(
                      children: [
                        for (var row = 0; row < 7; row++) ...[
                          if (row > 0) const SizedBox(height: _gap),
                          SizedBox(
                            height: cellSize,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                for (var col = 0; col < cols; col++)
                                  _buildCell(
                                    palette,
                                    dates,
                                    col * 7 + row,
                                    today,
                                    shown,
                                    cellSize,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              IconButton(
                tooltip: '前一天',
                visualDensity: VisualDensity.compact,
                onPressed: canGoPrevious
                    ? () => setState(() => _picked = previous)
                    : null,
                icon: Icon(
                  LucideIcons.chevron_left,
                  size: 18,
                  color: canGoPrevious ? palette.muted : palette.line,
                ),
              ),
              Expanded(
                child: Text(
                  '${_minimalDayLabel(shown, today)} · $duration',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
              IconButton(
                tooltip: '后一天',
                visualDensity: VisualDensity.compact,
                onPressed: canGoNext
                    ? () => setState(() => _picked = next)
                    : null,
                icon: Icon(
                  LucideIcons.chevron_right,
                  size: 18,
                  color: canGoNext ? palette.muted : palette.line,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCell(
    HomePalette palette,
    List<DateTime> dates,
    int index,
    DateTime today,
    DateTime shown,
    double size,
  ) {
    final date = dates[index];
    final future = date.isAfter(today);
    final level = future ? 0 : readingHeatLevel(widget.stats.minutesOn(date));
    final heat = palette.eink ? Colors.black : HomePalette.accentOf(context);
    final color = switch (level) {
      1 => heat.withValues(alpha: 0.20),
      2 => heat.withValues(alpha: 0.42),
      3 => heat.withValues(alpha: 0.68),
      4 => heat,
      _ => future || palette.eink ? Colors.transparent : palette.soft,
    };
    final selected = !future && date == shown;
    final outline = palette.eink && level == 0 && !future;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: future ? null : () => setState(() => _picked = date),
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3.5),
            border: selected
                ? Border.all(color: palette.ink, width: 1.2)
                : outline
                ? Border.all(color: Colors.black, width: 0.6)
                : null,
          ),
        ),
      ),
    );
  }
}

String _minimalDayLabel(DateTime day, DateTime today) {
  if (day == today) return '今天';
  if (day == DateTime(today.year, today.month, today.day - 1)) return '昨天';
  return '${day.month}月${day.day}日';
}

class MinimalTopBooksCard extends StatelessWidget {
  const MinimalTopBooksCard({
    super.key,
    required this.rank,
    required this.onOpen,
    required this.previewCount,
    this.query = '',
    this.sort = ReadingRankSort.duration,
    this.onQueryChanged,
    this.onSortChanged,
    this.showControls = false,
  });

  final List<ReadingRankItem> rank;
  final ClassicMineOpenEntry onOpen;
  final int previewCount;
  final String query;
  final ReadingRankSort sort;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<ReadingRankSort>? onSortChanged;
  final bool showControls;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final visible = filterAndSortReadingRank(rank, query: query, sort: sort);
    final visibleCount = visible.length < previewCount
        ? visible.length
        : previewCount;
    return SurfacePanel(
      ink: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(
              children: [
                Text(
                  '读得最多',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.ink,
                  ),
                ),
                const Spacer(),
                if (rank.length > previewCount)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => showClassicMineRankSheet(
                      context,
                      rank,
                      onOpen,
                      query: query,
                      sort: sort,
                      onQueryChanged: onQueryChanged,
                      onSortChanged: onSortChanged,
                      showControls: showControls,
                    ),
                    child: Text(
                      '全部',
                      style: TextStyle(fontSize: 12.5, color: palette.muted),
                    ),
                  ),
              ],
            ),
          ),
          if (showControls)
            ReadingRankControls(
              query: query,
              sort: sort,
              resultCount: visible.length,
              onQueryChanged: onQueryChanged ?? _ignoreRankQuery,
              onSortChanged: onSortChanged ?? _ignoreRankSort,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            ),
          if (rank.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                '读过的书会按时长排在这里',
                style: TextStyle(fontSize: 13, color: palette.muted),
              ),
            )
          else if (visible.isEmpty)
            Padding(
              key: const ValueKey('reading-rank-no-match'),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                '没有匹配的阅读记录',
                style: TextStyle(fontSize: 13, color: palette.muted),
              ),
            )
          else
            for (var i = 0; i < visibleCount; i++) ...[
              if (i > 0) Divider(height: 1, indent: 16, color: palette.line),
              ClassicMineRankRow(
                rank: i + 1,
                item: visible[i],
                onTap: () => onOpen(visible[i].entry),
              ),
            ],
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

class _MinimalMineRow extends StatelessWidget {
  const _MinimalMineRow({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: palette.accentText.withValues(alpha: 0.08),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 20, color: palette.muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  LucideIcons.chevron_right,
                  size: 18,
                  color: palette.eink
                      ? palette.ink
                      : palette.muted.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

void _showCacheChoices(BuildContext context) =>
    _push(context, const CachedLibraryPage());
