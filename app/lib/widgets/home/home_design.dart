import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../services/app_style_tokens.dart';
import '../../services/app_theme.dart';
import '../../services/app_theme_style.dart';
import '../../services/theme_package.dart';

/// Home colours follow the inherited presentation, with device modes first.
class HomePalette {
  static const accent = Color(0xFFEF5038);
  static const accentStrong = Color(0xFFC73D29);
  static Color accentOf(BuildContext context) =>
      HomePalette.of(context).accentFill;
  static double panelRadiusOf(BuildContext context) =>
      AppStyleTokens.of(context).panelRadius;
  static Color accentStrongOf(BuildContext context) => einkModeNotifier.value
      ? Colors.black
      : ThemeColors.of(context)?.accent ?? accentStrong;
  final bool dark;
  final ThemeColors? custom;

  /// E-ink bypasses package colors and uses black on white.
  final bool eink;

  /// OLED 纯黑：画布用纯黑省电，卡片 / 弹层保持近黑，靠描边维持层次。
  /// 只在深色外观下生效（见 [oledActive]），这里的 `&& dark` 是二重保险。
  final bool oled;

  /// Direct callers retain the archive palette unless they opt into classic or minimal.
  final AppThemeStyle style;
  bool get isClassic => style != AppThemeStyle.archive;
  bool get isMinimal => style == AppThemeStyle.minimal;
  bool get isStudy => style == AppThemeStyle.study;
  bool get isArchive => style == AppThemeStyle.archive;

  const HomePalette(
    this.dark, {
    this.eink = false,
    this.oled = false,
    this.style = AppThemeStyle.archive,
    this.custom,
  });

  factory HomePalette.of(BuildContext context) => HomePalette(
    Theme.of(context).brightness == Brightness.dark,
    eink: einkModeNotifier.value,
    oled: oledActive(),
    style: AppStyleTokens.of(context).style,
    custom: ThemeColors.of(context),
  );

  /// 档案纸：2026-11 首页重构后画布取奶白 #F4F3EF，卡面 #FDFCFA。
  /// 极简主题：素净中性浅灰 #F2F3F5 衬托纯白卡片 #FFFFFF，深色用纯炭灰。
  ///
  /// OLED 纯黑只在深色下多出一档：画布给纯黑省电，卡片 / 弹层退回近黑。
  /// 写成逐层判断而非嵌套三元，候选一眼能数清。
  Color get canvas {
    if (eink) return Colors.white;
    if (custom != null) return custom!.background;
    if (oled && dark) return Colors.black;
    if (isMinimal) {
      return dark ? const Color(0xFF111113) : const Color(0xFFF2F3F5);
    }
    if (isStudy) {
      return dark ? const Color(0xFF17191A) : const Color(0xFFF5F1E8);
    }
    if (style == AppThemeStyle.classic) {
      return dark ? const Color(0xFF151517) : const Color(0xFFF6F6F6);
    }
    return dark ? const Color(0xFF191919) : const Color(0xFFF4F3EF);
  }

  Color get surface {
    if (eink) return Colors.white;
    if (custom != null) return custom!.card;
    if (oled && dark) return const Color(0xFF0C0C0E);
    if (isMinimal) return dark ? const Color(0xFF1B1B1E) : Colors.white;
    if (isStudy) {
      return dark ? const Color(0xFF222527) : const Color(0xFFFBF8F2);
    }
    if (style == AppThemeStyle.classic) {
      return dark ? const Color(0xFF242427) : Colors.white;
    }
    return dark ? const Color(0xFF242424) : const Color(0xFFFDFCFA);
  }

  Color get ink => eink
      ? Colors.black
      : custom != null
      ? custom!.text
      : isMinimal
      ? (dark ? const Color(0xFFF4F4F5) : const Color(0xFF111827))
      : isStudy
      ? (dark ? const Color(0xFFEEE9E0) : const Color(0xFF2B2A27))
      : style == AppThemeStyle.classic
      ? (dark ? const Color(0xFFF5F1EB) : const Color(0xFF262522))
      : (dark ? const Color(0xFFF2F2F2) : const Color(0xFF1C1C1B));
  Color get muted => eink
      ? Colors.black
      : custom != null
      ? custom!.muted
      : isMinimal
      ? (dark ? const Color(0xFF9A9AA2) : const Color(0xFF6B7280))
      : isStudy
      ? (dark ? const Color(0xFFA8A39B) : const Color(0xFF75706A))
      : style == AppThemeStyle.classic
      ? (dark ? const Color(0xFFA7A39E) : const Color(0xFF706C66))
      : (dark ? const Color(0xFFB7B7B7) : const Color(0xFF6E6D68));
  Color get accentText =>
      eink ? Colors.black : custom?.accent ?? (dark ? accent : accentStrong);
  Color get accentFill => eink ? Colors.black : custom?.accent ?? accent;
  Color get onAccent => eink ? Colors.white : custom?.onAccent ?? Colors.white;

  Color get soft {
    if (eink) return Colors.white;
    if (custom != null) {
      return Color.alphaBlend(
        custom!.text.withValues(alpha: .05),
        custom!.card,
      );
    }
    if (oled && dark) {
      return isMinimal ? const Color(0xFF17171B) : const Color(0xFF141417);
    }
    if (isMinimal) {
      return dark ? const Color(0xFF252529) : const Color(0xFFEAECEF);
    }
    if (isStudy) {
      return dark ? const Color(0xFF2A2D2F) : const Color(0xFFEEE8DC);
    }
    if (style == AppThemeStyle.classic) {
      return dark ? const Color(0xFF202023) : const Color(0xFFF1EEE9);
    }
    return dark ? const Color(0xFF2D2D2D) : const Color(0xFFECE9E2);
  }

