import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../home/home_design.dart';

/// 经典搜索来源的「番茄 | 书旗」两段切换。
///
/// 外框 30 高、内边距 2、圆角 15、[HomePalette.soft] 底；每段 26 高、
/// 水平内边距 10、12.5sp。选中段浅色用 [HomePalette.surface]，深色用
/// [HomePalette.line]，文字 ink、w700；未选中段 muted、w500。
/// 点击区纵向撑满整条范围条，不只限于 26 高的胶囊。
class ClassicSearchSourceSwitch extends StatelessWidget {
  static const double defaultTapHeight = 44;
  static const double trackHeight = 30;
  static const double segmentHeight = 26;

  final bool shuqi;

  /// 点击区高度；传入范围条高度让两段都能在整条上点中。
  final double tapHeight;

  final ValueChanged<bool> onChanged;

  const ClassicSearchSourceSwitch({
    super.key,
    required this.shuqi,
    required this.onChanged,
    this.tapHeight = defaultTapHeight,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    // 默认字号下就是 26 / 30；大字体时随文字长高，避免 12.5sp 被裁掉。
    final segmentHeight = math.max(
      ClassicSearchSourceSwitch.segmentHeight,
      MediaQuery.textScalerOf(context).scale(12.5) * 1.2 + 4,
    );
    final trackHeight = segmentHeight + 4;
    final trackRadius = trackHeight / 2;
    final segmentRadius = segmentHeight / 2;
    return SizedBox(
      height: tapHeight,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: (tapHeight - trackHeight) / 2,
            height: trackHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.soft,
                borderRadius: BorderRadius.circular(trackRadius),
                border: palette.eink
                    ? Border.all(color: palette.line, width: 1)
                    : null,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _segment(
                  palette,
                  key: const Key('search-source-fanqie'),
                  label: '番茄',
                  selected: !shuqi,
                  segmentHeight: segmentHeight,
                  segmentRadius: segmentRadius,
                  onTap: () => onChanged(false),
                ),
                _segment(
                  palette,
                  key: const Key('search-shuqi-source'),
                  label: '书旗',
                  selected: shuqi,
                  segmentHeight: segmentHeight,
                  segmentRadius: segmentRadius,
                  onTap: () => onChanged(true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segment(
    HomePalette palette, {
    required Key key,
    required String label,
    required bool selected,
    required double segmentHeight,
    required double segmentRadius,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(segmentRadius),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        child: SizedBox(
          height: tapHeight,
          child: Center(
            child: Container(
              height: segmentHeight,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? (palette.dark ? palette.line : palette.surface)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(segmentRadius),
                border: selected && palette.eink
                    ? Border.all(color: palette.ink, width: 1)
                    : null,
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? palette.ink : palette.muted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
