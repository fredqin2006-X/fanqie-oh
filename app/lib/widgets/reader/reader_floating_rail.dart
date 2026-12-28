import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../services/reader_config_values.dart';
import '../../services/reader_menu_settings.dart';
import '../../services/reader_preferences.dart';
import '../../services/renderer_capabilities.dart';
import '../wenku/wenku_ui.dart' show PerformanceScope;
import 'reader_theme.dart';

final ImageFilter _readerFloatingRailBlurFilter = ImageFilter.blur(
  sigmaX: 12,
  sigmaY: 12,
);

/// Maps [ReaderPreferences] to the floating rail's `pageAnim` option index:
/// 0 覆盖 / 1 平移 / 2 仿真 / 3 滚动 / 4 无动画 / 5 水墨消散 / 6 柔边扫过 / 7 云雾消散.
int readerFloatingPageAnimIndex(ReaderPreferences preferences) {
  if (preferences.pageMode == ReaderPageMode.scroll) return 3;
  if (preferences.instantSwipeTurn ||
      preferences.pageTurnStyle == ReaderPageTurnStyle.none) {
    return 4;
  }
  return switch (preferences.pageTurnStyle) {
    ReaderPageTurnStyle.cover => 0,
    ReaderPageTurnStyle.slide => 1,
    ReaderPageTurnStyle.curl => 2,
    ReaderPageTurnStyle.none => 4,
    ReaderPageTurnStyle.ink => 5,
    ReaderPageTurnStyle.softWipe => 6,
    ReaderPageTurnStyle.cloud => 7,
  };
}

/// Applies a floating rail `pageAnim` index onto [preferences].
ReaderPreferences applyReaderFloatingPageAnim(
  ReaderPreferences preferences,
  int index,
) {
  if (index == 3) {
    return preferences.copyWith(pageMode: ReaderPageMode.scroll);
  }
  final style = switch (index) {
    0 => ReaderPageTurnStyle.cover,
    1 => ReaderPageTurnStyle.slide,
    2 => ReaderPageTurnStyle.curl,
    4 => ReaderPageTurnStyle.none,
    5 => ReaderPageTurnStyle.ink,
    6 => ReaderPageTurnStyle.softWipe,
    7 => ReaderPageTurnStyle.cloud,
    _ => ReaderPageTurnStyle.cover,
  };
  return preferences.copyWith(
    pageMode: ReaderPageMode.paged,
    pageTurnStyle: style,
    instantSwipeTurn: false,
  );
}

class ReaderFloatingColors {
  const ReaderFloatingColors({
    required this.top,
    required this.bottom,
    required this.foreground,
    required this.primary,
  });
  final Color top, bottom, foreground, primary;
  Color get background => Color.lerp(top, bottom, .5)!;

  static ReaderFloatingColors resolve({
    required BuildContext context,
    required ReaderMenuSettings settings,
    required ReaderConfigValues style,
    required ReaderThemePreset preset,
  }) {
    if (preset.isEink) {
      return const ReaderFloatingColors(
        top: Colors.white,
        bottom: Colors.white,
        foreground: Colors.black,
        primary: Colors.black,
      );
    }
    final app = Theme.of(context).colorScheme;
    final followsApp = settings.flag('readFloatingFollowAppGlobally.v1');
    final seed = style.integer(
      preset.isDark ? 'readFloatingSeedNight' : 'readFloatingSeed',
    );
    final base = followsApp
        ? app.primary
        : seed == 0
        ? preset.paletteOf(context).accentColor
        : Color(seed);
    final variant = followsApp
        ? settings.text('readFloatingGlobalColorStyle.v1')
        : style.text('readFloatingColorStyle', 'vibrant');
    final scheme = ColorScheme.fromSeed(
      seedColor: base,
      brightness: preset.isDark ? Brightness.dark : Brightness.light,
      dynamicSchemeVariant: switch (variant) {
        'expressive' => DynamicSchemeVariant.expressive,
        'rainbow' => DynamicSchemeVariant.rainbow,
        'fruitSalad' => DynamicSchemeVariant.fruitSalad,
        _ => DynamicSchemeVariant.vibrant,
      },
    );
    final strength = style
        .number('readFloatingPrimaryStrength', 50)
        .clamp(0, 100);
    final enhance = ((strength - 50) / 50).clamp(0.0, 1.0);
    final baseProgress = (strength / 50).clamp(0.0, 1.0);
    final neutral = followsApp
        ? app.surfaceContainerHigh
        : preset.paletteOf(context).panelColor;
    final top = Color.lerp(neutral, base, .22 * enhance)!;
    final baseTint = preset.isDark ? .1 : .13;
    final bottom = Color.lerp(
      neutral,
      base,
      enhance == 0
          ? baseTint * baseProgress
          : baseTint + (.5 - baseTint) * enhance,
    )!;
    final hsl = HSLColor.fromColor(scheme.primary);
    final scale = strength <= 50
        ? strength / 50
        : 1 + .35 * (strength - 50) / 50;
    final primary = hsl
        .withSaturation((hsl.saturation * (.15 + .85 * scale)).clamp(0, 1))
        .toColor();
    final foreground = preset.isDark ? Colors.white : Colors.black;
    return ReaderFloatingColors(
      top: top,
      bottom: bottom,
      foreground: foreground,
      primary: primary,
    );
  }
}

