import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../app_ui/app_ui_scope.dart';
import '../home/home_design.dart';

/// 播放设置面板顶部的三列快捷卡：语速 / 定时 / 音色。
///
/// 对应官方 `bik.xml`/`bil.xml` 的三项高频入口（`dh` 语速、`di` 定时、
/// `aag` 音色），横向三等分排布以压低面板总高度；非默认态（倍速非 1x 或
/// 定时已开启）用强调色描边与底 tint 突出，墨水屏自动退化为纯黑白。
class AudioQuickRows extends StatelessWidget {
  /// 当前倍速，例如 `1.25x`。
  final String rateLabel;

  /// 定时状态文案，例如 `未开启` / `剩余本章` / `剩余播放 14:59`。
  final String timerLabel;

  /// 当前音色名。
  final String toneLabel;

  /// 是否处于非默认倍速；缺省按 `rateLabel != '1x'` 判定。
  final bool? rateActive;

  /// 是否已开启睡眠定时；缺省按 `timerLabel != '未开启'` 判定。
  final bool? timerActive;

  final VoidCallback onRate;
  final VoidCallback onTimer;
  final VoidCallback onTone;

  const AudioQuickRows({
    super.key,
    required this.rateLabel,
    required this.timerLabel,
    required this.toneLabel,
    this.rateActive,
    this.timerActive,
    required this.onRate,
    required this.onTimer,
    required this.onTone,
  });

  static double cardRadiusOf(BuildContext context, HomePalette palette) {
    if (palette.custom != null) {
      return HomePalette.panelRadiusOf(context).clamp(8.0, 16.0);
    }
    if (palette.isArchive && AppUiScope.isAvailable(context)) {
      return 8.0;
    }
    return 14.0;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final radius = cardRadiusOf(context, palette);
    final isRateActive = rateActive ?? rateLabel != '1x';
    final isTimerActive = timerActive ?? timerLabel != '未开启';

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _QuickTile(
              key: const Key('audio_more_rate'),
              palette: palette,
              radius: radius,
              icon: LucideIcons.gauge,
              title: '语速',
              value: rateLabel,
              active: isRateActive,
              onTap: onRate,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _QuickTile(
              key: const Key('audio_more_timer'),
              palette: palette,
              radius: radius,
              icon: LucideIcons.alarm_clock,
              title: '定时',
              value: timerLabel,
              active: isTimerActive,
              onTap: onTimer,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _QuickTile(
              key: const Key('audio_more_tone'),
              palette: palette,
              radius: radius,
              icon: LucideIcons.audio_lines,
              title: '音色',
              value: toneLabel,
              active: false,
              onTap: onTone,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    super.key,
    required this.palette,
    required this.radius,
    required this.icon,
    required this.title,
    required this.value,
    required this.active,
    required this.onTap,
  });

  final HomePalette palette;
  final double radius;
  final IconData icon;
  final String title;
  final String value;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final baseCard = homeSheetCardColor(palette);
    final fill = active && !palette.eink
        ? Color.alphaBlend(
            palette.accentFill.withValues(alpha: palette.dark ? 0.14 : 0.08),
            baseCard,
          )
        : baseCard;
    final borderColor = palette.eink
        ? Colors.black
        : active
        ? palette.accentText.withValues(alpha: palette.dark ? 0.45 : 0.35)
        : palette.line.withValues(alpha: 0.7);
    final borderWidth = palette.eink ? (active ? 1.4 : 0.8) : 0.8;
    final iconColor = active ? palette.accentText : palette.ink;
    final valueColor = active ? palette.accentText : palette.muted;

    return Semantics(
      button: true,
      label: '$title，$value',
      child: Material(
        color: fill,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: borderColor, width: borderWidth),
        ),
        child: InkWell(
          onTap: onTap,
          splashColor: palette.accentText.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20, color: iconColor),
                const SizedBox(height: 7),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    height: 1.25,
                    color: valueColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 把睡眠定时状态翻成官方口径的文案。
///
/// 官方 `doc` = 「剩余本章」、`dod` = 「剩余播放」：前者是不计时长的「听完本章」，
/// 后者是分钟档的剩余时间。
String sleepTimerLabel({required int? chapters, required Duration? remaining}) {
  if (chapters == 1) return '剩余本章';
  if (chapters != null) return '剩余 $chapters 章';
  if (remaining == null) return '未开启';
  final total = remaining.inSeconds;
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '剩余播放 ${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}
