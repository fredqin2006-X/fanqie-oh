// Ported from Wenku8_Flutter (revision ebcd7f1):
//   lib/reader_selection.dart -> _selectionAction / the glass selection bar
//
// fqapp keeps its paragraph/range geometry and existing listening/underline
// actions. The source glass surface exposes local bookmarks and AI feedback;
// narrow viewports scroll the actions without changing the selection anchor.
// Mechanical substitutions: shared Wenku8 controls replace upstream app_ui;
// GlassOverlaySurface is the shared port and uses the reader's Theme.
// Arrow tips are omitted, as in the upstream selection toolbar.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/reader_menu_settings.dart';
import '../app_ui/app_ui_scope.dart';
import '../wenku/wenku_ui.dart';

/// What the reader can do with a long-pressed paragraph.
enum ReaderParagraphAction {
  copy,
  listen,
  underline,
  removeUnderline,
  bookmark,
  missedChange,
  replace,
  search,
  aiPurify,
  sceneIllustration,
  characterCard,
  browser,
  share,
  edit,

  /// 段评 — shown only for a whole paragraph that actually carries ideas. The
  /// official reader reaches the same panel from the in-text bubble, from a long
  /// press (`长按任意段落即可添加`) and from a swipe; the bubble is the primary
  /// entry here, this one covers paragraphs whose bubble the reader is not
  /// drawing.
  ideas,
}

/// Floating action bar for a long-pressed paragraph or a dragged selection.
///
/// Upstream Wenku8 shows its selection actions in a single glass bar with a
/// leading icon and a label. The fqapp reader keeps the same action set it can
/// actually perform: a whole-paragraph selection (long press) gets 从本段听
/// when enabled, plus 复制 / 划线; a dragged character range gets 复制 / 划线.
class ReaderParagraphMenu extends StatelessWidget {
  /// Width reserved for one action in the anchor maths. The item itself is
  /// centred inside this slot so the bar width matches [resolvePosition].
  static const _itemWidth = 100.0;
  static const _itemHeight = 44.0;
  static const _iconSize = 20.0;
  static const _labelSize = 14.0;

  /// Upstream action padding: 12dp horizontal and vertical.
  static const _multiPadding = 6.0;

  /// The bar floats 8dp away from the anchor (upstream `anchorAbove - 8`).
  static const _arrowHeight = 8.0;

  static const _margin = 10.0;

  /// Classic bar metrics (官方 wt.xml / selection/m.java, the pre-#291 bar):
  /// 60x48 items with a 24dp icon over a 10sp label, 10dp side padding, 4dp
  /// vertical padding and a 15x8 arrow. The archive bar keeps the Wenku8
  /// 100x44 icon+label item.
  static const _classicItemWidth = 60.0;
  static const _classicItemHeight = 48.0;
  static const _classicIconSize = 24.0;
  static const _classicLabelTopGap = 2.0;
  static const _classicLabelSize = 10.0;
  static const _classicMultiPadding = 10.0;
  static const _classicVerticalPadding = 4.0;
  static const _classicArrowWidth = 15.0;
  static const _classicRadius = 8.0;
  static const _classicBarColor = Color(0xFF303030);
  static const _classicBarColorDark = Color(0xFF1C1C1C);
  static const _classicForeground = Color(0xFFFFFFFF);

  final bool underlined;
  final bool isDark;

  /// True for a whole-paragraph selection (long press): the bar keeps
  /// 从本段听. A dragged character range drops it — the official selection
  /// toolbar has no listen item either.
  final bool paragraphScoped;
  final bool showListening;
  final bool showBookmark;
  final bool showAi;

  /// Whole-paragraph 段评 entry; the page sets it only when the pressed
  /// paragraph has ideas to show.
  final bool showIdeas;
  final double? maxWidth;
  final ReaderMenuSettings? menuSettings;
  final Set<ReaderParagraphAction> availableActions;
  final Color? floatingBackground;
  final Color? floatingForeground;

  /// True when the bar sits below the touched line. Kept because the reader
  /// page's anchor maths decides the flip side; the Wenku8 glass bar has no
  /// arrow tip of its own.
  final bool belowAnchor;

  /// Fired when an item is tapped. The bar is a plain overlay child of the
  /// reader page (the official one is a non-modal PopupWindow), so there is
  /// no route result to pop — the page owns the selection lifecycle.
  final ValueChanged<ReaderParagraphAction> onAction;