class ReaderFloatingRail extends StatefulWidget {
  const ReaderFloatingRail({
    super.key,
    required this.settings,
    required this.style,
    required this.preset,
    required this.onAction,
    required this.onBrightnessChanged,
    required this.onFollowSystemBrightness,
    required this.onThemeSelected,
    required this.onPageAnimSelected,
    required this.onChineseModeSelected,
    this.brightness = .5,
    this.followSystemBrightness = true,
    this.autoReadActive = false,
    this.pageAnim = 0,
    this.chineseMode = 0,
    this.onRightChanged,
    this.right = true,
  });

  final ReaderMenuSettings settings;
  final ReaderConfigValues style;
  final ReaderThemePreset preset;
  final ValueChanged<String> onAction;
  final ValueChanged<double> onBrightnessChanged;
  final VoidCallback onFollowSystemBrightness;
  final ValueChanged<String> onThemeSelected;
  final ValueChanged<int> onPageAnimSelected;
  final ValueChanged<int> onChineseModeSelected;
  final double brightness;
  final bool followSystemBrightness, autoReadActive, right;
  final int pageAnim, chineseMode;
  final ValueChanged<bool>? onRightChanged;

  @override
  State<ReaderFloatingRail> createState() => _ReaderFloatingRailState();
}

class _ReaderFloatingRailState extends State<ReaderFloatingRail> {
  ReaderFloatingTool? _expanded;
  late bool _right = widget.right;

