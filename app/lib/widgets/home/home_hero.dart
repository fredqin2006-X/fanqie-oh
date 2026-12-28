import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/search_discovery.dart';
import 'home_design.dart';

/// 官方书城顶栏（`res/layout/alx.xml` 的 `fua` 搜索行）。
///
/// 2026-12 首页重做后不再逐像素对齐官方：默认书源时只保留搜索与分类两个
/// 独立表面，外部书源激活时才在左侧显示当前书源入口；三者统一 44dp 高、
/// 16dp 圆角，搜索框用强调色放大镜作为视觉主入口。下面是官方的原尺寸，
/// 留作对照（文案与热搜轮换仍与官方一致）。
///
/// 官方在这一层是一条 51dp 的搜索行：`SearchWordDisplayView`（`h21`）占
/// 剩余宽度，左 16dp 右 16dp；右上角是「分类」入口 `i_y`（默认 gone，由
/// AB 位 `hasCategoryTab()==false` 时打开）——14dp 分类图 + 2dp 间隔 +
/// 14sp「分类」，高 `zl`=36dp，左右 padding 10dp，圆角 8dp 的白色底
/// （`skin_bg_top_right_holder_light` = `skin_color_search_bar_bg_v2_light`）。
///
/// 搜索框本体（`c5e.xml`）：36dp 高、6dp 圆角、白底；左侧 11dp 放大镜。
/// 官方框内的「识剧」图文入口（`search_image_icon_container`）按用户决定
/// 不做（2026-10-24，链路未接入），已删除。框内文案由 `search/cue/v` 的
/// 热搜词驱动（`SearchWordDisplayView` + `VerticalFlipper`，间隔取响应的
/// `rotate_interval_ms`）；没有词时回退静态提示语 `@string/duw`。
class HomeHero extends StatefulWidget {
  static const double searchBarHeight = 44;
  static const double searchBarRadius = 16;
  static const searchBarVerticalInsets = EdgeInsets.only(top: 10, bottom: 8);

  /// 搜索行在宽屏上的最大宽度。手机与平板永远吃不满这一档，只有桌面需要
  /// 它兜住：没有上限时窗口多宽、那条空胶囊就多宽，「分类」被挤到最右。
  /// 1120 ≈ 默认窗口的六列书卡宽（6×186 + 5×12 ≈ 1176，取整收一点），
  /// 左端与网格、分区头同一条 16dp 竖线。
  static const double maxToolbarWidth = 1120;

  static const String searchHint = '请输入书名或作者名';

  /// 官方 `@string/gl`。
  static const String categoryLabel = '分类';

  /// 左上角入口（如书源切换胶囊）。null 时不占位。
  final Widget? leading;

  final VoidCallback onSearch;

  /// 右上角「分类」入口。null 时不占位（与官方 `i_y` gone 一致）。
  final VoidCallback? onCategory;

  /// 搜索框热搜词（`/api/v1/search/cue`）。null 表示不接入——测试与离线
  /// 场景框内保持静态提示语；拉取失败同样回退静态提示语。
  final Future<SearchCue> Function()? cueLoader;

  const HomeHero({
    super.key,
    this.leading,
    required this.onSearch,
    this.onCategory,
    this.cueLoader,
  });

  @override
  State<HomeHero> createState() => _HomeHeroState();
}

class _HomeHeroState extends State<HomeHero> {
  List<String> _words = const [];
  int _index = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final loader = widget.cueLoader;
    if (loader == null) return;
    // 热搜词是锦上添花：loader 同步或异步失败都不能波及页面，框内保持
    // 静态提示语即可。
    Future<SearchCue> future;
    try {
      future = loader();
    } catch (_) {
      return;
    }
    future
        .then((cue) {
          if (!mounted || cue.isEmpty) return;
          setState(() => _words = cue.words);
          _startRotation(cue.rotateIntervalMs);
        })
        .catchError((_) {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startRotation(int intervalMs) {
    // 官方 `VerticalFlipper` 也只在多于一条时有翻页的意义。
    if (_words.length < 2) return;
    _timer = Timer.periodic(Duration(milliseconds: intervalMs), (_) {
      // 页面切走（IndexedStack 里未选中）时暂停轮换，回来后下一拍继续。
      if (!mounted || !TickerMode.valuesOf(context).enabled) return;
      setState(() => _index = (_index + 1) % _words.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    const barHeight = HomeHero.searchBarHeight;
    const barRadius = HomeHero.searchBarRadius;
    final barBorder = Border.all(color: palette.line, width: 0.8);
    final animate = !MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: HomeHero.searchBarVerticalInsets.copyWith(left: 16, right: 16),
      // 桌面宽窗里不再把搜索行拉满整条：2560 的窗口下一枚 2528 宽的空胶囊
      // 只剩一条灰带，「分类」还被推到窗口最右端。工具栏收到
      // [HomeHero.maxToolbarWidth]——约等于 6 张卡片的宽度，左端仍与网格、
      // 分区头同一条 16dp 竖线。
      //
      // Align loosens the parent's width constraint before applying the cap.
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: HomeHero.maxToolbarWidth),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxLeadingWidth = (constraints.maxWidth - 184).clamp(
                104.0,
                112.0,
              );
              return Row(
                children: [
                  if (widget.leading != null) ...[
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxLeadingWidth),
                      child: widget.leading!,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: HomePressable(
                      key: const Key('home_search_button'),
                      onTap: widget.onSearch,
                      borderRadius: BorderRadius.circular(barRadius),
                      semanticLabel: HomeHero.searchHint,
                      child: Container(
                        height: barHeight,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: palette.searchBar,
                          borderRadius: BorderRadius.circular(barRadius),
                          border: barBorder,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.search,
                              size: 18,
                              color: HomePalette.accentOf(context),
                            ),
                            const SizedBox(width: 8),
                            Expanded(child: _cueText(palette, animate)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.onCategory != null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: HomeHero.categoryLabel,
                      excludeFromSemantics: true,
                      child: HomePressable(
                        key: const Key('home_category_button'),
                        onTap: widget.onCategory!,
                        borderRadius: BorderRadius.circular(barRadius),
                        semanticLabel: HomeHero.categoryLabel,
                        child: Container(
                          width: barHeight,
                          height: barHeight,
                          decoration: BoxDecoration(
                            color: palette.searchBar,
                            borderRadius: BorderRadius.circular(barRadius),
                            border: barBorder,
                          ),
                          child: Icon(
                            LucideIcons.layout_grid,
                            size: 18,
                            color: palette.ink,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 热搜词轮换位：官方 `VerticalFlipper` 淡入淡出；无词时是静态提示语。
  Widget _cueText(HomePalette palette, bool animate) {
    final text = _words.isEmpty ? HomeHero.searchHint : _words[_index];
    final word = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      key: ValueKey<String>(text),
      style: TextStyle(fontSize: 13.5, color: palette.searchBarText),
    );
    if (!animate) return word;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.centerLeft,
        children: [...previousChildren, ?currentChild],
      ),
      child: word,
    );
  }
}