  Color get line {
    if (eink) return Colors.black;
    if (custom != null) return custom!.line;
    if (oled && dark) {
      return isMinimal ? const Color(0xFF27272C) : const Color(0xFF2E2E34);
    }
    if (isMinimal) {
      return dark ? const Color(0xFF2C2C31) : const Color(0xFFE5E7EB);
    }
    if (isStudy) {
      return dark ? const Color(0xFF34383A) : const Color(0xFFE4DDD0);
    }
    if (style == AppThemeStyle.classic) {
      return dark ? const Color(0xFF333336) : const Color(0xFFE8E4DE);
    }
    return dark ? const Color(0xFF3C3C3C) : const Color(0xFFE1DFD8);
  }

  /// 书架背景的方格纸。浅色是极淡的黑格，深色是极淡的白格，墨水屏不画。
  Color get grid => eink || isClassic
      ? Colors.transparent
      : (dark ? const Color(0x06FFFFFF) : const Color(0x06000000));

  /// 细线之上的定位方块：分区标签、选中态都用它。
  Color get mark => eink ? Colors.black : ink;

  /// 官方搜索框底色 `skin_color_search_bar_bg_v2_light` = #FFFFFF
  /// （res/values/colors.xml），暗色下用 surface。
  Color get searchBar => eink
      ? Colors.white
      : custom != null
      ? custom!.card
      : isMinimal
      ? surface
      : (dark ? const Color(0xFF2A2A2E) : const Color(0xFFFFFFFF));

  /// 官方搜索框提示字色 `skin_color_search_bar_text_v3_light` = #66000000。
  Color get searchBarText => eink
      ? Colors.black
      : custom != null
      ? custom!.muted
      : isMinimal
      ? muted
      : (dark ? const Color(0xFF8E8A85) : const Color(0x66000000));

  /// 官方正文次级色 `skin_color_gray_40_light` = **#66000000**（60% 黑）。
  ///
  /// 官方信息层级是「纯黑标题 + 60% 黑正文」两档；此前实现用的是
  /// `#262522` + `#706C66` 两档实色灰，整体偏灰，与官方观感不同。
  /// 暗色下按同一「次级」语义给 60% 白。
  Color get body => eink
      ? Colors.black
      : custom != null
      ? custom!.muted
      : (dark ? const Color(0x99FFFFFF) : const Color(0x66000000));
}

/// 底部弹层（bottom sheet）的底色。
///
/// 深色 / OLED 下换成比画布高一档的 surface：barrier 的黑色叠在纯黑画布
/// 上不会让页面变暗，弹层若仍取 canvas 就和页面连成一片，看不出上缘；
/// 浅色仍用原来的画布色，弹层靠 barrier 变暗区分。
Color homeSheetColor(HomePalette palette) =>
    palette.dark ? palette.surface : palette.canvas;

/// 弹层里成组的卡片：深色下比 [homeSheetColor] 再错一档（字段色），
/// 浅色仍是白卡。
Color homeSheetCardColor(HomePalette palette) =>
    palette.dark ? palette.soft : palette.surface;

/// 弹层上缘的一圈发丝线：OLED 下画布与浮层都是近黑，没有它边界仍不明显。
///
/// 只给深色 / OLED：浅色弹层与奶白画布本来就靠 barrier 区分，多一圈线反而
/// 突兀；墨水屏 `line` 是纯黑，下发了就会在弹层四周描出一圈黑边。
RoundedRectangleBorder homeSheetShape(HomePalette palette, {double top = 24}) =>
    RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(top)),
      side: palette.dark
          ? BorderSide(color: palette.line.withValues(alpha: 0.8), width: 0.8)
          : BorderSide.none,
    );

/// Pointer, keyboard and accessibility activation share the same action.
/// The spring settles after interaction; no idle animation is scheduled.
class HomePressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;

  /// 长按动作（可空）。听书页用它在倍速项上做「锁定倍速」。
  final VoidCallback? onLongPress;
  final BorderRadius borderRadius;
  final String? semanticLabel;

  const HomePressable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.semanticLabel,
  });

  @override
  State<HomePressable> createState() => _HomePressableState();
}

class _HomePressableState extends State<HomePressable>
    with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);

  void _press(bool pressed) {
    if (einkModeNotifier.value || MediaQuery.disableAnimationsOf(context)) {
      _scale.stop();
      _scale.value = 1;
      return;
    }
    _scale.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 420, damping: 30),
        _scale.value,
        pressed ? 0.972 : 1,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _scale,
    builder: (context, child) =>
        Transform.scale(scale: _scale.value, child: child),
    child: Semantics(
      label: widget.semanticLabel,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onTapDown: (_) => _press(true),
          onTapUp: (_) => _press(false),
          onTapCancel: () => _press(false),
          borderRadius: widget.borderRadius,
          splashColor: HomePalette.accentOf(context).withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: widget.child,
        ),
      ),
    ),
  );
}

/// Fades and lifts a newly arrived child into place.
///
/// The fade costs an [Opacity] layer for as long as it runs, and a sliver
/// disposes the children that leave its cache extent, so a child that is
/// re-mounted by scrolling back up the feed must opt out ([animate] false) or
/// every scroll past the first screenful replays a layer per card.
class HomeEntrance extends StatelessWidget {
  final int index;
  final bool animate;
  final Widget child;

  const HomeEntrance({
    super.key,
    this.index = 0,
    this.animate = true,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + index.clamp(0, 5) * 45),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, value, child) => Transform.translate(
        offset: Offset(0, 18 * (1 - value)),
        child: child,
      ),
    );
  }
}
