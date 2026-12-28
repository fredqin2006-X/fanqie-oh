import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/reader_config_values.dart';
import '../../services/reader_device.dart';
import '../../services/reader_preferences.dart';
import 'reader_rule_rendering.dart';
import 'reader_theme.dart';

bool readerHasConfiguredTips(ReaderConfigValues style) =>
    style.flag('tipsConfigured');

const readerTipLabels = <int, String>{
  0: '空白',
  7: '书名',
  1: '章节名',
  2: '时间',
  3: '电池',
  10: '电量百分比',
  4: '本章页码',
  5: '全书进度百分比',
  11: '章节进度',
  6: '页码和进度',
  8: '时间和电池',
  9: '时间和电量百分比',
};

/// Placed outside the text viewport so both images and text affect pagination.
/// The caller retains ownership of the player and passes its existing control.
class ReaderConfigurableTips extends StatelessWidget {
  const ReaderConfigurableTips({
    super.key,
    required this.style,
    required this.header,
    required this.preset,
    required this.status,
    required this.bookTitle,
    required this.chapterTitle,
    required this.progress,
    required this.chapterIndex,
    required this.chapterCount,
    this.pageIndex,
    this.pageCount,
    this.playerControl,
    this.onBack,
    this.showProgress = true,
  });

  final ReaderConfigValues style;
  final bool header;
  final ReaderThemePreset preset;
  final ReaderDeviceStatus status;
  final String bookTitle;
  final String chapterTitle;
  final double progress;
  final int chapterIndex;
  final int chapterCount;
  final int? pageIndex;
  final int? pageCount;
  final Widget? playerControl;
  final VoidCallback? onBack;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    final area = header ? 'header' : 'footer';
    final enabled = header
        ? style.integer('headerMode', 2) == 1
        : style.integer('footerMode') == 0;
    final image = style.text('${area}Image');
    final hasImage = style.flag('${area}ImageEnabled') && image.isNotEmpty;
    final showPlayer = !header && playerControl != null;
    if (!enabled && !hasImage && !showPlayer) return const SizedBox.shrink();
    final color = readerRuleColor(
      style.values['tipColor'],
      preset.paletteOf(context).mutedTextColor,
    );
    final resolvedColor = style.integer('tipColor') == 0
        ? preset.paletteOf(context).mutedTextColor
        : color;
    final dividerValue = style.integer('tipDividerColor', -1);
    final divider = dividerValue == -1
        ? preset.paletteOf(context).borderColor
        : dividerValue == 0
        ? preset.paletteOf(context).textColor
        : Color(dividerValue);
    final prefix = header ? 'tipHeader' : 'tipFooter';
    final slots = [
      style.integer('${prefix}Left', header ? 2 : 1),
      style.integer('${prefix}Middle'),
      style.integer('${prefix}Right', header ? 3 : 6),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasImage)
          LayoutBuilder(
            builder: (context, constraints) {
              final width = style.number('${area}ImageWidth');
              final height = style.number('${area}ImageHeight');
              final ratioHeight = width > 0 && height > 0
                  ? constraints.maxWidth * height / width
                  : 64.0;
              final imageHeight = ratioHeight.clamp(
                1.0,
                MediaQuery.sizeOf(context).height * .3,
              );
              return SizedBox(
                width: double.infinity,
                height: imageHeight,
                child: Image.file(
                  File(image),
                  fit: BoxFit.contain,
                  errorBuilder: (_, error, _) => Semantics(
                    label: '${header ? '页眉' : '页脚'}图片加载失败：$error',
                    child: Center(
                      child: Text(
                        '${header ? '页眉' : '页脚'}图片加载失败，请重新选择',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: preset.paletteOf(context).mutedTextColor,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        if (enabled)
          Container(
            decoration: BoxDecoration(
              border:
                  style.flag(
                    header ? 'showHeaderLine' : 'showFooterLine',
                    !header,
                  )
                  ? header
                        ? Border(bottom: BorderSide(color: divider))
                        : Border(top: BorderSide(color: divider))
                  : null,
            ),
            padding: EdgeInsets.fromLTRB(
              style.number('${area}PaddingLeft', 16).clamp(0, 100),
              style.number('${area}PaddingTop', header ? 0 : 6).clamp(0, 100),
              style.number('${area}PaddingRight', 16).clamp(0, 100),
              style
                  .number('${area}PaddingBottom', header ? 0 : 6)
                  .clamp(0, 100),
            ),
            child: DefaultTextStyle(
              style: TextStyle(color: resolvedColor, fontSize: 12, height: 1.4),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              child: Row(
                children: [
                  if (header && style.flag('showHeaderBackButton'))
                    SizedBox(
                      width: 36,
                      height: 32,
                      child: IconButton(
                        tooltip: '返回',
                        padding: EdgeInsets.zero,
                        iconSize: 20,
                        onPressed: onBack,
                        color: resolvedColor,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    ),
                  for (var i = 0; i < 3; i++)
                    Expanded(
                      child: Align(
                        alignment: [
                          Alignment.centerLeft,
                          Alignment.center,
                          Alignment.centerRight,
                        ][i],
                        child: Visibility(
                          visible:
                              showProgress || !{4, 5, 6, 11}.contains(slots[i]),
                          maintainSize: true,
                          maintainState: true,
                          maintainAnimation: true,
                          child: _slot(slots[i], resolvedColor),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (showPlayer)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(0, MediaQuery.sizeOf(context).width - 32),
              ),
              child: playerControl,
            ),
          ),
      ],
    );
  }

  Widget _slot(int value, Color color) {
    final time =
        '${status.time.hour.toString().padLeft(2, '0')}:${status.time.minute.toString().padLeft(2, '0')}';
    final percentage = '${(progress.clamp(0, 1) * 100).toStringAsFixed(1)}%';
    final pages =
        '${pageIndex == null ? '—' : pageIndex! + 1}/${pageCount ?? '—'}';
    Widget battery({bool percentage = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          status.charging ? Icons.battery_charging_full : Icons.battery_full,
          size: 16,
          color: color,
        ),
        if (percentage)
          Flexible(
            child: Text(status.battery == null ? '—' : '${status.battery}%'),
          ),
      ],
    );
    return switch (value) {
      7 => Text(bookTitle),
      1 => Text(chapterTitle),
      2 => Text(time),
      3 => battery(),
      10 => battery(percentage: true),
      4 => Text(pages),
      5 => Text(percentage),
      11 => Text('${chapterIndex + 1}/$chapterCount'),
      6 => Text('$pages · $percentage'),
      8 || 9 => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text(time)),
          const SizedBox(width: 4),
          Flexible(child: battery(percentage: value == 9)),
        ],
      ),
      _ => const Text(' '),
    };
  }
}