  const ReaderParagraphMenu({
    super.key,
    required this.onAction,
    this.underlined = false,
    this.isDark = false,
    this.paragraphScoped = true,
    this.showListening = true,
    this.showBookmark = false,
    this.showAi = false,
    this.showIdeas = false,
    this.maxWidth,
    this.belowAnchor = true,
    this.menuSettings,
    this.availableActions = const {},
    this.floatingBackground,
    this.floatingForeground,
  });

  /// Number of items the bar will render; the caller sizes the anchor with it.
  static int itemCount({
    required bool underlined,
    required bool paragraphScoped,
    bool showListening = true,
    bool showBookmark = false,
    bool showAi = false,
    bool showIdeas = false,
    ReaderMenuSettings? menuSettings,
    Set<ReaderParagraphAction> availableActions = const {},
  }) {
    return _configuredActions(
      underlined: underlined,
      paragraphScoped: paragraphScoped,
      showListening: showListening,
      showBookmark: showBookmark,
      showAi: showAi,
      showIdeas: showIdeas,
      settings: menuSettings,
      availableActions: availableActions,
    ).length;
  }

  static List<ReaderParagraphAction> _configuredActions({
    required bool underlined,
    required bool paragraphScoped,
    required bool showListening,
    required bool showBookmark,
    required bool showAi,
    required bool showIdeas,
    required ReaderMenuSettings? settings,
    required Set<ReaderParagraphAction> availableActions,
  }) {
    final actions = <ReaderParagraphAction>{
      if (paragraphScoped && showListening) ReaderParagraphAction.listen,
      if (showIdeas) ReaderParagraphAction.ideas,
      ReaderParagraphAction.copy,
      underlined
          ? ReaderParagraphAction.removeUnderline
          : ReaderParagraphAction.underline,
      if (showBookmark) ReaderParagraphAction.bookmark,
      if (showAi) ReaderParagraphAction.missedChange,
      ...availableActions,
    }.toList();
    if (settings == null) return actions;
    final disabled = settings.strings('textSelectionDisabledActions');
    final order = settings.strings('textSelectionActionOrder');
    actions.removeWhere((action) => disabled.contains(_actionKey(action)));
    int rank(ReaderParagraphAction action) {
      final index = order.indexOf(_actionKey(action));
      return index < 0 ? order.length + action.index : index;
    }

    actions.sort((a, b) => rank(a).compareTo(rank(b)));
    return actions;
  }

  static String _actionKey(ReaderParagraphAction action) => switch (action) {
    ReaderParagraphAction.copy => 'copy',
    ReaderParagraphAction.listen => 'read_aloud',
    ReaderParagraphAction.underline ||
    ReaderParagraphAction.removeUnderline => 'highlight',
    ReaderParagraphAction.bookmark => 'bookmark',
    ReaderParagraphAction.missedChange => 'missed_change',
    ReaderParagraphAction.ideas => 'ideas',
    ReaderParagraphAction.replace => 'replace',
    ReaderParagraphAction.search => 'search',
    ReaderParagraphAction.aiPurify => 'ai_purify',
    ReaderParagraphAction.sceneIllustration => 'scene_illustration',
    ReaderParagraphAction.characterCard => 'character_card',
    ReaderParagraphAction.browser => 'browser',
    ReaderParagraphAction.share => 'share',
    ReaderParagraphAction.edit => 'edit',
  };

