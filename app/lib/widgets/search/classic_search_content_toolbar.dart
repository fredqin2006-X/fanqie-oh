import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/search_filters.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 经典搜索内容区的第一行工具条：合并收起的「筛选」入口 + 已选摘要 + 视图切换。
///
/// 它属于内容区而不是固定顶栏，会随发现区 / 结果一起滚动。默认收起为单行，
/// 避免评分、状态、字数三组筛选在初始页直接铺开；展开后以一张分组卡片统一
/// 提供评分 / 状态 / 字数筛选与一键重置。书旗来源没有上游评分与二次筛选，
/// 左侧显示一行 12sp 的说明文字。
class ClassicSearchContentToolbar extends StatelessWidget {
  static const double height = 40;

  static const scoreOptions = <(double, String)>[
    (0, '评分不限'),
    (8, '8 分及以上'),
    (9, '9 分及以上'),
  ];

  static String scoreLabelFor(double value) {
    for (final (threshold, label) in scoreOptions) {
      if (threshold == value) return label;
    }
    return '${value.toStringAsFixed(0)} 分及以上';
  }

  static const statusLabels = <int, String>{
    -1: '状态不限',
    0: '已完结',
    1: '连载中',
    4: '已停更',
  };

  static const wordLabels = <int, String>{
    0: '字数不限',
    1: '30 万字以下',
    2: '30–100 万字',
    3: '100–300 万字',
    4: '300 万字以上',
  };

  final bool shuqi;
  final bool filtersEnabled;
  final double minimumScore;
  final ValueChanged<double> onMinimumScore;
  final SearchFilters filters;
  final ValueChanged<SearchFilters> onFiltersChanged;
  final VoidCallback onResetFilters;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final bool listView;
  final VoidCallback onToggleLayout;

  /// 「筛选已加载结果…」提示只在结果态且评分阈值生效、面板收起时跟在工具条下面。
  final bool showRatingHint;

  const ClassicSearchContentToolbar({
    super.key,
    required this.shuqi,
    required this.filtersEnabled,
    required this.minimumScore,
    required this.onMinimumScore,
    required this.filters,
    required this.onFiltersChanged,
    required this.onResetFilters,
    required this.expanded,
    required this.onToggleExpanded,
    required this.listView,
    required this.onToggleLayout,
    this.showRatingHint = false,
  });

  bool get _canFilter => !shuqi && filtersEnabled;

