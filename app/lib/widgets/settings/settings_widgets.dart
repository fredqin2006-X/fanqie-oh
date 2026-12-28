import '../tablet_layout.dart';
import '../theme_backdrop.dart';
import '../../services/app_style_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../app_ui/app_ui_scope.dart';
import '../home/home_back_button.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../shelf/shelf_design.dart';
import 'settings_presentation.dart';

/// 设置类页面的共享骨架。
///
/// 收敛点（审查结论）：4 套设置行 / 3 套卡片（20+0.6、18+1.0、16+0.6）/
/// 2 套开关（Material Switch、SwitchListTile）/ 5 种空错态。这里给出唯一
/// 一套：卡片圆角 [SettingsGroupCard.radius]、行高 52/64、行内标题 15sp、
/// 副标题 12.5sp，开关统一走 [SettingsSwitch]。颜色一律 `HomePalette`，
/// 墨水屏自动退化为纯黑白。

/// 设置页统一的 AppBar：画布色、无 elevation / surface tint、Lucide 返回。
///
/// 背景取 [HomePalette.canvas]，与 SettingsScaffold 的 body 同色；只设 body
/// 色的旧页面在 AppBar 与 body 之间不会再出现两色拼接。
AppBar settingsAppBar(
  BuildContext context, {
  required String title,
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
  // Embedded panes (Windows two-pane settings) own a Navigator with exactly
  // one route; a back button there cannot pop, so the shell can omit it.
  bool showBack = true,
}) {
  final palette = HomePalette.of(context);
  return AppBar(
    backgroundColor: palette.canvas,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    centerTitle: true,
    leadingWidth: 56,
    automaticallyImplyLeading: false,
    leading: showBack
        ? Padding(
            padding: EdgeInsets.only(
              left: SettingsPresentation.of(context) ? 8 : 10,
            ),
            child: Center(
              child: HomeBackButton(
                size: SettingsPresentation.of(context) ? 48 : 36,
              ),
            ),
          )
        : null,
    title: Text(title),
    actions: actions,
    bottom: bottom,
  );
}

/// 设置页外壳：画布底色 + [settingsAppBar]。
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.bottom,
    this.bottomNavigationBar,
    this.resizeToAvoidBottomInset,
    this.showBack = true,
    this.extendBodyBehindAppBar = false,
  });

  final String title;
  final Widget body;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;

  /// Fixed action bar under the body (classic feature pages that pin their
  /// primary action). Archive feature pages keep their in-page actions.
  final Widget? bottomNavigationBar;

  final bool? resizeToAvoidBottomInset;

  /// Default keeps the original settings behaviour; the feature-page shell
  /// passes the nearest Navigator's `canPop` for embedded panes.
  final bool showBack;

  /// The classic feature shell extends the body behind its opaque AppBar so a
  /// page that still uses the archive header clearance keeps the same first-row
  /// position instead of reserving status bar + toolbar height twice.
  final bool extendBodyBehindAppBar;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Scaffold(
      backgroundColor: palette.canvas,
      extendBodyBehindAppBar: extendBodyBehindAppBar,
      appBar: settingsAppBar(
        context,
        title: title,
        actions: actions,
        bottom: bottom,
        showBack: showBack,
      ),
      resizeToAvoidBottomInset: resizeToAvoidBottomInset,
      bottomNavigationBar: bottomNavigationBar,
      body: ThemeBackdrop(
        child: TabletLayout.centered(context, maxWidth: 780, child: body),
      ),
    );
  }
}

