import 'package:flutter/material.dart';

import '../../../services/app_theme.dart';
import '../../../services/reader_preferences.dart';
import '../reader_scroll_mode_setting.dart';
import '../reader_theme.dart';
import '../reader_turn_motion.dart';
import 'reader_settings_widgets.dart';
import 'reader_turn_preview.dart';

/// 翻页与滚动跨章共用上游设置行；分页时不显示跨章选项。
class ReaderTurnSettings extends StatelessWidget {
  const ReaderTurnSettings({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ReaderPreferences value;
  final ValueChanged<ReaderPreferences> onChanged;

  @override
  Widget build(BuildContext context) {
    final preset = ReaderSettingsTheme.of(context);
    final paperOverridden = preset != value.themePreset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _turnRow(),
        if (value.pageMode == ReaderPageMode.paged)
          ValueListenableBuilder<bool>(
            valueListenable: einkModeNotifier,
            builder: (context, globalEink, _) {
              final reason = readerTurnMotionSuppressionReason(
                context,
                style: value.pageTurnStyle,
                globalEink: globalEink,
                einkPreset: preset.isEink || value.themePreset.isEink,
                instantSwipe: value.instantSwipeTurn,
              );
              if (reason == null) return const SizedBox.shrink();
              return Padding(
                key: const ValueKey('reader-turn-motion-reason'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(
                  reason,
                  style: TextStyle(
                    color: preset.paletteOf(context).mutedTextColor,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              );
            },
          ),
        ReaderSettingsRow(
          label: '文字方向',
          child: ReaderSettingsChipRow(
            children: [
              ReaderSettingsChip(
                key: const ValueKey('reader-text-layout-horizontal'),
                label: '横排',
                selected:
                    value.textLayoutMode == ReaderTextLayoutMode.horizontal,
                onTap: () => onChanged(
                  value.copyWith(
                    textLayoutMode: ReaderTextLayoutMode.horizontal,
                  ),
                ),
              ),
              ReaderSettingsChip(
                key: const ValueKey('reader-text-layout-vertical'),
                label: '竖排',
                selected: value.textLayoutMode == ReaderTextLayoutMode.vertical,
                onTap: () => onChanged(
                  value.copyWith(textLayoutMode: ReaderTextLayoutMode.vertical),
                ),
              ),
            ],
          ),
        ),
        if (value.textLayoutMode == ReaderTextLayoutMode.vertical)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              '按右至左分列。内嵌表格、代码、固定版 EPUB、RTL 与复杂混排保留原排版；英文字母和数字逐字横转。',
              style: TextStyle(
                color: preset.paletteOf(context).mutedTextColor,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ),
        ReaderSettingsRow(
          label: '特效',
          child: ReaderSettingsChipRow(
            children: [
              for (final style in ReaderPageTurnStyle.shaderStyles)
                ReaderSettingsChip(
                  key: ValueKey('reader-turn-${style.name}'),
                  label: style.label,
                  selected:
                      value.pageMode == ReaderPageMode.paged &&
                      !value.instantSwipeTurn &&
                      value.pageTurnStyle == style,
                  onTap: () => _selectPagedStyle(style),
                ),
            ],
          ),
        ),
        ReaderTurnPreview(
          value: value,
          eink: preset.isEink,
          backgroundColor: paperOverridden ? preset.backgroundColor : null,
          textColor: paperOverridden ? preset.textColor : null,
        ),
        if (value.pageMode == ReaderPageMode.scroll)
          ReaderScrollModeSetting(
            value: value.scrollChapterMode,
            onChanged: (mode) =>
                onChanged(value.copyWith(scrollChapterMode: mode)),
          ),
      ],
    );
  }

  Widget _turnRow() {
    final paged =
        value.pageMode == ReaderPageMode.paged && !value.instantSwipeTurn;
    bool style(ReaderPageTurnStyle style) =>
        paged && value.pageTurnStyle == style;
    return ReaderSettingsRow(
      label: '翻页',
      child: ReaderSettingsChipRow(
        children: [
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-curl'),
            label: '仿真',
            selected: style(ReaderPageTurnStyle.curl),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.curl),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-mode-paged'),
            label: '覆盖',
            selected: style(ReaderPageTurnStyle.cover),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.cover),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-slide'),
            label: '平移',
            selected: style(ReaderPageTurnStyle.slide),
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.slide),
          ),
          // 与偏好设置页的「翻页动画」对齐。墨水屏用户在这一行找不到
          // 无动画入口，只能去别处翻「无动画翻页」开关，反馈见 #524。
          // 选中态不受 instantSwipeTurn 影响：那个开关同样意味着零动画，
          // 此时其余样式 chip 全灭，这一项仍要亮着才对得上现状。
          ReaderSettingsChip(
            key: const ValueKey('reader-turn-none'),
            label: '无动画',
            selected:
                value.pageMode == ReaderPageMode.paged &&
                value.pageTurnStyle == ReaderPageTurnStyle.none,
            onTap: () => _selectPagedStyle(ReaderPageTurnStyle.none),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-mode-scroll'),
            label: '滚动',
            selected: value.pageMode == ReaderPageMode.scroll,
            onTap: () =>
                onChanged(value.copyWith(pageMode: ReaderPageMode.scroll)),
          ),
        ],
      ),
    );
  }

  /// 选具体翻页方式即回到分页模式，并关掉「无动画翻页」的滑动直翻；
  /// 选「无动画」时翻页方式本身就是 none，滑动直翻交回那个开关单独控制。
  void _selectPagedStyle(ReaderPageTurnStyle style) => onChanged(
    value.copyWith(
      pageMode: ReaderPageMode.paged,
      pageTurnStyle: style,
      instantSwipeTurn: false,
    ),
  );
}
