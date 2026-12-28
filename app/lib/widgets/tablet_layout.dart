import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../services/app_theme_style.dart';
import 'home/home_design.dart';

class TabletLayout extends InheritedNotifier<ValueNotifier<bool>> {
  const TabletLayout({
    super.key,
    required ValueNotifier<bool> preference,
    required super.child,
  }) : super(notifier: preference);

  static bool activeOf(BuildContext context, {double minWidth = 600}) {
    if (context
            .dependOnInheritedWidgetOfExactType<TabletLayout>()
            ?.notifier
            ?.value !=
        true) {
      return false;
    }
    final size = MediaQuery.sizeOf(context);
    return size.width >= minWidth && size.height >= 480;
  }

  static Widget centered(
    BuildContext context, {
    required double maxWidth,
    required Widget child,
  }) => activeOf(context)
      ? Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: SizedBox(width: double.infinity, child: child),
          ),
        )
      : child;
}

class TabletNavigation extends StatelessWidget {
  const TabletNavigation({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.showDrama,
  });

  final int selected;
  final ValueChanged<int> onSelected;
  final bool showDrama;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final eink = palette.eink;
    final navAccent =
        palette.custom?.accent ??
        (palette.isStudy
            ? Theme.of(context).colorScheme.primary
            : HomePalette.accent);
    final bgColor = palette.isArchive ? palette.canvas : palette.surface;
    final indicatorColor = eink
        ? Colors.black
        : switch (palette.style) {
            AppThemeStyle.minimal => palette.accentText.withValues(
              alpha: palette.dark ? 0.16 : 0.10,
            ),
            AppThemeStyle.classic => navAccent.withValues(
              alpha: palette.dark ? 0.20 : 0.12,
            ),
            AppThemeStyle.archive =>
              palette.custom == null
                  ? palette.soft
                  : navAccent.withValues(alpha: palette.dark ? 0.16 : 0.10),
            AppThemeStyle.study => navAccent.withValues(
              alpha: palette.dark ? 0.16 : 0.10,
            ),
          };
    final ShapeBorder indicatorShape = switch (palette.style) {
      AppThemeStyle.minimal => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      AppThemeStyle.classic => const StadiumBorder(),
      AppThemeStyle.archive => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: BorderSide(color: palette.line, width: 0.6),
      ),
      AppThemeStyle.study => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.line, width: 0.6),
      ),
    };
    final selectedIconColor = eink
        ? Colors.white
        : palette.isArchive && palette.custom == null
        ? palette.ink
        : navAccent;
    final selectedLabelColor = eink
        ? Colors.black
        : palette.isArchive && palette.custom == null
        ? palette.ink
        : navAccent;
    const destinations = [
      (LucideIcons.house, '首页'),
      (LucideIcons.clapperboard, '短剧'),
      (LucideIcons.library_big, '书架'),
      (LucideIcons.circle_user_round, '我的'),
    ];
    final indexes = [0, if (showDrama) 1, 2, 3];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bgColor,
        border: Border(
          right: BorderSide(color: palette.line, width: eink ? 1 : 0.6),
        ),
      ),
      child: SafeArea(
        right: false,
        child: NavigationRail(
          key: const Key('tablet-navigation'),
          minWidth: 72,
          scrollable: true,
          backgroundColor: Colors.transparent,
          indicatorColor: indicatorColor,
          indicatorShape: indicatorShape,
          labelType: NavigationRailLabelType.all,
          selectedIconTheme: IconThemeData(size: 20, color: selectedIconColor),
          unselectedIconTheme: IconThemeData(size: 20, color: palette.muted),
          selectedLabelTextStyle: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: selectedLabelColor,
          ),
          unselectedLabelTextStyle: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w400,
            color: palette.muted,
          ),
          selectedIndex: indexes.indexOf(selected).clamp(0, indexes.length - 1),
          onDestinationSelected: (index) => onSelected(indexes[index]),
          destinations: [
            for (final index in indexes)
              NavigationRailDestination(
                icon: Icon(destinations[index].$1),
                selectedIcon: Icon(destinations[index].$1),
                label: Text(destinations[index].$2),
              ),
          ],
        ),
      ),
    );
  }
}