  /// Clamped top-left for the bar anchored at [anchor] (window coordinates),
  /// plus which side of the anchor it ended up on.
  ///
  /// [anchor] sits at the selection's last line bottom (plus clearance for
  /// the end caret's dot); [topAnchor] is the selection's first line top.
  /// The flip places the whole bar above [topAnchor], so a tall selection is
  /// never covered by its own bar; without a top anchor the flip falls back to
  /// the anchor point.
  ///
  /// The reader page calls this per build, so the bar never sits on the
  /// system bars or on the reader's own bottom toolbar ([avoidBottom]).
  static (Offset, bool) resolvePosition({
    required Offset anchor,
    Offset? topAnchor,
    required bool paragraphScoped,
    required Size view,
    required EdgeInsets safeArea,
    required bool underlined,
    bool showListening = true,
    bool showBookmark = false,
    bool showAi = false,
    bool showIdeas = false,
    double avoidBottom = 0,
    bool classic = false,
    ReaderMenuSettings? menuSettings,
    Set<ReaderParagraphAction> availableActions = const {},
  }) {
    const flipClearance = 10.0;
    final count = itemCount(
      underlined: underlined,
      paragraphScoped: paragraphScoped,
      showListening: showListening,
      showBookmark: showBookmark,
      showAi: showAi,
      showIdeas: showIdeas,
      menuSettings: menuSettings,
      availableActions: availableActions,
    );
    // The classic bar's arrow takes layout space and its items are narrower
    // and shorter; both numbers must match what the widget renders or the bar
    // lands off its anchor.
    final barWidth = classic
        ? (count * _classicItemWidth + _classicMultiPadding * 2).clamp(
            0.0,
            (view.width - _margin * 2).clamp(0.0, double.infinity),
          )
        : (count * _itemWidth + _multiPadding * 2).clamp(
            0.0,
            (view.width - _margin * 2).clamp(0.0, double.infinity),
          );
    final barHeight = classic
        ? _classicVerticalPadding * 2 + _classicItemHeight + _arrowHeight
        : _itemHeight + _arrowHeight;

    final minLeft = _margin;
    final maxLeft = (view.width - barWidth - _margin).clamp(
      minLeft,
      double.infinity,
    );
    final left = (anchor.dx - barWidth / 2).clamp(minLeft, maxLeft);

    final minTop = safeArea.top + _margin;
    final bottomLimit = view.height - safeArea.bottom - avoidBottom - _margin;
    final maxTop = (bottomLimit - barHeight).clamp(minTop, double.infinity);
    final belowTop = anchor.dy + _arrowHeight;
    final below = belowTop + barHeight <= bottomLimit;
    final flippedTop =
        (topAnchor?.dy ?? anchor.dy) -
        barHeight -
        _arrowHeight -
        (topAnchor == null ? 0 : flipClearance);
    final top = (below ? belowTop : flippedTop).clamp(minTop, maxTop);
    return (Offset(left, top), below);
  }

  List<ReaderParagraphAction> get _actions => _configuredActions(
    underlined: underlined,
    paragraphScoped: paragraphScoped,
    showListening: showListening,
    showBookmark: showBookmark,
    showAi: showAi,
    showIdeas: showIdeas,
    settings: menuSettings,
    availableActions: availableActions,
  );

  (String, IconData, String) _presentation(
    ReaderParagraphAction action,
  ) => switch (action) {
    ReaderParagraphAction.copy => ('复制', LucideIcons.copy, 'copy'),
    ReaderParagraphAction.listen => ('从本段听', LucideIcons.headphones, 'listen'),
    ReaderParagraphAction.underline => (
      '划线',
      LucideIcons.highlighter,
      'underline',
    ),
    ReaderParagraphAction.removeUnderline => (
      paragraphScoped ? '取消划线' : '删除划线',
      LucideIcons.eraser,
      'underline',
    ),
    ReaderParagraphAction.bookmark => (
      '书签',
      LucideIcons.bookmark_plus,
      'bookmark',
    ),
    ReaderParagraphAction.missedChange => (
      '漏改了',
      LucideIcons.sparkles,
      'missed',
    ),
    ReaderParagraphAction.ideas => ('段评', LucideIcons.message_square, 'ideas'),
    ReaderParagraphAction.replace => ('替换', LucideIcons.replace, 'replace'),
    ReaderParagraphAction.search => ('搜索', LucideIcons.search, 'search'),
    ReaderParagraphAction.aiPurify => (
      'AI 校对',
      LucideIcons.sparkles,
      'ai-purify',
    ),
    ReaderParagraphAction.sceneIllustration => (
      '场景插图',
      LucideIcons.image,
      'scene-illustration',
    ),
    ReaderParagraphAction.characterCard => (
      '人物卡',
      LucideIcons.user,
      'character-card',
    ),
    ReaderParagraphAction.browser => ('浏览器', LucideIcons.globe, 'browser'),
    ReaderParagraphAction.share => ('分享', LucideIcons.share, 'share'),
    ReaderParagraphAction.edit => ('编辑', LucideIcons.pencil, 'edit'),
  };

  Color _background(BuildContext context) {
    if (menuSettings?.flag('textSelectionFollowFloatingPalette') == true) {
      return floatingBackground ??
          Theme.of(context).colorScheme.surfaceContainerHigh;
    }
    return isDark ? _classicBarColorDark : _classicBarColor;
  }

  Color _foreground(BuildContext context) =>
      menuSettings?.flag('textSelectionFollowFloatingPalette') == true
      ? floatingForeground ?? Theme.of(context).colorScheme.onSurface
      : _classicForeground;

