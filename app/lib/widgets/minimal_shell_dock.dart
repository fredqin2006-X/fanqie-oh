import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/app_theme.dart';
import 'home/home_design.dart';

/// 极简主题底部导航栏：纯卡面贴底 + 0.6dp 顶发丝线，无阴影、无毛玻璃、无色块。
class MinimalShellDock extends StatelessWidget {
  const MinimalShellDock({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.overVideo,
    this.showDrama = true,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool overVideo;
  final bool showDrama;

  static const _barHeight = 56.0;

  List<(IconData, String)> _itemsFor(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final all = [
      (LucideIcons.house, l10n.navHome),
      (LucideIcons.clapperboard, l10n.navDrama),
      (LucideIcons.library_big, l10n.navBookshelf),
      (LucideIcons.circle_user_round, l10n.navMine),
    ];
    return showDrama ? all : [all[0], all[2], all[3]];
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final eink = einkModeNotifier.value;
    final darkSurface = palette.dark || overVideo;
    final bgColor = eink
        ? Colors.white
        : overVideo
        ? const Color(0xFF141416)
        : palette.surface;
    final borderColor = eink
        ? Colors.black
        : overVideo
        ? Colors.white.withValues(alpha: 0.10)
        : palette.line;
    final unselectedColor = eink
        ? Colors.black.withValues(alpha: 0.65)
        : overVideo
        ? Colors.white.withValues(alpha: 0.62)
        : palette.muted;
    final selectedColor = eink
        ? Colors.black
        : darkSurface
        ? HomePalette.accentOf(context)
        : palette.accentText;

    return DecoratedBox(
      key: const ValueKey('minimal-navigation-bar'),
      decoration: BoxDecoration(
        color: bgColor,
        border: Border(top: BorderSide(color: borderColor, width: 0.6)),
      ),
      child: SafeArea(
        top: false,
        left: false,
        right: false,
        child: SizedBox(
          height: _barHeight,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Row(
                children: [
                  for (final (index, item) in _itemsFor(context).indexed)
                    Expanded(
                      child: _MinimalDockItem(
                        icon: item.$1,
                        label: item.$2,
                        selected: index == selectedIndex,
                        selectedColor: selectedColor,
                        unselectedColor: unselectedColor,
                        eink: eink,
                        onTap: () => onSelected(index),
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

class _MinimalDockItem extends StatelessWidget {
  const _MinimalDockItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.selectedColor,
    required this.unselectedColor,
    required this.eink,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final Color selectedColor;
  final Color unselectedColor;
  final bool eink;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? selectedColor : unselectedColor;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          splashColor: eink
              ? Colors.transparent
              : selectedColor.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: Center(
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20, color: color),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.15,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: color,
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
