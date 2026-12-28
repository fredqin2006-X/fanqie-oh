import 'package:flutter/material.dart';

import '../home/home_back_button.dart';
import '../home/home_design.dart';

/// 顶栏高度（含上下 4dp 内边距）：版式稿 `.bar` 的 44dp 内容盒 + 上下各 4dp。
///
/// 页面用它算顶部色带高度（安全区顶 + 本值），色带正好在顶栏下缘淡出。
const double seriesDetailTopBarHeight = 52;

/// 顶栏：左侧返回箭头，卡片风格下居中显示页标题。
class SeriesDetailTopBar extends StatelessWidget {
  const SeriesDetailTopBar({super.key, required this.onBack, this.title});

  final VoidCallback onBack;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SizedBox(
      key: const ValueKey('series-detail-topbar'),
      height: seriesDetailTopBarHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: HomeBackButton(
                key: const ValueKey('series-detail-back'),
                onPressed: onBack,
              ),
            ),
            if (title != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 48),
                child: Text(
                  title!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
