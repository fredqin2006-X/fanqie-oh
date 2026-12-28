// Wenku8_Flutter ebcd7f1 ReaderTools category navigation and adjustment preview.
// fqapp remains authoritative for preferences, reading engines and device I/O.
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/linux_platform.dart';
import '../../services/reader_device.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_config_values.dart';
import '../app_ui/app_ui_scope.dart';
import '../system_insets_scope.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';
import 'reader_value_slider.dart';
import 'settings/reader_font_picker_sheet.dart';
import 'settings/reader_more_settings_sheet.dart';
import 'settings/reader_settings_categories.dart';
import 'settings/reader_settings_state.dart';
import 'settings/reader_settings_widgets.dart';
import 'settings/reader_turn_settings.dart';
import 'settings/reader_typography_settings.dart';
import 'settings/reader_style_colors.dart';
import 'settings/reader_text_color_picker.dart';
import 'settings/reader_texture_gallery.dart';

enum ReaderSettingsSection { all, appearance, operations, listening }

Future<void> showReaderSettingsSheet({
  required BuildContext context,
  required ReaderPreferences initialValue,
  required ValueChanged<ReaderPreferences> onChanged,
  required Future<ReaderFont?> Function() onPickFont,
  Future<ReaderBackgroundImage?> Function()? onPickBackgroundImage,
  Future<void> Function(String path)? onDeleteBackgroundImage,
  required bool deviceAvailable,
  required double? systemBrightness,
  required ValueChanged<double> onBrightness,
  required VoidCallback onBrightnessEnd,
  bool autoRotate = true,
  ValueChanged<bool>? onAutoRotateChanged,
  required VoidCallback onFollowSystem,
  required bool autoTurnActive,
  required VoidCallback? onAutoTurn,
  ValueChanged<TransitionRoute<dynamic>>? onRoute,
  bool einkOverride = false,
  bool oledOverride = false,
  VoidCallback? onTextReplacement,
  VoidCallback? onListeningSource,
  ReaderSettingsSection initialSection = ReaderSettingsSection.all,
  ValueChanged<bool>? onPreviewChanged,
  VoidCallback? onMarks,
  VoidCallback? onPresets,
  VoidCallback? onAdvanced,
}) {
  final noMotion =
      einkOverride ||
      initialValue.themePreset == ReaderThemePreset.eink ||
      MediaQuery.disableAnimationsOf(context) ||
      PerformanceScope.reduceMotionOf(context) ||
      !PerformanceScope.of(context).motion;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    // Classic keeps the old dimmed Material scrim; archive's plate shows the
    // page through a transparent one.
    barrierColor: AppUiScope.isClassic(context) ? null : Colors.transparent,
    // Dragging a value must not compete with the route's dismiss gesture.
    enableDrag: false,
    sheetAnimationStyle: noMotion ? AnimationStyle.noAnimation : null,
    builder: (context) {
      final route = ModalRoute.of(context);
      if (route != null) onRoute?.call(route);
      return RawSystemInsets(
        child: ReaderAppearanceSheet(
          initialValue: initialValue,
          onChanged: onChanged,
          onPickFont: onPickFont,
          onPickBackgroundImage: onPickBackgroundImage,
          onDeleteBackgroundImage: onDeleteBackgroundImage,
          deviceAvailable: deviceAvailable,
          systemBrightness: systemBrightness,
          onBrightness: onBrightness,
          onBrightnessEnd: onBrightnessEnd,
          autoRotate: autoRotate,
          onAutoRotateChanged: onAutoRotateChanged,
          onFollowSystem: onFollowSystem,
          autoTurnActive: autoTurnActive,
          onAutoTurn: onAutoTurn,
          einkOverride: einkOverride,
          oledOverride: oledOverride,
          onTextReplacement: onTextReplacement,
          onListeningSource: onListeningSource,
          initialSection: initialSection,
          onPreviewChanged: onPreviewChanged,
          onMarks: onMarks,
          onPresets: onPresets,
          onAdvanced: onAdvanced,
        ),
      );
    },
  );
}

class ReaderAppearanceSheet extends StatefulWidget {
  const ReaderAppearanceSheet({
    super.key,
    required this.initialValue,
    required this.onChanged,
    required this.onPickFont,
    this.onPickBackgroundImage,
    this.onDeleteBackgroundImage,
    required this.deviceAvailable,
    required this.systemBrightness,
    required this.onBrightness,
    required this.onBrightnessEnd,
    this.autoRotate = true,
    this.onAutoRotateChanged,
    required this.onFollowSystem,
    required this.autoTurnActive,
    required this.onAutoTurn,
    this.einkOverride = false,
    this.oledOverride = false,
    this.onTextReplacement,
    this.onListeningSource,
    this.initialSection = ReaderSettingsSection.all,
    this.onPreviewChanged,
    this.onMarks,
    this.onPresets,
    this.onAdvanced,
  });

  final ReaderPreferences initialValue;
  final ValueChanged<ReaderPreferences> onChanged;
  final Future<ReaderFont?> Function() onPickFont;
  final Future<ReaderBackgroundImage?> Function()? onPickBackgroundImage;
  final Future<void> Function(String path)? onDeleteBackgroundImage;
  final bool deviceAvailable;
  final double? systemBrightness;
  final ValueChanged<double> onBrightness;
  final VoidCallback onBrightnessEnd;
  final bool autoRotate;
  final ValueChanged<bool>? onAutoRotateChanged;
  final VoidCallback onFollowSystem;
  final bool autoTurnActive;
  final VoidCallback? onAutoTurn;
  final bool einkOverride;
  final bool oledOverride;
  final VoidCallback? onTextReplacement;
  final VoidCallback? onListeningSource;
  final ReaderSettingsSection initialSection;
  final ValueChanged<bool>? onPreviewChanged;
  final VoidCallback? onMarks;
  final VoidCallback? onPresets;
  final VoidCallback? onAdvanced;

  @override
  State<ReaderAppearanceSheet> createState() => _ReaderAppearanceSheetState();
}