  @override
  void didUpdateWidget(ReaderFloatingRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.right != widget.right) _right = widget.right;
    if (!widget.settings.floatingTools.contains(_expanded)) _expanded = null;
  }

  IconData _icon(ReaderFloatingTool tool) => switch (tool) {
    ReaderFloatingTool.brightness => Icons.brightness_medium,
    ReaderFloatingTool.search => Icons.search,
    ReaderFloatingTool.replace => Icons.find_replace,
    ReaderFloatingTool.theme => Icons.brightness_6,
    ReaderFloatingTool.ai => Icons.auto_awesome,
    ReaderFloatingTool.readAloud => Icons.headphones,
    ReaderFloatingTool.autoScroll =>
      widget.autoReadActive
          ? Icons.pause_circle_outline
          : Icons.play_circle_outline,
    ReaderFloatingTool.pageAnim => Icons.auto_stories,
    ReaderFloatingTool.chinese => Icons.translate,
  };

  void _tap(ReaderFloatingTool tool) {
    switch (tool) {
      case ReaderFloatingTool.brightness:
      case ReaderFloatingTool.theme:
      case ReaderFloatingTool.ai:
      case ReaderFloatingTool.pageAnim:
      case ReaderFloatingTool.chinese:
        setState(() => _expanded = _expanded == tool ? null : tool);
      case ReaderFloatingTool.search:
      case ReaderFloatingTool.replace:
      case ReaderFloatingTool.readAloud:
      case ReaderFloatingTool.autoScroll:
        setState(() => _expanded = null);
        widget.onAction(tool.key);
    }
  }

  Widget _choices<T>(
    String title,
    Map<T, String> choices,
    T value,
    ValueChanged<T> onSelected,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final entry in choices.entries)
            ChoiceChip(
              label: Text(entry.value),
              selected: entry.key == value,
              onSelected: (_) => onSelected(entry.key),
            ),
        ],
      ),
    ],
  );

  Widget _expansion() => switch (_expanded) {
    ReaderFloatingTool.brightness => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(child: Text('亮度')),
            FilterChip(
              label: const Text('自动'),
              selected: widget.followSystemBrightness,
              onSelected: (_) => widget.onFollowSystemBrightness(),
            ),
          ],
        ),
        Slider(
          value: widget.brightness.clamp(0, 1),
          onChanged: widget.onBrightnessChanged,
        ),
      ],
    ),
    ReaderFloatingTool.theme => _choices(
      '阅读主题',
      const {'follow': '跟随系统', 'day': '日间', 'night': '夜间'},
      widget.settings.text('readThemeMode.v1'),
      widget.onThemeSelected,
    ),
    ReaderFloatingTool.ai => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in const {
          'ai_purify': '本章 AI 校对',
          'ai_characters': '人物卡',
          'ai_settings': 'AI 功能设置',
        }.entries)
          TextButton(
            onPressed: () {
              setState(() => _expanded = null);
              widget.onAction(entry.key);
            },
            child: Text(entry.value),
          ),
      ],
    ),
    ReaderFloatingTool.pageAnim => _choices(
      '翻页动画',
      const {
        0: '覆盖',
        1: '平移',
        2: '仿真',
        3: '滚动',
        4: '无动画',
        5: '水墨消散',
        6: '柔边扫过',
        7: '云雾消散',
      },
      widget.pageAnim,
      widget.onPageAnimSelected,
    ),
    ReaderFloatingTool.chinese => _choices(
      '简繁转换',
      const {0: '原文', 1: '简体', 2: '繁体'},
      widget.chineseMode,
      widget.onChineseModeSelected,
    ),
    _ => const SizedBox.shrink(),
  };

  ReaderFloatingColors _colors(BuildContext context) =>
      ReaderFloatingColors.resolve(
        context: context,
        settings: widget.settings,
        style: widget.style,
        preset: widget.preset,
      );

  Widget _plate(BuildContext context, Widget child) {
    final transparency = widget.style
        .number('readFloatingTransparency')
        .clamp(0, 100);
    final opacity =
        1 -
        (transparency <= 20
            ? .2 * math.pow(transparency / 20, 2)
            : transparency / 100);
    final glass =
        widget.settings.flag('readFloatingLiquidGlass.v1') &&
        !widget.preset.isEink &&
        !usesSoftwareGpuRendering &&
        PerformanceScope.of(context).edgeBlur &&
        !MediaQuery.highContrastOf(context);
    final colors = _colors(context);
    final surface = Material(
      color: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.top.withValues(alpha: opacity),
              colors.bottom.withValues(alpha: opacity),
            ],
          ),
        ),
        child: child,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: glass
          ? BackdropFilter(
              filter: _readerFloatingRailBlurFilter,
              child: surface,
            )
          : surface,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.settings.floatingRailVisible ||
        widget.settings.floatingTools.isEmpty) {
      return const SizedBox.shrink();
    }
    final tools = widget.settings.floatingTools;
    final colors = _colors(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        const itemExtent = 48.0;
        final view = MediaQuery.sizeOf(context);
        final width = bounds.hasBoundedWidth ? bounds.maxWidth : view.width;
        final height = bounds.hasBoundedHeight ? bounds.maxHeight : view.height;
        // Reserve complete 48dp targets: a short landscape viewport must not
        // leave the last icon cropped behind the reader's bottom controls.
        final slots = math.min(tools.length + 1, (height / itemExtent).floor());
        if (width < itemExtent || slots == 0) {
          return const SizedBox.shrink();
        }
        final rail = _plate(
          context,
          SizedBox(
            key: const ValueKey('reader-floating-rail'),
            width: itemExtent,
            height: slots * itemExtent,
            child: ListView(
              key: const ValueKey('reader-floating-tools'),
              primary: false,
              padding: EdgeInsets.zero,
              itemExtent: itemExtent,
              children: [
                for (final tool in tools)
                  IconButton(
                    key: ValueKey('reader-floating-${tool.key}'),
                    tooltip: tool.label,
                    constraints: const BoxConstraints.tightFor(
                      width: itemExtent,
                      height: itemExtent,
                    ),
                    isSelected:
                        _expanded == tool ||
                        tool == ReaderFloatingTool.autoScroll &&
                            widget.autoReadActive,
                    onPressed: () => _tap(tool),
                    icon: Icon(_icon(tool), size: 24),
                  ),
                IconButton(
                  key: const ValueKey('reader-floating-side'),
                  tooltip: '切换工具栏位置',
                  constraints: const BoxConstraints.tightFor(
                    width: itemExtent,
                    height: itemExtent,
                  ),
                  onPressed: () {
                    setState(() {
                      _right = !_right;
                      _expanded = null;
                    });
                    widget.onRightChanged?.call(_right);
                  },
                  icon: Icon(
                    _right ? Icons.chevron_left : Icons.chevron_right,
                    size: 24,
                  ),
                ),
              ],
            ),
          ),
        );
        final expansion = _expanded == null
            ? const SizedBox.shrink()
            : Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 250, maxHeight: height),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: _plate(
                      context,
                      SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: _expansion(),
                      ),
                    ),
                  ),
                ),
              );
        return SizedBox(
          width: width,
          child: Theme(
            data: widget.preset
                .theme(Theme.of(context))
                .copyWith(
                  colorScheme: widget.preset
                      .theme(Theme.of(context))
                      .colorScheme
                      .copyWith(
                        primary: colors.primary,
                        onSurface: colors.foreground,
                        onSurfaceVariant: colors.foreground,
                      ),
                ),
            child: Row(
              mainAxisAlignment: _right
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _right ? [expansion, rail] : [rail, expansion],
            ),
          ),
        );
      },
    );
  }
}