/// A surface panel: `surface` fill, a 0.6dp `line` border and the shared
/// corner radius.
///
/// It is the shell behind [SettingsGroupCard] and the AI reading info cards,
/// so a panel looks the same wherever it appears.
///
/// Two shells share the one visual definition. With `ink` (the default for
/// [SettingsGroupCard]) the fill is a `Material` with `Clip.antiAlias`, so
/// `InkWell` ripples are hosted and clipped to the rounded shape. Without it
/// the fill is a plain `DecoratedBox` — visually identical, but with no clip
/// layer and no ink host, which keeps the per-frame repaint of the whole page
/// cheap while the keyboard animation relayouts it (a `Material` here cost
/// about twice the paint/build work of the decorated box on the same page).
/// Cards without an interactive ink child should stay on the default.
class SurfacePanel extends StatelessWidget {
  const SurfacePanel({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius,
    this.ink = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Corner radius; defaults to 4dp in live archive presentation and
  /// [SettingsGroupCard.radius] otherwise.
  final double? radius;

  /// Host `InkWell` ink and clip it to the shape.
  final bool ink;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final archiveSurface = palette.isArchive && AppUiScope.isAvailable(context);
    final effectiveRadius = palette.custom != null
        ? AppStyleTokens.of(context).panelRadius
        : radius ?? (archiveSurface ? 4.0 : SettingsGroupCard.radius);
    final body = Padding(padding: padding, child: child);
    if (!ink) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(effectiveRadius),
          border: Border.all(color: palette.line, width: 0.6),
        ),
        child: body,
      );
    }
    return Material(
      color: palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(effectiveRadius),
        side: BorderSide(color: palette.line, width: 0.6),
      ),
      child: body,
    );
  }
}

/// 设置分组卡片：surface 底 + 0.6dp line 描边 + 唯一圆角 token。
///
/// [children] 之间自动插入一条缩进 68dp 的分隔线（与 38dp 图标砖 +
/// 12dp 间距后的文字起点对齐）；放自定义内容时可用 [showDividers] 关掉。
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({
    super.key,
    required this.children,
    this.showDividers = true,
    this.indent,
  });

  /// 设置卡片的唯一圆角。
  static const double radius = 20;

  /// 行间分隔线的默认左侧缩进（38dp 图标砖 + 12dp 间距 + 16dp 边距）。
  static const double dividerIndent = 68;

  final List<Widget> children;
  final bool showDividers;
  final double? indent;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final flatIcons =
        palette.isMinimal ||
        (palette.isArchive && AppUiScope.isAvailable(context));
    final effectiveIndent = indent ?? (flatIcons ? 48.0 : dividerIndent);
    return SurfacePanel(
      ink: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0 && showDividers)
              Divider(height: 1, indent: effectiveIndent, color: palette.line),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 一行设置：可选图标 / 38dp 图标砖 + 标题 + 副标题 + 尾部控件。
///
/// 尾部三选一：
/// * [trailing] 自定义（开关、按钮）；
/// * [value] + 自动 chevron（导航行）；
/// * 只给 [onTap] 时 auto chevron，用 [showChevron] 可关掉。
///
/// 最小高度 52dp（有副标题 64dp），大字号下随内容增高不裁切。
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconTile = false,
    this.trailing,
    this.value,
    this.onTap,
    this.enabled = true,
    this.showChevron,
  }) : assert(value == null || trailing == null, 'value 与 trailing 只能二选一');

  static const double minHeight = 52;
  static const double minHeightWithSubtitle = 64;

  final String title;
  final String? subtitle;

  /// 19dp 行内图标；[iconTile] 为 true 时改用 38dp soft 图标砖。
  final IconData? icon;
  final bool iconTile;
  final Widget? trailing;
  final String? value;
  final VoidCallback? onTap;
  final bool enabled;

  /// 缺省：有 [onTap] 时显示 chevron。
  final bool? showChevron;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    final minimal = palette.isMinimal;
    final flatArchive = palette.isArchive && AppUiScope.isAvailable(context);
    final flatStyle = minimal || flatArchive;
    final trailing = this.trailing ?? _defaultTrailing(palette, polished);
    final content = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: subtitle == null
            ? (flatStyle ? minHeight : (polished ? 56 : minHeight))
            : minHeightWithSubtitle,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 16,
          vertical: flatStyle ? (subtitle == null ? 14 : 12) : 8,
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              _icon(palette, polished, flatStyle),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.3,
                      fontWeight: flatStyle ? FontWeight.w500 : FontWeight.w600,
                      color: enabled ? palette.ink : palette.muted,
                    ),
                  ),
                  if (subtitle != null) ...[
                    SizedBox(height: flatStyle ? 2 : 4),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: palette.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing],
          ],
        ),
      ),
    );
    if (onTap == null || !enabled) return content;
    if (flatStyle || polished) {
      return Semantics(
        button: true,
        label: subtitle == null ? title : '$title，$subtitle',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: flatStyle
                ? BorderRadius.zero
                : BorderRadius.circular(8),
            splashColor: palette.accentText.withValues(alpha: .08),
            child: content,
          ),
        ),
      );
    }
    return HomePressable(
      onTap: onTap!,
      borderRadius: BorderRadius.circular(SettingsGroupCard.radius),
      semanticLabel: subtitle == null ? title : '$title，$subtitle',
      child: content,
    );
  }

  Widget _icon(HomePalette palette, bool polished, bool flatStyle) {
    final icon = (polished || flatStyle)
        ? settingsPresentationIcon(title, this.icon!)
        : this.icon!;
    if (!iconTile || flatStyle) {
      return Icon(
        icon,
        size: (polished || flatStyle) ? 20 : 19,
        color: palette.muted,
      );
    }
    return Container(
      width: polished ? 40 : 38,
      height: polished ? 40 : 38,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(polished ? 8 : 10),
      ),
      child: Icon(icon, size: 20, color: palette.accentText),
    );
  }

  Widget? _defaultTrailing(HomePalette palette, bool polished) {
    final minimal = palette.isMinimal;
    final chevron = (showChevron ?? onTap != null)
        ? Icon(
            LucideIcons.chevron_right,
            size: minimal ? 18 : (polished ? 20 : 18),
            color: minimal
                ? (palette.eink
                      ? palette.ink
                      : palette.muted.withValues(alpha: 0.65))
                : palette.muted,
          )
        : null;
    if (value == null && chevron == null) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (value != null)
          Text(value!, style: TextStyle(fontSize: 13, color: palette.muted)),
        if (value != null && chevron != null) const SizedBox(width: 4),
        ?chevron,
      ],
    );
  }
}

