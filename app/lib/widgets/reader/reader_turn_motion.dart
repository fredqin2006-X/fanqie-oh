import 'package:flutter/widgets.dart';

import '../../services/reader_preferences.dart';

const readerTurnDuration = Duration(milliseconds: 300);

/// Once a horizontal drag has picked a neighbour, all renderers use the same
/// page-relative distance. Measure a reversal from the most recent extreme
/// so several subpixel samples count just as much as one larger move.
class ReaderTurnDrag {
  ReaderTurnDrag({
    required this.startX,
    required this.direction,
    required this.width,
  }) : assert(width > 0),
       assert(direction == 1 || direction == -1);

  final double startX;
  final int direction;
  final double width;
  double _extreme = 0;
  double _distance = 0;
  bool _retreating = false;

  double get distance => _distance;
  double get progress => _distance / width;
  bool get advances => !_retreating && _distance > 0;

  void update(double x) {
    _distance = ((startX - x) * direction).clamp(0.0, width);
    final change = _distance - _extreme;
    if ((_retreating ? change < 0 : change > 0) || change.abs() > 2) {
      _extreme = _distance;
      _retreating = change < 0;
    }
  }
}

/// Resolve display policy without rewriting the user's saved animation.
///
/// 用户显式选择的翻页方式（仿真/覆盖/平移，以及水墨消散等）照常生效：
/// 系统的无障碍浏览、关闭动画、减弱动态效果只影响菜单/浮层等装饰性动效，
/// 不再降级正文翻页。只有墨水屏模式（全局或墨水屏纸色）与“点击立即翻页”
/// 保持零动画。
ReaderPageTurnStyle effectiveReaderTurnStyle(
  BuildContext context, {
  required ReaderPageTurnStyle style,
  bool eink = false,
  bool instantSwipe = false,
}) => eink || instantSwipe ? ReaderPageTurnStyle.none : style;

/// Explains why a non-instant saved [style] is currently downgraded to a hard
/// cut, so settings UIs do not silently ignore the user's choice.
///
/// 仅墨水屏模式会停用翻页动效；系统动效偏好不会降级显式选择的翻页方式。
String? readerTurnMotionSuppressionReason(
  BuildContext context, {
  required ReaderPageTurnStyle style,
  bool globalEink = false,
  bool einkPreset = false,
  bool instantSwipe = false,
}) {
  if (instantSwipe || style == ReaderPageTurnStyle.none) return null;
  if (globalEink) {
    return '全局墨水屏模式已开启，翻页动效已强制停用';
  }
  if (einkPreset) {
    return '当前使用墨水屏纸色，翻页动效已停用，切换其他纸色即可恢复';
  }
  return null;
}
