import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../home/home_design.dart';
import '../home/home_shelf.dart';
import 'classic_search_source_switch.dart';

/// 经典搜索页的范围条：清爽文字频道签 + 尾缘渐隐 + 来源切换。
///
/// 这是固定顶栏的第二层（第一层是 AppBar 里合体的书源 + 搜索框）。频道签
/// 采用与经典首页一致的纯文字 + 底部短指示条样式，去掉未选中态的灰底胶囊，
/// 避免与下方的搜索历史胶囊视觉堆叠；尾缘 20dp 渐隐后接一根 1×16 竖线，
/// 再往右是固定的「番茄 | 书旗」两段切换，底缘以发丝线与内容区分层。
/// 选中书旗时频道签降到 0.38 透明度并停止响应点击，退出书旗只能点「番茄」。
class ClassicSearchScopeBar extends StatelessWidget {
  static const double fadeWidth = 20;
  static const double indicatorWidth = 16;
  static const double indicatorHeight = 2.5;

  final List<String> categories;
  final int selectedIndex;
  final bool shuqi;
  final ValueChanged<int> onSelectCategory;
  final ValueChanged<bool> onSelectSource;

  const ClassicSearchScopeBar({
    super.key,
    required this.categories,
    required this.selectedIndex,
    required this.shuqi,
    required this.onSelectCategory,
    required this.onSelectSource,
  });

  /// 范围条高度：44dp 起，随字体缩放长大，大字号不裁切。
  static double heightFor(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final scale = scaler.scale(14) / 14;
    return math.max(44, 44 + (scale - 1).clamp(0.0, 2.0) * 16);
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final height = heightFor(context);
    final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(
            color: palette.line.withValues(alpha: palette.eink ? 1 : 0.75),
            width: palette.eink ? 1 : 0.6,
          ),
        ),
      ),
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            Expanded(child: _categories(context, palette, height, duration)),
            Container(width: 1, height: 16, color: palette.line),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 10,
                end: homeGutter,
              ),
              child: ClassicSearchSourceSwitch(
                shuqi: shuqi,
                tapHeight: height,
                onChanged: onSelectSource,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _categories(
    BuildContext context,
    HomePalette palette,
    double height,
    Duration duration,
  ) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final list = ListView(
      key: const Key('search-category-tabs'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.only(
        start: homeGutter - 8,
        end: homeGutter - 4,
      ),
      children: [
        for (var index = 0; index < categories.length; index++)
          _tab(palette, index, height, duration),
      ],
    );
    return IgnorePointer(
      ignoring: shuqi,
      child: Opacity(
        opacity: shuqi ? 0.38 : 1,
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            // 尾缘 20dp 渐隐；内容宽度不足 20dp 时保持不透明，兼容 RTL。
            final fadeStart = bounds.width > fadeWidth
                ? (bounds.width - fadeWidth) / bounds.width
                : 1.0;
            return LinearGradient(
              begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
              end: rtl ? Alignment.centerLeft : Alignment.centerRight,
              colors: const [Colors.black, Colors.black, Colors.transparent],
              stops: [0, fadeStart, 1],
            ).createShader(bounds);
          },
          child: list,
        ),
      ),
    );
  }

  Widget _tab(
    HomePalette palette,
    int index,
    double height,
    Duration duration,
  ) {
    final category = categories[index];
    final isSelected = !shuqi && index == selectedIndex;
    return Semantics(
      button: true,
      selected: isSelected,
      onTap: () => onSelectCategory(index),
      child: InkWell(
        onTap: () => onSelectCategory(index),
        borderRadius: BorderRadius.circular(10),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44),
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontSize: isSelected ? 14 : 13.5,
                      height: 1.2,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: isSelected ? palette.ink : palette.muted,
                    ),
                    child: Text(category, maxLines: 1),
                  ),
                  Positioned(
                    bottom: 5,
                    child: AnimatedContainer(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      width: isSelected ? indicatorWidth : 0,
                      height: indicatorHeight,
                      decoration: BoxDecoration(
                        color: isSelected ? palette.ink : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