/// 设置页分区头：与 [HomeSectionHeader] 同一版式。
///
/// 设置页的 ListView 通常已经给了 16dp 水平内边距，[gutter] 默认 0，避免
/// 分区头再缩进一次；放在无内边距容器里时传 `homeGutter`。
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({
    super.key,
    required this.title,
    this.gutter = 0,
  });

  final String title;
  final double gutter;

  @override
  Widget build(BuildContext context) =>
      HomeSectionHeader(title: title, gutter: gutter);
}

/// 设置页开关：HomePalette 驱动，墨水屏纯黑白。
///
/// * 常规：选中 track = accentText、thumb 白；未选中 track = line。
/// * 墨水屏：选中黑 track / 白 thumb，未选中白 track / 黑 thumb + 黑描边，
///   两种状态在灰度上完全分开，不依赖 Material 的 tonal 色。
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    this.switchKey,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final Key? switchKey;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final eink = palette.eink;
    return Semantics(
      label: semanticLabel,
      child: Switch(
        key: switchKey,
        value: value,
        onChanged: onChanged,
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => eink
              ? (states.contains(WidgetState.selected)
                    ? Colors.white
                    : Colors.black)
              : (states.contains(WidgetState.selected)
                    ? Colors.white
                    : (palette.dark ? palette.muted : Colors.white)),
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => eink
              ? (states.contains(WidgetState.selected)
                    ? Colors.black
                    : Colors.white)
              : (states.contains(WidgetState.selected)
                    ? palette.accentText
                    : palette.line),
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => eink ? Colors.black : Colors.transparent,
        ),
      ),
    );
  }
}

/// 设置页确认框：取消 + 确认（破坏性操作确认键用书架同款删除红）。
///
/// 墨水屏下删除红不进入主题（纯黑白要求），改用 [HomePalette.ink] 黑字
/// 并给按钮加 1dp 黑描边：`secondaryContainer` 与对话框底色都是白色，
/// 没有描边按钮边界会和对话框融为一体。
/// 返回 true 仅当用户点了确认；点遮罩 / 返回键关闭按取消处理。
Future<bool> showSettingsConfirmDialog({
  required BuildContext context,
  required String title,
  String? message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
  bool scrollable = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final palette = HomePalette.of(dialogContext);
      return AlertDialog(
        scrollable: scrollable,
        title: Text(title),
        content: message == null ? null : Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(cancelLabel),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: destructive
                ? FilledButton.styleFrom(
                    foregroundColor: palette.eink
                        ? palette.ink
                        : ShelfTokens.deleteRed,
                    side: palette.eink
                        ? const BorderSide(color: Colors.black)
                        : null,
                  )
                : null,
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}