  @override
  Widget build(BuildContext context) {
    final actions = _actions;
    if (actions.isEmpty) return const SizedBox.shrink();
    final classic = AppUiScope.isClassic(context);
    final showText = menuSettings?.flag('textSelectionShowText', true) ?? true;
    final background = _background(context);
    final foreground = _foreground(context);
    final maximumWidth =
        maxWidth ?? MediaQuery.sizeOf(context).width - _margin * 2;
    final row = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final action in actions)
            classic
                ? _ClassicItem(
                    key: ValueKey('reader-action-${_presentation(action).$3}'),
                    icon: _presentation(action).$2,
                    label: _presentation(action).$1,
                    showText: showText,
                    foreground: foreground,
                    onTap: () => onAction(action),
                  )
                : _Item(
                    key: ValueKey('reader-action-${_presentation(action).$3}'),
                    icon: _presentation(action).$2,
                    label: _presentation(action).$1,
                    showText: showText,
                    foreground: menuSettings == null ? null : foreground,
                    onTap: () => onAction(action),
                  ),
        ],
      ),
    );
    if (!classic) {
      final content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: _multiPadding),
        child: row,
      );
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maximumWidth),
        child: menuSettings == null
            ? GlassOverlaySurface(
                key: const ValueKey('reader-selection-glass-bar'),
                preserveOptics: true,
                child: content,
              )
            : Material(
                key: const ValueKey('reader-selection-glass-bar'),
                color: background,
                borderRadius: BorderRadius.circular(12),
                child: content,
              ),
      );
    }
    final rowWidth = math.max(
      0.0,
      math.min(
            actions.length * _classicItemWidth + _classicMultiPadding * 2,
            maximumWidth,
          ) -
          _classicMultiPadding * 2,
    );
    return Material(
      key: const ValueKey('reader-selection-classic-bar'),
      color: Colors.transparent,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (belowAnchor) _ClassicArrow(pointingUp: true, color: background),
          Container(
            height: _classicItemHeight + _classicVerticalPadding * 2,
            padding: const EdgeInsets.symmetric(
              horizontal: _classicMultiPadding,
              vertical: _classicVerticalPadding,
            ),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(_classicRadius),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: rowWidth),
              child: row,
            ),
          ),
          if (!belowAnchor) _ClassicArrow(pointingUp: false, color: background),
        ],
      ),
    );
  }
}

/// The 15x8 tip that ties the classic bar to the touched line (`wr.xml`).
class _ClassicArrow extends StatelessWidget {
  const _ClassicArrow({required this.pointingUp, required this.color});

  final bool pointingUp;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(
      ReaderParagraphMenu._classicArrowWidth,
      ReaderParagraphMenu._arrowHeight,
    ),
    painter: _ClassicArrowPainter(color: color, pointingUp: pointingUp),
  );
}

class _ClassicArrowPainter extends CustomPainter {
  const _ClassicArrowPainter({required this.color, required this.pointingUp});

  final Color color;
  final bool pointingUp;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (pointingUp) {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height);
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width / 2, size.height);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ClassicArrowPainter old) =>
      old.color != color || old.pointingUp != pointingUp;
}

/// One icon-over-label item; geometry from `res/layout/wt.xml`.
class _ClassicItem extends StatelessWidget {
  const _ClassicItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.showText = true,
    this.foreground,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool showText;
  final Color? foreground;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: SizedBox(
      width: ReaderParagraphMenu._classicItemWidth,
      height: ReaderParagraphMenu._classicItemHeight,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: ReaderParagraphMenu._classicIconSize,
            color: foreground ?? ReaderParagraphMenu._classicForeground,
          ),
          if (showText)
            const SizedBox(height: ReaderParagraphMenu._classicLabelTopGap),
          if (showText)
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: foreground ?? ReaderParagraphMenu._classicForeground,
                    fontSize: ReaderParagraphMenu._classicLabelSize,
                    height: 1.0,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// One icon + label action in the upstream glass bar; the fixed slot keeps the
/// bar width equal to the anchor maths above.
class _Item extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool showText;
  final Color? foreground;

  const _Item({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.showText = true,
    this.foreground,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: JellyTapSurface(
      onTap: onTap,
      child: SizedBox(
        width: ReaderParagraphMenu._itemWidth,
        height: ReaderParagraphMenu._itemHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: ReaderParagraphMenu._iconSize,
                color: foreground,
              ),
              if (showText) const SizedBox(width: 8),
              if (showText)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        color: foreground,
                        fontSize: ReaderParagraphMenu._labelSize,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
