import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/desktop_platform.dart';
import '../desktop_shell_scope.dart';

/// The same reader controls live in the Windows caption or inside the page on
/// desktops that retain a native title bar. The caption is above the Navigator,
/// so menus use the nearest Overlay rather than pushing a popup route.
class DesktopReaderTopBar extends StatelessWidget {
  const DesktopReaderTopBar({
    super.key,
    required this.chrome,
    required this.onBack,
    this.captionButtons,
  });

  static const height = 52.0;
  final DesktopReaderChrome chrome;
  final VoidCallback onBack;
  final Widget? captionButtons;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.25,
    child: Material(
      color: chrome.barBackground,
      child: SizedBox(
        height: height,
        child: LayoutBuilder(
          builder: (context, bounds) => Row(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, inner) =>
                      _controls(inner.maxWidth, bounds.maxWidth >= 1100),
                ),
              ),
              if (captionButtons != null) ...[_divider, captionButtons!],
            ],
          ),
        ),
      ),
    ),
  );

  Widget get _divider => SizedBox(
    height: 18,
    child: VerticalDivider(color: chrome.border, width: 1),
  );

  Widget _controls(double width, bool labels) {
    final actions = chrome.actions;
    final fullscreen = DesktopPlatform.fullscreen.value;
    final compact = width < 500;
    final tiny = width < 240;
    final sidebar = chrome.canToggleSidebar && chrome.onToggleSidebar != null
        ? _Command(
            'toc-toggle',
            chrome.sidebarOpen ? '收起目录 (Ctrl+B)' : '展开目录 (Ctrl+B)',
            chrome.sidebarOpen
                ? LucideIcons.panel_left_close
                : LucideIcons.panel_left_open,
            chrome.onToggleSidebar!,
            active: chrome.sidebarOpen,
          )
        : null;
    final mini = chrome.canToggleMiniWindow && chrome.onToggleMiniWindow != null
        ? _Command(
            'mini-window-toggle',
            '迷你窗',
            LucideIcons.picture_in_picture_2,
            chrome.onToggleMiniWindow!,
            tooltip: '迷你窗阅读 (Ctrl+M)',
          )
        : null;
    final screen = chrome.canToggleFullscreen
        ? _Command(
            'fullscreen-toggle',
            fullscreen ? '退出全屏 (F11)' : '全屏阅读 (F11)',
            fullscreen ? LucideIcons.minimize : LucideIcons.maximize,
            () =>
                unawaited(DesktopPlatform.instance.setFullscreen(!fullscreen)),
          )
        : null;

    // Hidden or unpinned actions remain available in More. Never squeeze the
    // book title, drag region or window controls out of the caption.
    final available = actions?.available ?? const <DesktopReaderAction>{};
    final pinned = <DesktopReaderAction>{
      if (!tiny) DesktopReaderAction.theme,
      if (!compact) ...[DesktopReaderAction.shelf, ...?actions?.pinned],
    }.intersection(available);
    final showMini = !compact && (actions?.pinMini ?? true);
    final more = <List<_Command>>[
      [
        if (tiny && sidebar != null) sidebar,
        for (final action in const [
          DesktopReaderAction.search,
          DesktopReaderAction.theme,
          DesktopReaderAction.shelf,
          DesktopReaderAction.download,
          DesktopReaderAction.bubbles,
        ])
          if (available.contains(action) && !pinned.contains(action))
            _action(action),
      ],
      [
        for (final action in const [
          DesktopReaderAction.details,
          DesktopReaderAction.refresh,
          DesktopReaderAction.find,
          DesktopReaderAction.replace,
          DesktopReaderAction.proofread,
        ])
          if (available.contains(action)) _action(action),
      ],
      [
        for (final action in const [
          DesktopReaderAction.bookmark,
          DesktopReaderAction.comments,
        ])
          if (available.contains(action)) _action(action),
      ],
      [
        if (available.contains(DesktopReaderAction.share) &&
            !pinned.contains(DesktopReaderAction.share))
          _action(DesktopReaderAction.share),
        if (!showMini && mini != null) mini,
        if (tiny && screen != null) screen,
        if (available.contains(DesktopReaderAction.immersive))
          _action(DesktopReaderAction.immersive),
      ],
    ]..removeWhere((group) => group.isEmpty);

    Widget button(_Command command, [String? label]) =>
        _button(command, width: labels ? 44 : 38, label: labels ? label : null);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: labels ? 9 : 4),
      child: Row(
        children: [
          button(_Command('back', '返回', LucideIcons.arrow_left, onBack)),
          if (!tiny && sidebar != null) button(sidebar, '目录'),
          if (pinned.contains(DesktopReaderAction.search))
            button(_action(DesktopReaderAction.search), '搜索'),
          if (!tiny) ...[
            const SizedBox(width: 6),
            _divider,
            SizedBox(width: labels ? 18 : 8),
          ],
          Expanded(child: _title()),
          for (final action in const [
            DesktopReaderAction.theme,
            DesktopReaderAction.shelf,
            DesktopReaderAction.download,
            DesktopReaderAction.bubbles,
            DesktopReaderAction.share,
          ])
            if (pinned.contains(action)) button(_action(action)),
          if (showMini && mini != null) button(mini),
          if (!tiny && screen != null) button(screen),
          if (more.isNotEmpty) _more(more, labels ? 44 : 38),
        ],
      ),
    );
  }

  Widget _title() {
    final title = Text(
      chrome.title.trim().isNotEmpty ? chrome.title : '番茄OH',
      key: const Key('desktop-reader-title'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: chrome.ink,
        fontSize: 16,
        fontWeight: FontWeight.w500,
      ),
    );
    final showDetails =
        chrome.actions?.available.contains(DesktopReaderAction.details) ??
        false;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: captionButtons == null
          ? null
          : (_) => unawaited(DesktopPlatform.instance.startWindowDragging()),
      onDoubleTap: captionButtons == null
          ? null
          : () => unawaited(DesktopPlatform.instance.toggleMaximizeWindow()),
      child: Align(
        alignment: Alignment.centerLeft,
        child: showDetails
            ? Tooltip(
                message: '书籍详情',
                child: InkWell(
                  onTap: () =>
                      chrome.actions!.onAction(DesktopReaderAction.details),
                  child: title,
                ),
              )
            : title,
      ),
    );
  }

  _Command _action(DesktopReaderAction action) {
    final state = chrome.actions!;
    final (name, icon) = switch (action) {
      DesktopReaderAction.search => ('全书搜索', LucideIcons.search),
      DesktopReaderAction.theme =>
        chrome.isDark
            ? ('切换到日间', LucideIcons.sun)
            : ('切换到夜间', LucideIcons.moon),
      DesktopReaderAction.shelf =>
        state.inShelf
            ? ('已加书架', LucideIcons.book_check)
            : ('加入书架', LucideIcons.book_plus),
      DesktopReaderAction.download => ('下载', LucideIcons.download),
      DesktopReaderAction.bubbles => (
        state.bubblesVisible ? '隐藏段评气泡' : '显示段评气泡',
        LucideIcons.message_circle,
      ),
      DesktopReaderAction.details => ('书籍详情', LucideIcons.book_open),
      DesktopReaderAction.refresh => ('刷新本章', LucideIcons.refresh_cw),
      DesktopReaderAction.find => ('本章查找', LucideIcons.search),
      DesktopReaderAction.replace => ('正文替换', LucideIcons.replace),
      DesktopReaderAction.proofread => ('AI 校对', LucideIcons.sparkles),
      DesktopReaderAction.bookmark => ('添加书签', LucideIcons.bookmark),
      DesktopReaderAction.comments => ('本章评论', LucideIcons.message_circle),
      DesktopReaderAction.share => ('分享', LucideIcons.share),
      DesktopReaderAction.immersive => ('沉浸阅读', LucideIcons.maximize_2),
    };
    return _Command(
      action.name,
      name,
      icon,
      () => state.onAction(action),
      active:
          action == DesktopReaderAction.theme ||
          action == DesktopReaderAction.bubbles && state.bubblesVisible,
    );
  }

  Widget _button(_Command item, {required double width, String? label}) {
    final color = item.active ? chrome.accent : chrome.ink;
    return Tooltip(
      message: item.tooltip ?? item.name,
      child: TextButton(
        key: item.key,
        onPressed: item.run,
        style: TextButton.styleFrom(
          foregroundColor: color,
          minimumSize: Size(width, 38),
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 12),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          animationDuration: chrome.isEink
              ? Duration.zero
              : const Duration(milliseconds: 100),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(item.icon, size: 19.5, color: color),
            if (label != null) ...[
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 14,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _more(List<List<_Command>> groups, double width) => MenuAnchor(
    consumeOutsideTap: true,
    style: MenuStyle(
      alignment: AlignmentDirectional.bottomEnd,
      backgroundColor: WidgetStatePropertyAll(chrome.surface),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: WidgetStatePropertyAll(chrome.isEink ? 0 : 5),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 7)),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: chrome.border),
        ),
      ),
    ),
    menuChildren: [
      for (final (index, group) in groups.indexed) ...[
        if (index > 0) Divider(height: 11, color: chrome.border),
        for (final item in group)
          MenuItemButton(
            key: item.key,
            onPressed: item.run,
            leadingIcon: Icon(item.icon, size: 18, color: chrome.ink),
            style: MenuItemButton.styleFrom(
              foregroundColor: chrome.ink,
              minimumSize: const Size(196, 41),
              padding: const EdgeInsets.symmetric(horizontal: 15),
            ),
            child: Text(
              item.name,
              style: TextStyle(fontSize: 14, color: chrome.ink),
            ),
          ),
      ],
    ],
    builder: (context, controller, _) => _button(
      _Command(
        'more',
        '更多',
        LucideIcons.ellipsis_vertical,
        () => controller.isOpen ? controller.close() : controller.open(),
        active: controller.isOpen,
      ),
      width: width,
    ),
  );
}

class _Command {
  const _Command(
    this.id,
    this.name,
    this.icon,
    this.run, {
    this.active = false,
    this.tooltip,
  });
  final String id;
  final String name;
  final IconData icon;
  final VoidCallback run;
  final bool active;
  final String? tooltip;

  Key get key => Key(id == 'back' ? 'desktop-back' : 'desktop-reader-$id');
}