  int get _activeCount {
    if (!_canFilter) return 0;
    var count = 0;
    if (minimumScore > 0) count++;
    if (filters.status >= 0) count++;
    if (filters.wordCount > 0) count++;
    if (filters.tag != null && filters.tag!.isNotEmpty) count++;
    return count;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final activeCount = _activeCount;
    final showPanel = _canFilter && expanded;
    final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: homeGutter,
            end: homeGutter - 8,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: height),
            child: Row(
              children: [
                if (shuqi)
                  Expanded(
                    child: Text(
                      '书旗来源暂不提供评分',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.2,
                        color: palette.muted,
                      ),
                    ),
                  )
                else if (filtersEnabled)
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _filterToggleButton(
                            palette,
                            activeCount: activeCount,
                            expanded: expanded,
                          ),
                          if (!expanded && activeCount > 0) ...[
                            if (filters.tag != null && filters.tag!.isNotEmpty)
                              _activeChip(
                                palette,
                                key: const Key('search-active-filter-tag'),
                                label: '分类:${filters.tag}',
                                onRemove: () => onFiltersChanged(
                                  filters.copyWith(clearTag: true),
                                ),
                              ),
                            if (minimumScore > 0)
                              _activeChip(
                                palette,
                                key: const Key('search-active-filter-score'),
                                label: scoreLabelFor(minimumScore),
                                onRemove: () => onMinimumScore(0),
                              ),
                            if (filters.status >= 0)
                              _activeChip(
                                palette,
                                key: const Key('search-active-filter-status'),
                                label: statusLabels[filters.status] ?? '',
                                onRemove: () => onFiltersChanged(
                                  filters.copyWith(status: -1),
                                ),
                              ),
                            if (filters.wordCount > 0)
                              _activeChip(
                                palette,
                                key: const Key('search-active-filter-words'),
                                label: wordLabels[filters.wordCount] ?? '',
                                onRemove: () => onFiltersChanged(
                                  filters.copyWith(wordCount: 0),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  )
                else
                  const Spacer(),
                IconButton(
                  key: const Key('search-layout-toggle'),
                  tooltip: listView ? '切换为封面视图' : '切换为无封面列表',
                  onPressed: onToggleLayout,
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  color: palette.muted,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(height, height),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    listView ? LucideIcons.layout_grid : LucideIcons.list,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: duration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: showPanel
              ? _filterPanel(palette, activeCount: activeCount)
              : const SizedBox.shrink(),
        ),
        if (showRatingHint && !showPanel && _canFilter)
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: homeGutter,
              end: homeGutter,
              bottom: 6,
            ),
            child: Text(
              '筛选已加载结果，未评分作品不计入；可继续加载更多。',
              style: TextStyle(fontSize: 11.5, color: palette.muted),
            ),
          ),
      ],
    );
  }

  Widget _filterToggleButton(
    HomePalette palette, {
    required int activeCount,
    required bool expanded,
  }) {
    final highlighted = expanded || activeCount > 0;
    final label = activeCount > 0 ? '筛选 · $activeCount' : '筛选';
    final foreground = highlighted ? palette.accentText : palette.muted;
    final fill = highlighted
        ? (palette.eink
              ? palette.surface
              : palette.accentText.withValues(
                  alpha: palette.dark ? 0.16 : 0.10,
                ))
        : Colors.transparent;
    return Semantics(
      button: true,
      toggled: expanded,
      label: expanded ? '收起筛选条件' : '展开筛选条件',
      onTap: onToggleExpanded,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('search-filter-toggle'),
        onTap: onToggleExpanded,
        borderRadius: BorderRadius.circular(14),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: height),
          child: Center(
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: highlighted ? 10 : 4,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: fill,
                borderRadius: BorderRadius.circular(14),
                border: highlighted && palette.eink
                    ? Border.all(color: palette.ink, width: 1)
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.sliders_horizontal,
                    size: 13.5,
                    color: foreground,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.2,
                      fontWeight: highlighted
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    expanded
                        ? LucideIcons.chevron_up
                        : LucideIcons.chevron_down,
                    size: 13,
                    color: foreground,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _activeChip(
    HomePalette palette, {
    required Key key,
    required String label,
    required VoidCallback onRemove,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: Semantics(
        button: true,
        label: '移除筛选 $label',
        onTap: onRemove,
        child: InkWell(
          key: key,
          onTap: onRemove,
          borderRadius: BorderRadius.circular(13),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: palette.soft,
              borderRadius: BorderRadius.circular(13),
              border: palette.eink
                  ? Border.all(color: palette.line, width: 1)
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(LucideIcons.x, size: 11, color: palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterPanel(HomePalette palette, {required int activeCount}) {
    return Container(
      key: const Key('search-filter-panel'),
      margin: const EdgeInsets.fromLTRB(homeGutter, 2, homeGutter, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line, width: palette.eink ? 1 : 0.7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (filters.tag != null && filters.tag!.isNotEmpty) ...[
            _filterGroup(
              palette,
              title: '分类',
              children: [
                _panelOption(
                  palette,
                  label: '${filters.tag} ×',
                  selected: true,
                  onTap: () =>
                      onFiltersChanged(filters.copyWith(clearTag: true)),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          _filterGroup(
            palette,
            title: '评分',
            children: [
              for (final (threshold, label) in scoreOptions)
                _panelOption(
                  palette,
                  label: label,
                  selected: minimumScore == threshold,
                  onTap: () => onMinimumScore(threshold),
                ),
            ],
          ),
          const SizedBox(height: 8),
          _filterGroup(
            palette,
            title: '状态',
            children: [
              for (final entry in statusLabels.entries)
                _panelOption(
                  palette,
                  label: entry.value,
                  selected: filters.status == entry.key,
                  onTap: () =>
                      onFiltersChanged(filters.copyWith(status: entry.key)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          _filterGroup(
            palette,
            title: '字数',
            children: [
              for (final entry in wordLabels.entries)
                _panelOption(
                  palette,
                  label: entry.value,
                  selected: filters.wordCount == entry.key,
                  onTap: () =>
                      onFiltersChanged(filters.copyWith(wordCount: entry.key)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(
            height: 1,
            thickness: palette.eink ? 1 : 0.6,
            color: palette.line,
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '筛选作用于已加载结果，未评分作品不计入',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
                    color: palette.muted,
                  ),
                ),
              ),
              if (activeCount > 0)
                TextButton(
                  key: const Key('search-filter-reset'),
                  onPressed: onResetFilters,
                  style: TextButton.styleFrom(
                    foregroundColor: palette.accentText,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '重置',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filterGroup(
    HomePalette palette, {
    required String title,
    required List<Widget> children,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: SizedBox(
            width: 34,
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                fontWeight: FontWeight.w500,
                color: palette.muted,
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: children)),
      ],
    );
  }

  Widget _panelOption(
    HomePalette palette, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? palette.ink : palette.soft,
            borderRadius: BorderRadius.circular(14),
            border: palette.eink
                ? Border.all(
                    color: selected ? palette.ink : palette.line,
                    width: 1,
                  )
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? palette.canvas : palette.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// 按作品 ID 查找命中后的提示行；只在结果态出现，随内容一起滚动。
class ClassicSearchIdLookupHint extends StatelessWidget {
  /// 「按关键词搜索」要用输入框里的当前文字，调用方直接传入当前文本。
  final VoidCallback onKeywordSearch;

  const ClassicSearchIdLookupHint({super.key, required this.onKeywordSearch});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 2, homeGutter, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '按作品 ID 查找',
              style: TextStyle(fontSize: 12, height: 1.2, color: palette.muted),
            ),
          ),
          TextButton(
            onPressed: onKeywordSearch,
            style: TextButton.styleFrom(
              foregroundColor: palette.accentText,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '按关键词搜索',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
