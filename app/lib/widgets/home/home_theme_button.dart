import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../services/app_theme.dart';
import '../liquid_theme_reveal.dart';
import 'home_design.dart';

/// Discovery-only shortcut to the same appearance preference as Settings.
class HomeThemeButton extends StatelessWidget {
  const HomeThemeButton({super.key});

  Future<void> _setMode(BuildContext context, ThemeMode mode) async {
    LiquidThemeReveal.setOrigin(context);
    try {
      await setAppAppearance(mode: mode);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('外观已更新，但未能保存')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final label = dark ? '切换浅色模式' : '切换深色模式';
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) => MenuAnchor(
        menuChildren: [
          for (final (value, label) in const [
            (ThemeMode.system, '跟随系统'),
            (ThemeMode.light, '浅色'),
            (ThemeMode.dark, '深色'),
          ])
            RadioMenuButton<ThemeMode>(
              value: value,
              groupValue: einkModeNotifier.value ? null : mode,
              onChanged: (value) {
                if (value != null) _setMode(context, value);
              },
              child: Text(label),
            ),
        ],
        builder: (context, controller, _) => Semantics(
          label: label,
          child: IconButton(
            key: const Key('home_theme_button'),
            tooltip: label,
            onPressed: () =>
                _setMode(context, dark ? ThemeMode.light : ThemeMode.dark),
            onLongPress: controller.open,
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              padding: EdgeInsets.zero,
              shape: palette.isMinimal
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: palette.line, width: 0.6),
                    )
                  : const CircleBorder(),
              backgroundColor: palette.searchBar,
              foregroundColor: palette.isMinimal ? palette.muted : palette.ink,
            ),
            icon: Icon(dark ? LucideIcons.sun : LucideIcons.moon, size: 18),
          ),
        ),
      ),
    );
  }
}