class _ReaderAppearanceSheetState
    extends ReaderSettingsState<ReaderAppearanceSheet>
    with SingleTickerProviderStateMixin {
  @override
  ReaderPreferences get initialPreferences => widget.initialValue;
  @override
  ValueChanged<ReaderPreferences> get onPreferencesChanged => widget.onChanged;

  late final AnimationController _expand;
  final _bodyKey = GlobalKey();
  final _contentsKey = GlobalKey();
  final _behaviorKey =
      GlobalKey<ReaderSettingsState<ReaderMoreSettingsSheet>>();
  String? _category;
  Rect? _categoryOrigin;
  Key? _activeAdjustment;
  bool _closing = false;
  bool _brightnessPending = false;
  late bool _autoRotate = widget.autoRotate;

  @override
  void initState() {
    super.initState();
    _expand = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      value: 1,
    );
    _category = switch (widget.initialSection) {
      ReaderSettingsSection.operations => 'operations',
      ReaderSettingsSection.listening => 'listening',
      _ => null,
    };
  }

  ReaderThemePreset get _displayPreset => widget.einkOverride
      ? ReaderThemePreset.eink
      : widget.oledOverride
      ? ReaderThemePreset.dark
      : value.themePreset;
  bool get _backgroundLocked => widget.einkOverride || widget.oledOverride;
  bool get _reduceMotion =>
      _displayPreset.isEink ||
      MediaQuery.disableAnimationsOf(context) ||
      PerformanceScope.reduceMotionOf(context) ||
      !PerformanceScope.of(context).motion;

  /// 分类内容总能退回分类网格：坞上只有「外观」「操作」两个入口，面板会
  /// 直达某个分类，网格里的其余分类（听书、书签等）也得走得到。
  bool get _nested => _category != null;
  bool get _alive => mounted && !_closing;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reduceMotion) _expand.value = 1;
  }

  void _apply(ReaderPreferences next) {
    if (!_alive) return;
    commitPreferences(next);
    if (_displayPreset.isEink) _expand.value = 1;
  }

  void _flushAll() {
    _behaviorKey.currentState?.flushPreferences();
    flushPreferences();
    if (_brightnessPending) {
      _brightnessPending = false;
      widget.onBrightnessEnd();
    }
  }

  void _preview(Key key, bool active) {
    if (!_alive || (!active && _activeAdjustment != key)) return;
    setState(() => _activeAdjustment = active ? key : null);
    widget.onPreviewChanged?.call(active);
  }

  void _endPreview() {
    if (_activeAdjustment == null) return;
    _activeAdjustment = null;
    widget.onPreviewChanged?.call(false);
  }

  void _close([VoidCallback? action]) {
    if (!_alive) return;
    _flushAll();
    _endPreview();
    _closing = true;
    Navigator.pop(context);
    action?.call();
  }

  void _returnCategories() {
    if (!_alive) return;
    _flushAll();
    _expand.stop();
    _endPreview();
    setState(() => _category = null);
  }

  void _openCategory(String category, Rect? origin) {
    if (!_alive) return;
    if (category == 'bookmarks') {
      _close(widget.onMarks);
      return;
    }
    _flushAll();
    _endPreview();
    setState(() {
      _categoryOrigin = origin;
      _category = category;
    });
    if (_reduceMotion) {
      _expand.value = 1;
    } else {
      _expand.forward(from: 0);
    }
  }

  Future<void> _openFontPicker() async {
    _flushAll();
    final selection = await showReaderFontPicker(
      context: context,
      preset: _displayPreset,
      currentPath: value.fontPath,
      currentName: value.fontName,
      onPickFont: widget.onPickFont,
      currentBuiltinSerif: value.builtinSerifFont,
    );
    if (!_alive || selection == null) return;
    _apply(
      value.copyWith(
        fontPath: selection.path,
        fontName: selection.name,
        builtinSerifFont: selection.builtinSerif,
      ),
    );
  }

  ReaderConfigValues _themeStyle(ReaderThemePreset theme) {
    final suffix = theme.isEink
        ? 'EInk'
        : theme.isDark
        ? 'Night'
        : '';
    return value.style.remove(['textColor$suffix']).update({
      'bgType$suffix': 0,
      'bgStr$suffix':
          '#${theme.backgroundColor.toARGB32().toRadixString(16).padLeft(8, '0')}',
      'textAccentColor$suffix':
          '#${theme.accentColor.toARGB32().toRadixString(16).padLeft(8, '0')}',
    });
  }

  ReaderPreferences _withCustomBackgroundImage(String path) {
    // 墨水屏纸色预设会强制纯白并绕过背景图；从背景行选用自定义图片时
    // 自动切离墨水屏纸色预设，使所选图片立刻生效。
    final nextPreset = value.themePreset == ReaderThemePreset.eink
        ? ReaderThemePreset.light
        : value.themePreset;
    final suffix = nextPreset.isDark ? 'Night' : '';
    return value.copyWith(
      themePreset: nextPreset,
      customImagePath: path,
      useCustomImage: true,
      clearCustomBackground: true,
      style: value.style.update({'bgType$suffix': 2, 'bgStr$suffix': path}),
    );
  }

  Future<void> _openBackgroundImagePicker() async {
    _flushAll();
    try {
      final image = await widget.onPickBackgroundImage?.call();
      if (!_alive || image == null) return;
      final previousPath = value.customImagePath;
      _apply(_withCustomBackgroundImage(image.path));
      flushPreferences();
      await _deleteUnusedBackgroundImage(previousPath);
    } catch (_) {
      if (mounted && !_closing) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('图片导入失败')));
      }
    }
  }

  Future<void> _deleteBackgroundImage() async {
    final previousPath = value.customImagePath;
    _apply(
      value.copyWith(
        useCustomImage: false,
        clearCustomImagePath: true,
        style: _themeStyle(value.themePreset),
      ),
    );
    flushPreferences();
    await _deleteUnusedBackgroundImage(previousPath);
  }

  Future<void> _deleteUnusedBackgroundImage(String path) async {
    if (path.isEmpty || value.customImagePath == path) return;
    for (final suffix in const ['', 'Night', 'EInk']) {
      if (value.style.integer('bgType$suffix') == 2 &&
          value.style.text('bgStr$suffix') == path) {
        return;
      }
    }
    await widget.onDeleteBackgroundImage?.call(path);
  }

  @override
  void dispose() {
    _flushAll();
    _closing = true;
    if (_activeAdjustment != null) {
      final preview = widget.onPreviewChanged;
      scheduleMicrotask(() => preview?.call(false));
    }
    _expand.dispose();
    super.dispose();
  }

  Widget _adjustment(Widget child, [Key? key]) {
    final active = _activeAdjustment != null;
    final visible = !active || key == _activeAdjustment;
    return Visibility(
      visible: visible,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: CustomPaint(
        painter: ReaderAdjustmentPlate(
          active && visible
              ? _displayPreset.sheetColor.withValues(alpha: .98)
              : Colors.transparent,
        ),
        child: child,
      ),
    );
  }

  Widget _buildClassic(BuildContext context) {
    final preset = _displayPreset;
    final noMotion = _reduceMotion;
    final media = MediaQuery.of(context);
    final inlineSection = switch (widget.initialSection) {
      ReaderSettingsSection.operations => ReaderBehaviorCategory.operations,
      ReaderSettingsSection.listening => ReaderBehaviorCategory.listening,
      _ => null,
    };
    Widget panel = ReaderSettingsTheme(
      preset: preset,
      child: Theme(
        data: ReaderPanelStyle.of(context, preset).theme(Theme.of(context)),
        child: MediaQuery(
          data: media.copyWith(
            disableAnimations: noMotion,
            highContrast: media.highContrast || preset.isEink,
          ),
          child: ReaderSettingsSheetFrame(
            preset: preset,
            title: '阅读设置',
            closeTooltip: '关闭排版设置',
            scrollKey: const ValueKey('reader-appearance-scroll'),
            maxHeightFactor: .82,
            onClose: _flushAll,
            children: [
              if (widget.deviceAvailable) _classicBrightnessRow(),
              _classicNegativeBrightnessRow(),
              if (widget.onAutoRotateChanged != null) _autoRotateRow(),
              const ReaderSettingsDivider(),
              _classicFontSizeRow(),
              _classicBackgroundRow(preset),
              ReaderTextColorRow(
                value: value,
                modeSuffix: preset.isEink
                    ? 'EInk'
                    : preset.isDark
                    ? 'Night'
                    : '',
                previewBackground: _backgroundLocked
                    ? preset.backgroundColor
                    : null,
                compact: true,
                onChanged: _apply,
              ),
              if (!_backgroundLocked && !preset.isEink)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  child: ReaderTextureGallery(value: value, onChanged: _apply),
                ),
              if (value.useCustomImage && !_backgroundLocked)
                _customImageSettings(classic: true),
              if (_backgroundLocked) _classicBackgroundLockNotice(preset),
              const ReaderSettingsDivider(),
              ReaderTurnSettings(value: value, onChanged: _apply),
              _spacingRow(),
              ReaderSettingsNavRow(label: '详细排版与标题', onTap: _openTypography),
              ReaderSettingsNavRow(label: '三模式颜色与背景', onTap: _openColors),
              ..._styleEntries(),
              const ReaderSettingsDivider(),
              _classicActionsRow(),
              // The dock's 操作/听书 entries open this panel directly. Archive
              // shows only that category; classic keeps its old one-screen
              // layout and appends the requested section inline so the entry
              // still lands on the thing it names.
              if (inlineSection != null) ...[
                const ReaderSettingsDivider(),
                _behavior(inlineSection),
              ],
            ],
          ),
        ),
      ),
    );
    panel = PerformanceScope(
      preferences: preset.isEink
          ? const PerformancePreferences(enabled: true)
          : PerformanceScope.of(context),
      explicitReduceMotion: noMotion,
      child: panel,
    );
    return PopScope<void>(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) return;
        _flushAll();
        _endPreview();
        _closing = true;
      },
      child: panel,
    );
  }

  /// Brightness: the old Material [Slider] plus 跟随系统. Dragging goes to the
  /// page immediately; release settles the device write and the last value.
  Widget _classicBrightnessRow() {
    const key = ValueKey('reader-brightness');
    void change(double level) {
      if (!_alive) return;
      setState(
        () => value = value.copyWith(
          brightness: level,
          followSystemBrightness: false,
        ),
      );
      _brightnessPending = true;
      widget.onBrightness(level);
    }

    return ReaderSettingsRow(
      label: '亮度',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final slider = Slider(
            key: key,
            value: value.followSystemBrightness
                ? widget.systemBrightness ?? value.brightness
                : value.brightness,
            min: 0.02,
            max: 1,
            onChanged: change,
            onChangeEnd: (level) {
              if (!_alive) return;
              change(level);
              _brightnessPending = false;
              widget.onBrightnessEnd();
              flushPreferences();
            },
            semanticFormatterCallback: (level) =>
                '亮度 ${(level * 100).round()}%',
          );
          final follow = TextButton(
            key: const ValueKey('reader-follow-system'),
            style: TextButton.styleFrom(
              foregroundColor: value.followSystemBrightness
                  ? _displayPreset.accentColor
                  : _displayPreset.mutedTextColor,
            ),
            onPressed: _toggleFollowSystem,
            child: const Text('跟随系统', style: TextStyle(fontSize: 12)),
          );
          if (constraints.maxWidth < 220) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [slider, follow],
            );
          }
          return Row(
            children: [
              Expanded(child: slider),
              const SizedBox(width: 4),
              follow,
            ],
          );
        },
      ),
    );
  }

  Widget _autoRotateRow() => ReaderSettingsSwitchRow(
    key: const ValueKey('reader-auto-rotate'),
    label: '自动旋转',
    value: _autoRotate,
    onChanged: (enabled) {
      setState(() => _autoRotate = enabled);
      widget.onAutoRotateChanged?.call(enabled);
    },
  );

  Widget _classicNegativeBrightnessRow() {
    const key = ValueKey('reader-negative-brightness');
    void change(double level, {bool finish = false}) {
      if (!_alive) return;
      _apply(value.copyWith(negativeBrightness: level));
      if (finish) flushPreferences();
    }

    return ReaderSettingsRow(
      label: '正文压暗',
      child: Slider(
        key: key,
        value: value.negativeBrightness,
        min: ReaderPreferences.minNegativeBrightness,
        max: ReaderPreferences.maxNegativeBrightness,
        divisions: 30,
        onChanged: change,
        onChangeEnd: (level) => change(level, finish: true),
        semanticFormatterCallback: (level) => '正文压暗 ${(level * 100).round()}%',
      ),
    );
  }

  Widget _classicFontSizeRow() => ReaderSettingsRow(
    label: '字号',
    child: _ClassicFontSizeStepper(
      value: value.fontSize,
      onChanged: (size) => _apply(value.copyWith(fontSize: size)),
    ),
  );

  Widget _classicBackgroundRow(ReaderThemePreset preset) => ReaderSettingsRow(
    label: '背景',
    child: LayoutBuilder(
      builder: (context, constraints) {
        final count = ReaderThemePreset.values.length + 1;
        final diameter = (constraints.maxWidth / count - 4)
            .clamp(24.0, 38.0)
            .toDouble();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final choice in ReaderThemePreset.values)
              _classicSwatch(preset, choice, diameter),
            _classicCustomImageSwatch(preset, diameter),
          ],
        );
      },
    ),
  );

  Widget _classicBackgroundLockNotice(ReaderThemePreset preset) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Text(
      widget.einkOverride ? '全局墨水屏模式已开启，背景跟随全局设置' : '全局 OLED 纯黑已开启，背景跟随全局设置',
      style: TextStyle(
        color: preset.paletteOf(context).mutedTextColor,
        fontSize: 12,
      ),
    ),
  );

  /// Background swatch: a ring on the selected choice, tap disabled while a
  /// global ink/OLED override owns the preset.
  Widget _classicSwatch(
    ReaderThemePreset preset,
    ReaderThemePreset choice,
    double diameter,
  ) {
    final selected =
        choice == _displayPreset &&
        (_backgroundLocked ||
            (!value.useCustomImage &&
                value.activeBackgroundType <= 0 &&
                value.customBackgroundColor == null));
    return Semantics(
      selected: selected,
      button: true,
      label: '${choice.label}阅读背景',
      child: InkWell(
        key: ValueKey('reader-theme-${choice.name}'),
        onTap: _backgroundLocked
            ? null
            : () => _apply(
                value.copyWith(
                  themePreset: choice,
                  clearCustomBackground: true,
                  useCustomImage: false,
                  style: _themeStyle(choice),
                ),
              ),
        borderRadius: BorderRadius.circular(diameter / 2),
        child: Container(
          width: diameter,
          height: diameter,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? preset.paletteOf(context).accentColor
                  : Colors.transparent,
              width: 1.3,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: choice.backgroundColor,
              border: Border.all(
                color: preset.paletteOf(context).borderColor,
                width: 0.5,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '阅',
              style: TextStyle(
                color: choice.textColor,
                fontSize: diameter * 13 / 38,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _classicCustomImageSwatch(ReaderThemePreset preset, double diameter) {
    final selected = value.useCustomImage && !_backgroundLocked;
    return Semantics(
      selected: selected,
      button: true,
      label: '自定义图片阅读背景',
      child: InkWell(
        key: const ValueKey('reader-theme-customImage'),
        onTap: _backgroundLocked
            ? null
            : () async {
                if (value.customImagePath.isEmpty) {
                  await _openBackgroundImagePicker();
                } else {
                  _apply(_withCustomBackgroundImage(value.customImagePath));
                }
              },
        borderRadius: BorderRadius.circular(diameter / 2),
        child: Container(
          width: diameter,
          height: diameter,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: preset.paletteOf(context).fieldColor,
            border: Border.all(
              color: selected
                  ? preset.paletteOf(context).accentColor
                  : preset.paletteOf(context).borderColor,
              width: selected ? 1.3 : 0.5,
            ),
          ),
          child: Icon(LucideIcons.image, size: diameter * .52),
        ),
      ),
    );
  }

  Widget _customImageSettings({bool classic = false}) => Column(
    children: [
      if (classic)
        ReaderSettingsRow(
          label: '遮罩浓度',
          child: Slider(
            key: const ValueKey('reader-custom-image-overlay-opacity'),
            value: value.customImageOverlayOpacity,
            min: 0,
            max: .8,
            divisions: 16,
            onChanged: (opacity) =>
                _apply(value.copyWith(customImageOverlayOpacity: opacity)),
            onChangeEnd: (_) => flushPreferences(),
            semanticFormatterCallback: (opacity) =>
                '遮罩浓度 ${(opacity * 100).round()}%',
          ),
        )
      else
        _slider(
          id: 'reader-custom-image-overlay-opacity',
          label: '遮罩浓度',
          current: value.customImageOverlayOpacity,
          min: 0,
          max: .8,
          divisions: 16,
          format: (opacity) => '${(opacity * 100).round()}%',
          apply: (preferences, opacity) =>
              preferences.copyWith(customImageOverlayOpacity: opacity),
        ),
      ReaderSettingsChipRow(
        children: [
          for (final mode in ReaderImageOverlayMode.values)
            ReaderSettingsChip(
              key: ValueKey('reader-image-overlay-${mode.name}'),
              label: _overlayModeLabel(mode),
              selected: value.customImageOverlayMode == mode,
              onTap: () => _apply(value.copyWith(customImageOverlayMode: mode)),
            ),
        ],
      ),
      ReaderSettingsChipRow(
        children: [
          ReaderSettingsChip(
            key: const ValueKey('reader-image-text-dark'),
            label: '深色文字',
            selected:
                !value.customImageLightText && value.explicitTextColor == null,
            onTap: () => _apply(
              value
                  .withManualTextColor(null)
                  .copyWith(customImageLightText: false),
            ),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-image-text-light'),
            label: '浅色文字',
            selected:
                value.customImageLightText && value.explicitTextColor == null,
            onTap: () => _apply(
              value
                  .withManualTextColor(null)
                  .copyWith(customImageLightText: true),
            ),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('reader-custom-image-replace'),
                onPressed: _openBackgroundImagePicker,
                icon: const Icon(LucideIcons.replace, size: 16),
                label: const Text('更换图片'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('reader-custom-image-delete'),
                onPressed: _deleteBackgroundImage,
                icon: const Icon(LucideIcons.trash, size: 16),
                label: const Text('删除图片'),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  static String _overlayModeLabel(ReaderImageOverlayMode mode) =>
      switch (mode) {
        ReaderImageOverlayMode.followText => '跟随文字',
        ReaderImageOverlayMode.black => '黑色遮罩',
        ReaderImageOverlayMode.white => '白色遮罩',
      };

  Widget _classicActionsRow() => Padding(
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
    child: Wrap(
      alignment: WrapAlignment.spaceEvenly,
      spacing: 4,
      runSpacing: 4,
      children: [
        _classicActionButton(
          key: const ValueKey('reader-auto-turn'),
          icon: widget.autoTurnActive
              ? LucideIcons.sliders_horizontal
              : LucideIcons.circle_play,
          label: widget.autoTurnActive ? '管理自动阅读' : '自动翻页',
          onTap: widget.onAutoTurn == null
              ? null
              : () => _close(widget.onAutoTurn),
        ),
        _classicActionButton(
          key: const ValueKey('reader-font-picker'),
          icon: LucideIcons.type,
          label: '字体',
          onTap: _openFontPicker,
        ),
        _classicActionButton(
          key: const ValueKey('reader-more-appearance'),
          icon: LucideIcons.sliders_horizontal,
          label: '更多设置',
          trailing: true,
          onTap: _openMore,
        ),
        if (widget.onMarks != null)
          _classicActionButton(
            key: const ValueKey('reader-settings-marks'),
            icon: LucideIcons.bookmark,
            label: '书签',
            onTap: () => _close(widget.onMarks),
          ),
      ],
    ),
  );

  Widget _classicActionButton({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool trailing = false,
  }) {
    final preset = _displayPreset;
    final chevron = trailing
        ? Icon(
            LucideIcons.chevron_right,
            size: 16,
            color: preset.paletteOf(context).mutedTextColor,
          )
        : null;
    return TextButton(
      key: key,
      onPressed: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 13)),
          if (chevron != null) ...[const SizedBox(width: 2), chevron],
        ],
      ),
    );
  }

  /// 更多设置 opens the existing full sheet (typography, operations, page,
  /// listening, video, text replacement, e-ink refresh). It is not a second
  /// preference owner: its values land back here and are flushed on close.
  Future<void> _openMore() async {
    _flushAll();
    final result = await showReaderMoreSettings(
      context: context,
      initialValue: value,
      einkOverride: widget.einkOverride,
      oledOverride: widget.oledOverride,
      backgroundLocked: _backgroundLocked,
      showListeningSource: widget.onListeningSource != null,
      onChanged: (next) {
        if (!_alive) return;
        adoptPreferences(next);
        widget.onChanged(next.normalized());
      },
    );
    if (!_alive) return;
    if (result == ReaderMoreSettingsResult.textReplacement) {
      _close(widget.onTextReplacement);
    } else if (result == ReaderMoreSettingsResult.listeningSource) {
      _close(widget.onListeningSource);
    }
  }

  List<Widget> _styleEntries() => [
    if (widget.onPresets != null)
      ReaderSettingsNavRow(
        label: '阅读预设',
        onTap: () => _close(widget.onPresets),
      ),
    if (widget.onAdvanced != null)
      ReaderSettingsNavRow(
        label: '高级样式',
        onTap: () => _close(widget.onAdvanced),
      ),
  ];

  Future<void> _openTypography() async {
    _flushAll();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => RawSystemInsets(
        child: StatefulBuilder(
          builder: (context, refresh) => ReaderSettingsTheme(
            preset: _displayPreset,
            child: ReaderSettingsSheetFrame(
              preset: _displayPreset,
              title: '详细排版与标题',
              closeTooltip: '关闭排版',
              scrollKey: const ValueKey('reader-full-typography'),
              onClose: _flushAll,
              children: [
                ReaderTypographySettings(
                  value: value,
                  backgroundLocked: _backgroundLocked,
                  onPickTitleFont: widget.onPickFont,
                  onChanged: (next) {
                    _apply(next);
                    refresh(() {});
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openColors() async {
    _flushAll();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => RawSystemInsets(
        child: StatefulBuilder(
          builder: (context, refresh) => ReaderSettingsTheme(
            preset: _displayPreset,
            child: ReaderSettingsSheetFrame(
              preset: _displayPreset,
              title: '三模式颜色与背景',
              closeTooltip: '关闭颜色',
              scrollKey: const ValueKey('reader-full-colors'),
              onClose: _flushAll,
              children: [
                ReaderStyleColors(
                  value: value,
                  backgroundLocked: _backgroundLocked,
                  onPickImage: widget.onPickBackgroundImage,
                  onChanged: (next) {
                    _apply(next);
                    refresh(() {});
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _slider({
    required String id,
    required String label,
    required double current,
    required double min,
    required double max,
    required int divisions,
    required String Function(double) format,
    required ReaderPreferences Function(ReaderPreferences, double) apply,
  }) {
    final key = ValueKey(id);
    final category = _category;
    void update(double next, {bool finish = false}) {
      if (!_alive || category != _category) return;
      _apply(apply(value, next));
      if (finish) flushPreferences();
    }

    return _adjustment(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ReaderValueSlider(
          sliderKey: key,
          label: label,
          value: current,
          min: min,
          max: max,
          divisions: divisions,
          format: format,
          preset: _displayPreset,
          onPreview: update,
          onCommitted: (next) => update(next, finish: true),
          onInteractionChanged: (active) => _preview(key, active),
        ),
      ),
      key,
    );
  }

  List<ReaderSettingsCategory> get _categories => [
    ReaderSettingsCategory(
      'font',
      '字体',
      CupertinoIcons.textformat,
      '${value.fontSize.round()} pt · ${value.fontWeight} 字重',
    ),
    ReaderSettingsCategory(
      'paragraph',
      '段落',
      CupertinoIcons.text_alignleft,
      '${value.lineHeight.toStringAsFixed(1)} 倍行距',
    ),
    const ReaderSettingsCategory(
      'page',
      '屏幕',
      CupertinoIcons.rectangle,
      '页边距 · 状态栏 · 阅读信息',
    ),
    ReaderSettingsCategory(
      'theme',
      '主题',
      CupertinoIcons.paintbrush,
      _displayPreset.label,
    ),
    // 翻页属于外观层面，坞上只有「外观」「操作」两个入口，所以它必须留在
    // 外观网格里，否则页面模式与翻页动画没有入口。
    ReaderSettingsCategory(
      'turn',
      '翻页',
      CupertinoIcons.arrow_left_right,
      value.pageMode == ReaderPageMode.scroll ? '滚动 · 跨章设置' : '翻页动画 · 页面模式',
    ),
    if (widget.initialSection != ReaderSettingsSection.appearance) ...[
      const ReaderSettingsCategory(
        'listening',
        '听书',
        CupertinoIcons.headphones,
        '跟随翻页 · 朗读高亮',
      ),
      ReaderSettingsCategory(
        'operations',
        '操作',
        CupertinoIcons.hand_draw,
        isLinuxDesktop ? '点击区域 · 正文替换' : '点击区域 · 音量键 · 正文替换',
      ),
      if (widget.onMarks != null)
        const ReaderSettingsCategory(
          'bookmarks',
          '书签',
          CupertinoIcons.bookmark,
          '保存阅读位置与摘录',
        ),
    ],
  ];

  String get _title => _category == null
      ? widget.initialSection == ReaderSettingsSection.appearance
            ? '外观'
            : '阅读设置'
      : _categories.where((item) => item.id == _category).firstOrNull?.title ??
            '阅读设置';

  Widget _typography(ReaderTypographyCategory category) =>
      ReaderTypographySettings(
        value: value,
        onChanged: _apply,
        backgroundLocked: _backgroundLocked,
        category: category,
        onPickTitleFont: widget.onPickFont,
        sliderBuilder: _slider,
        decorate: _adjustment,
      );

  Widget _behavior(ReaderBehaviorCategory category) => _adjustment(
    ReaderMoreSettingsSheet(
      key: _behaviorKey,
      initialValue: value,
      onChanged: _apply,
      einkOverride: widget.einkOverride,
      oledOverride: widget.oledOverride,
      backgroundLocked: _backgroundLocked,
      showListeningSource: widget.onListeningSource != null,
      category: category,
      embedded: true,
      onAction: (action) => _close(switch (action) {
        ReaderMoreSettingsResult.textReplacement => widget.onTextReplacement,
        ReaderMoreSettingsResult.listeningSource => widget.onListeningSource,
      }),
    ),
  );

  List<Widget> _items(BuildContext context) => switch (_category) {
    null => [
      ..._styleEntries(),
      ReaderSettingsCategoryGrid(
        categories: _categories,
        onSelected: _openCategory,
        reduceMotion: _reduceMotion,
      ),
    ],
    'font' => [
      _adjustment(
        ReaderSettingsNavRow(
          key: const ValueKey('reader-font-picker'),
          label: value.builtinSerifFont
              ? '字体 · 宋体'
              : value.fontName.isEmpty
              ? '字体'
              : '字体 · ${value.fontName}',
          onTap: _openFontPicker,
        ),
      ),
      _typography(ReaderTypographyCategory.font),
    ],
    'paragraph' => [
      _adjustment(_spacingRow()),
      _typography(ReaderTypographyCategory.paragraph),
    ],
    'page' => [
      if (widget.onAutoRotateChanged != null) _adjustment(_autoRotateRow()),
      _typography(ReaderTypographyCategory.page),
      if (widget.deviceAvailable) ...[
        _brightnessSlider(),
        _adjustment(_followSystem()),
      ],
      _negativeBrightnessSlider(),
      _behavior(ReaderBehaviorCategory.page),
    ],
    'theme' => [
      _adjustment(_backgroundChoices()),
      _adjustment(
        ReaderTextColorRow(
          value: value,
          modeSuffix: _displayPreset.isEink
              ? 'EInk'
              : _displayPreset.isDark
              ? 'Night'
              : '',
          previewBackground: _backgroundLocked
              ? _displayPreset.backgroundColor
              : null,
          onChanged: _apply,
        ),
      ),
      if (!_backgroundLocked && !_displayPreset.isEink)
        _adjustment(ReaderTextureGallery(value: value, onChanged: _apply)),
      ReaderStyleColors(
        value: value,
        backgroundLocked: _backgroundLocked,
        onChanged: _apply,
        onPickImage: widget.onPickBackgroundImage,
      ),
      if (value.useCustomImage && !_backgroundLocked) _customImageSettings(),
      if (_backgroundLocked)
        _adjustment(
          Text(
            widget.einkOverride
                ? '全局墨水屏模式已开启，背景跟随全局设置'
                : '全局 OLED 纯黑已开启，背景跟随全局设置',
            style: TextStyle(
              color: _displayPreset.mutedTextColor,
              fontSize: 12,
            ),
          ),
        ),
      _behavior(ReaderBehaviorCategory.theme),
    ],
    'turn' => [
      _adjustment(ReaderTurnSettings(value: value, onChanged: _apply)),
      _autoTurn(),
      _behavior(ReaderBehaviorCategory.turn),
    ],
    'listening' => [_behavior(ReaderBehaviorCategory.listening)],
    _ => [
      _adjustment(ReaderTurnSettings(value: value, onChanged: _apply)),
      _autoTurn(),
      _behavior(ReaderBehaviorCategory.operations),
    ],
  };

  @override
  Widget build(BuildContext context) {
    // Classic restores the pre-#291 one-screen panel; archive keeps the
    // Wenku8 category grid. Both branches own the same [value] (and therefore
    // the same 120ms commit/flush), so a style switch under an open sheet
    // loses neither a draft value nor the last pending write.
    if (AppUiScope.isClassic(context)) return _buildClassic(context);
    final preset = _displayPreset;
    final noMotion = _reduceMotion;
    final media = MediaQuery.of(context);
    Widget panel = ReaderSettingsTheme(
      preset: preset,
      child: Theme(
        data: ReaderPanelStyle.of(context, preset).theme(Theme.of(context)),
        child: MediaQuery(
          data: media.copyWith(
            disableAnimations: noMotion,
            highContrast: media.highContrast || preset.isEink,
          ),
          child: Builder(
            builder: (context) {
              final body = SingleChildScrollView(
                key: ValueKey('reader-settings-scroll-${_category ?? 'grid'}'),
                primary: false,
                // Freeze scrolling as well as layout while a value owns the pointer.
                physics: _activeAdjustment == null
                    ? null
                    : const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                child: _category == null
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: _items(context),
                      )
                    : ReaderPanelSections(
                        transparent: _activeAdjustment != null,
                        children: _items(context),
                      ),
              );
              final contents = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _adjustment(
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                      child: Row(
                        children: [
                          if (_nested)
                            GlassIconButton(
                              key: const ValueKey('reader-settings-back'),
                              icon: CupertinoIcons.chevron_back,
                              label:
                                  widget.initialSection ==
                                      ReaderSettingsSection.appearance
                                  ? '返回外观分类'
                                  : '返回阅读设置分类',
                              onPressed: _returnCategories,
                            )
                          else
                            const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _title,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          GlassIconButton(
                            key: const ValueKey('reader-settings-close'),
                            icon: CupertinoIcons.xmark,
                            label: '关闭$_title',
                            onPressed: _close,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Flexible(
                    child: SizedBox(
                      key: _bodyKey,
                      child: AnimatedBuilder(
                        animation: _expand,
                        child: body,
                        builder: (context, child) {
                          final progress = _category == null || noMotion
                              ? 1.0
                              : Curves.easeOutCubic.transform(_expand.value);
                          return ClipPath(
                            key: const ValueKey(
                              'reader-settings-category-reveal',
                            ),
                            clipper: ReaderCategoryRevealClipper(
                              _categoryOrigin,
                              _bodyKey,
                              progress,
                            ),
                            child: Opacity(
                              opacity: .35 + progress * .65,
                              child: child,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
              final retainedContents = KeyedSubtree(
                key: _contentsKey,
                child: contents,
              );
              return DecoratedBox(
                decoration: ReaderPanelStyle.of(
                  context,
                  preset,
                ).decoration(transparent: _activeAdjustment != null),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: media.size.height * .82,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: media.padding.bottom + media.viewInsets.bottom,
                      ),
                      // A zero-duration RenderAnimatedSize notifies from its
                      // own layout on this SDK. Bypass it for reduced motion;
                      // a GlobalKey retains active slider state if that policy
                      // changes at runtime. Preview preserves every layout slot
                      // and therefore does not need a new size transition.
                      child: noMotion
                          ? retainedContents
                          : AnimatedSize(
                              duration: const Duration(milliseconds: 320),
                              alignment: Alignment.topCenter,
                              curve: Curves.easeOutCubic,
                              child: retainedContents,
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    // Keep scope ancestry stable when the user changes paper or runtime
    // motion settings; an active slider must never be remounted mid-pointer.
    panel = PerformanceScope(
      preferences: preset.isEink
          ? const PerformancePreferences(enabled: true)
          : PerformanceScope.of(context),
      explicitReduceMotion: noMotion,
      child: panel,
    );
    return PopScope<void>(
      canPop: !_nested,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _flushAll();
          _endPreview();
          _closing = true;
        } else if (_nested) {
          _returnCategories();
        }
      },
      child: panel,
    );
  }

  Widget _brightnessSlider() {
    const key = ValueKey('reader-brightness');
    void change(double level) {
      if (!_alive || _category != 'page') return;
      setState(
        () => value = value.copyWith(
          brightness: level,
          followSystemBrightness: false,
        ),
      );
      _brightnessPending = true;
      widget.onBrightness(level);
    }

    return _adjustment(
      ReaderValueSlider(
        sliderKey: key,
        label: '亮度',
        value: value.followSystemBrightness
            ? widget.systemBrightness ?? value.brightness
            : value.brightness,
        min: .02,
        max: 1,
        format: (n) => '${(n * 100).round()}%',
        preset: _displayPreset,
        onPreview: change,
        onCommitted: (level) {
          if (!_alive || _category != 'page') return;
          change(level);
          _brightnessPending = false;
          widget.onBrightnessEnd();
        },
        onInteractionChanged: (active) => _preview(key, active),
      ),
      key,
    );
  }

  Widget _negativeBrightnessSlider() => _slider(
    id: 'reader-negative-brightness',
    label: '正文压暗',
    current: value.negativeBrightness,
    min: ReaderPreferences.minNegativeBrightness,
    max: ReaderPreferences.maxNegativeBrightness,
    divisions: 30,
    format: (level) => '${(level * 100).round()}%',
    apply: (preferences, level) =>
        preferences.copyWith(negativeBrightness: level),
  );

  /// One shared action for both renderers: settle pending edits, flip the
  /// local display flag, then let the reader page apply/receive the device
  /// brightness. Classic used to bind the Align-returning builder itself as
  /// `onPressed`, so a tap only built a discarded widget.
  void _toggleFollowSystem() {
    if (!_alive) return;
    _flushAll();
    setState(
      () => value = value.copyWith(
        followSystemBrightness: !value.followSystemBrightness,
      ),
    );
    widget.onFollowSystem();
  }

  Widget _followSystem() => Align(
    alignment: Alignment.centerRight,
    child: GlassTextButton(
      key: const ValueKey('reader-follow-system'),
      compact: true,
      selected: value.followSystemBrightness,
      onPressed: _toggleFollowSystem,
      child: const Text('跟随系统', style: TextStyle(fontSize: 12)),
    ),
  );

  Widget _autoTurn() => _adjustment(
    ReaderSettingsNavRow(
      key: const ValueKey('reader-auto-turn'),
      label: widget.autoTurnActive ? '管理自动阅读' : '自动翻页',
      icon: widget.autoTurnActive
          ? LucideIcons.sliders_horizontal
          : LucideIcons.circle_play,
      onTap: widget.onAutoTurn == null ? null : () => _close(widget.onAutoTurn),
    ),
  );

  Widget _spacingRow() => ReaderSettingsRow(
    label: '间距',
    child: ReaderSettingsChipRow(
      children: [
        for (final option in const [
          ('compact', '紧凑', 1.0, 1.0, 12.0, 8.0),
          ('standard', '标准', 1.2, 2.0, 20.0, 16.0),
          ('loose', '宽松', 1.6, 4.0, 32.0, 28.0),
        ])
          ReaderSettingsChip(
            key: ValueKey('reader-spacing-${option.$1}'),
            label: option.$2,
            selected:
                (value.lineHeight - option.$3).abs() < .001 &&
                (value.paragraphSpacing - option.$4).abs() < .001 &&
                (value.paddingLeft - option.$5).abs() < .001 &&
                (value.paddingRight - option.$5).abs() < .001 &&
                (value.paddingTop - option.$6).abs() < .001 &&
                (value.paddingBottom - option.$6).abs() < .001,
            onTap: () => _apply(
              value.copyWith(
                lineHeight: option.$3,
                paragraphSpacing: option.$4,
                horizontalPadding: option.$5,
                verticalPadding: option.$6,
                style: value.style.update({
                  'paddingLeft': option.$5,
                  'paddingRight': option.$5,
                  'paddingTop': option.$6,
                  'paddingBottom': option.$6,
                }),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _backgroundChoices() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final choice in ReaderThemePreset.values)
          Semantics(
            selected:
                choice == _displayPreset &&
                (_backgroundLocked ||
                    (!value.useCustomImage &&
                        value.activeBackgroundType <= 0 &&
                        value.customBackgroundColor == null)),
            button: true,
            label: '${choice.label}阅读背景',
            child: GlassTextButton(
              key: ValueKey('reader-theme-${choice.name}'),
              selected:
                  choice == _displayPreset &&
                  (_backgroundLocked ||
                      (!value.useCustomImage &&
                          value.activeBackgroundType <= 0 &&
                          value.customBackgroundColor == null)),
              onPressed: _backgroundLocked
                  ? null
                  : () => _apply(
                      value.copyWith(
                        themePreset: choice,
                        clearCustomBackground: true,
                        useCustomImage: false,
                        style: _themeStyle(choice),
                      ),
                    ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: choice.backgroundColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: _displayPreset.borderColor),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(choice.label),
                ],
              ),
            ),
          ),
        _customImageChoice(),
      ],
    ),
  );

  Widget _customImageChoice() {
    final selected = value.useCustomImage && !_backgroundLocked;
    return Semantics(
      selected: selected,
      button: !_backgroundLocked,
      enabled: !_backgroundLocked,
      label: '自定义图片阅读背景',
      child: GlassTextButton(
        key: const ValueKey('reader-theme-customImage'),
        selected: selected,
        onPressed: _backgroundLocked
            ? null
            : () async {
                if (value.customImagePath.isEmpty) {
                  await _openBackgroundImagePicker();
                } else {
                  _apply(_withCustomBackgroundImage(value.customImagePath));
                }
              },
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.image, size: 18),
            const SizedBox(width: 6),
            const Text('自定义图片'),
          ],
        ),
      ),
    );
  }
}

/// 字号步进器：A− / 当前字号 / A+（pre-#291 panel control，M3 之前的圆角块）。
class _ClassicFontSizeStepper extends StatelessWidget {
  const _ClassicFontSizeStepper({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final preset = ReaderSettingsTheme.of(context);
    // 官方 `rm4.e.k()/l()`：A−/A+ 在档位表上走一格（不是 ±1pt），
    // 到了首/末档就没有下一格，按钮自动置灰。
    final index = ReaderPreferences.fontSizeIndex(value);
    final previous = index > 0 ? ReaderPreferences.fontSizes[index - 1] : null;
    final next = index < ReaderPreferences.fontSizes.length - 1
        ? ReaderPreferences.fontSizes[index + 1]
        : null;
    Widget end({
      required String glyph,
      required double fontSize,
      required double? target,
      required String tooltip,
      required Key key,
    }) {
      return Expanded(
        child: Tooltip(
          message: tooltip,
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(90),
            onTap: target == null ? null : () => onChanged(target),
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: preset.paletteOf(context).fieldColor,
                borderRadius: BorderRadius.circular(90),
              ),
              child: Text(
                glyph,
                style: TextStyle(
                  color: preset.paletteOf(context).textColor,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      key: const ValueKey('reader-font-size'),
      child: Row(
        children: [
          end(
            key: const ValueKey('reader-font-size-decrease'),
            glyph: 'A−',
            fontSize: 14,
            target: previous,
            tooltip: '减小字号',
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              ReaderPreferences.snapFontSize(value).round().toString(),
              style: TextStyle(
                color: preset.paletteOf(context).accentColor,
                fontSize: 13,
              ),
            ),
          ),
          end(
            key: const ValueKey('reader-font-size-increase'),
            glyph: 'A+',
            fontSize: 20,
            target: next,
            tooltip: '增大字号',
          ),
        ],
      ),
    );
  }
}
