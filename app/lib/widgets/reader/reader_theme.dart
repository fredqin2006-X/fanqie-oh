import 'package:flutter/material.dart';

import '../../services/app_theme.dart';
import '../../services/theme_package.dart';
import '../../services/app_style_tokens.dart';
import '../../services/reader_background_textures.dart';
import '../../services/reader_preferences.dart';

/// 阅读页右下角两颗动作钮（看 / 听）的直径。
///
/// 取听书胶囊里那圈圆形封面的尺寸（`AudioFloatingPlayer._width/_height`
/// 里的 42dp），两颗钮原先照官方资源按 56dp 摆，比胶囊里的图书封面大出
/// 三分之一，压在正文上也显得重。缩到 42 后与胶囊同高，两处并排时视线
/// 不再被按钮抢走；「看」展开成提示条时的宽高也按这个比例一起缩。
const double kReaderActionSize = 42;

/// Resolves the global package without changing the saved reader preset.
class ReaderThemePalette {
  const ReaderThemePalette(this.preset, this.colors);
  final ReaderThemePreset preset;
  final ThemeColors? colors;
  Color get backgroundColor => colors?.background ?? preset.backgroundColor;
  Color get textColor => colors?.text ?? preset.textColor;
  Color get mutedTextColor => colors?.muted ?? preset.mutedTextColor;
  Color get accentColor => colors?.accent ?? preset.accentColor;
  Color get panelColor => colors?.card ?? preset.panelColor;
  Color get fieldColor => colors == null
      ? preset.fieldColor
      : Color.alphaBlend(textColor.withValues(alpha: .05), panelColor);
  Color get borderColor => colors?.line ?? preset.borderColor;
  Color get sheetColor => colors?.card ?? preset.sheetColor;
  Color get selectionAccentColor =>
      colors?.accent ?? preset.selectionAccentColor;
  Color get selectionWashColor => selectionAccentColor.withValues(alpha: .16);
  Color get selectionHandleColor =>
      colors?.accent ?? preset.selectionHandleColor;
  Color get selectionUnderlineColor => selectionHandleColor;
  Color get narrationHighlightColor => colors == null
      ? preset.narrationHighlightColor
      : Color.alphaBlend(textColor.withValues(alpha: .10), backgroundColor);
  Color get dialogueHighlightColor => colors == null
      ? preset.dialogueHighlightColor
      : Color.alphaBlend(accentColor.withValues(alpha: .12), backgroundColor);
  Color get paraCommentMentionColor => accentColor;
  Color get paraCommentTextColor => textColor;
}

extension ReaderThemeColors on ReaderThemePreset {
  ReaderThemePalette paletteOf(BuildContext context) => ReaderThemePalette(
    this,
    isEink || einkModeNotifier.value ? null : ThemeColors.of(context),
  );
  bool get isDark => this == ReaderThemePreset.dark;

  /// #15/#9 墨水屏：纯黑白，不走任何色调推导，墨水屏量化时不产生灰阶。
  bool get isEink => this == ReaderThemePreset.eink;

  /// 全局 OLED 纯黑：只给夜间底色降为 #000000 省电，面板 / 字段仍用近黑
  /// + 描边，避免纯黑把正文、弹层边界一起吞掉。只在深色外观下生效；
  /// 生效时阅读页被强制到夜间预设（见 reader_page 的 _effectivePreset），
  /// 与墨水屏一致。
  bool get isOled => isDark && oledActive();

  String get label => switch (this) {
    ReaderThemePreset.light => '米白',
    ReaderThemePreset.eyeCare => '青绿',
    ReaderThemePreset.parchment => '纸张',
    ReaderThemePreset.dark => '夜间',
    ReaderThemePreset.eink => '墨水屏',
    ReaderThemePreset.mistBlue => '雾蓝',
  };

  Color get backgroundColor => switch (this) {
    ReaderThemePreset.light => const Color(0xFFFAF9F6),
    ReaderThemePreset.eyeCare => const Color(0xFFE8F1DF),
    ReaderThemePreset.parchment => const Color(0xFFF3E4C2),
    ReaderThemePreset.dark => isOled ? Colors.black : const Color(0xFF171717),
    ReaderThemePreset.eink => Colors.white,
    ReaderThemePreset.mistBlue => const Color(0xFFD8E4F0),
  };

  Color get textColor => switch (this) {
    ReaderThemePreset.light => const Color(0xFF292724),
    ReaderThemePreset.eyeCare => const Color(0xFF273128),
    ReaderThemePreset.parchment => const Color(0xFF493D2B),
    ReaderThemePreset.dark => const Color(0xFFD2D2D2),
    ReaderThemePreset.eink => Colors.black,
    ReaderThemePreset.mistBlue => const Color(0xFF243447),
  };

  Color get accentColor => switch (this) {
    ReaderThemePreset.mistBlue => const Color(0xFF3D668C),
    ReaderThemePreset.eyeCare => const Color(0xFF4F6F52),
    ReaderThemePreset.dark => const Color(0xFFE9AD82),
    ReaderThemePreset.eink => Colors.black,
    _ => const Color(0xFF9B6743),
  };

  Color get mutedTextColor {
    if (isEink) return Colors.black;
    // 纯黑底上 60% 的前景色只剩 #7E7E7E，12sp 提示字偏灰；OLED 用固定值。
    if (isOled) return const Color(0xFF9E9A94);
    return textColor.withValues(alpha: 0.6);
  }

  /// 官方每个阅读主题一个选区强调色(un4.j.t / ReaderCommonColor.getHighlightColor
  /// 的 b4e-b4i 资源表):light #FA6725、parchment(纸) #CC8114、eyeCare(绿)
  /// #65992E;官方另有蓝色主题 #3D85CC,我们暂无对应预设。夜间走同一橙。
  Color get selectionAccentColor => switch (this) {
    ReaderThemePreset.mistBlue => const Color(0xFF3D85CC),
    ReaderThemePreset.parchment => const Color(0xFFCC8114),
    ReaderThemePreset.eyeCare => const Color(0xFF65992E),
    ReaderThemePreset.eink => Colors.black,
    _ => const Color(0xFFFA6725),
  };

  /// The wash behind a text selection. 官方 markingConfig.b()(ReaderViewLayout
  /// 的 ie5.a 实现)= un4.j.C(theme, 0.16f) —— 强调色 @ 16%,C 会整体重设
  /// alpha,所以夜间也是 16% 橙。
  Color get selectionWashColor => selectionAccentColor.withValues(alpha: 0.16);

  /// 控点实色(un4.j.t):夜间降到 60% 的橙,其余主题用强调色原色。
  Color get selectionHandleColor =>
      isDark ? const Color(0x99FA6725) : selectionAccentColor;

  /// 划线下划线 = 强调色实色(官方 markingConfig.d() = un4.j.B(theme)),
  /// 不是正文色;夜间自带 60% alpha。
  Color get selectionUnderlineColor => selectionHandleColor;

  /// 朗读句高亮底色（默认值）：取**当前背景加深**，而不是固定暖黄。
  ///
  /// 浅色纸面用正文色压 10% 混进背景，得到同色系里深一档的底；夜间主题的
  /// 正文色是浅色，混出来自然是「提亮」，白字仍读得清。墨水屏保留淡黑灰，
  /// 避免彩色底把残影放大。
  ///
  /// 用户可在「设置 → 听书 → 高亮颜色」里覆盖（见
  /// [ReaderPreferences.narrationHighlightColor]）。
  Color get narrationHighlightColor => isEink
      ? Colors.black.withValues(alpha: 0.10)
      : Color.alphaBlend(textColor.withValues(alpha: 0.10), backgroundColor);

  /// Dialogue uses a quiet theme accent, separate from the playback color.
  Color get dialogueHighlightColor => Color.alphaBlend(
    accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
    backgroundColor,
  );

  Color get panelColor {
    if (isEink) return Colors.white;
    // OLED：纯黑页面上的浮层必须比底色亮一档，否则面板边界消失。
    if (isOled) return const Color(0xFF0C0C0E);
    return Color.alphaBlend(
      isDark ? const Color(0x0DFFFFFF) : const Color(0x99FFFFFF),
      backgroundColor,
    );
  }

  Color get fieldColor {
    if (isEink) return Colors.white;
    if (isOled) return const Color(0xFF141417);
    return Color.alphaBlend(
      textColor.withValues(alpha: isDark ? 0.06 : 0.035),
      panelColor,
    );
  }

  Color get borderColor {
    if (isEink) return Colors.black;
    if (isOled) return const Color(0xFF2E2E34);
    return textColor.withValues(alpha: 0.09);
  }

  /// 排版面板表面 = 阅读页背景本身(官方 bottombar/t.java 直接把面板根
  /// View 设为 readerConfig.getBackgroundColor(),面板与页面同色);chip/
  /// 控件底色另走 fieldColor(官方是白色 5% 叠加,x4 色表)。
  /// OLED 例外：页面是 #000000 时面板也铺黑就分不清边界了，改取近黑档，
  /// 与 theme() 的 bottomSheetTheme 保持一致。
  Color get sheetColor => isOled ? panelColor : backgroundColor;

  /// @ 提及高亮（段评正文）。
  Color get paraCommentMentionColor => accentColor;

  /// 段评评论正文色，评论行与回复共用。
  Color get paraCommentTextColor => textColor;

  /// Built themes per preset, keyed by the base theme's identity. `fromSeed`
  /// runs a full HCT palette build and `textTheme.apply` copies ~90 text
  /// styles, and the reader calls this on every setState (selection drags,
  /// sliders re-run it per frame) — rebuilding identical instances each time
  /// is pure waste. The app's base theme is a constant instance between hot
  /// reloads, so an identity check recomputes only when it actually changes.
  static final Map<(ReaderThemePreset, bool), (ThemeData, ThemeData)>
  _themeCache = {};

  ThemeData theme(ThemeData base) {
    // OLED 开关会改变色板，缓存键必须带上它，否则关灯后仍拿旧主题。
    final key = (this, isOled);
    final cached = _themeCache[key];
    if (cached != null && identical(cached.$1, base)) return cached.$2;
    final original = _buildTheme(base);
    final colors = isEink || einkModeNotifier.value
        ? null
        : base.extension<ThemeColors>();
    final built =
        colors?.apply(
          original,
          radius: base.extension<AppStyleTokens>()?.panelRadius,
        ) ??
        original;
    _themeCache[key] = (base, built);
    return built;
  }

  ThemeData _buildTheme(ThemeData base) {
    // 墨水屏不走 fromSeed：HCT 色调推导会产生大量灰阶，在墨水屏上被量化
    // 成抖动/残影。直接给纯黑白 ColorScheme。
    final scheme = isEink
        ? const ColorScheme(
            brightness: Brightness.light,
            primary: Colors.black,
            onPrimary: Colors.white,
            primaryContainer: Colors.white,
            onPrimaryContainer: Colors.black,
            secondary: Colors.black,
            onSecondary: Colors.white,
            secondaryContainer: Colors.white,
            onSecondaryContainer: Colors.black,
            tertiary: Colors.black,
            onTertiary: Colors.white,
            surface: Colors.white,
            onSurface: Colors.black,
            surfaceContainerLowest: Colors.white,
            surfaceContainerLow: Colors.white,
            surfaceContainer: Colors.white,
            surfaceContainerHigh: Colors.white,
            surfaceContainerHighest: Colors.white,
            onSurfaceVariant: Colors.black,
            outline: Colors.black,
            outlineVariant: Colors.black,
            error: Colors.black,
            onError: Colors.white,
            errorContainer: Colors.white,
            onErrorContainer: Colors.black,
          )
        : ColorScheme.fromSeed(
            seedColor: accentColor,
            brightness: isDark ? Brightness.dark : Brightness.light,
          ).copyWith(
            primary: accentColor,
            onPrimary: isDark ? backgroundColor : Colors.white,
            surface: panelColor,
            onSurface: textColor,
            onSurfaceVariant: mutedTextColor,
            // OLED：种子推导出的棕灰在纯黑上会发亮；表面层次换成与全局
            // OLED 色板一致的近黑档，弹层 / 插图占位不再冒出一块暖灰。
            surfaceContainerLowest: isOled ? Colors.black : null,
            surfaceContainerLow: isOled ? const Color(0xFF0C0C0E) : null,
            surfaceContainer: isOled ? const Color(0xFF121215) : null,
            surfaceContainerHigh: isOled ? const Color(0xFF17171A) : null,
            surfaceContainerHighest: isOled ? const Color(0xFF1F1F23) : null,
            outlineVariant: isOled ? const Color(0xFF2E2E34) : null,
          );
    return base.copyWith(
      extensions: isEink
          ? [
              for (final extension in base.extensions.values)
                if (extension is! ThemePresentation &&
                    extension is! ThemeColors)
                  extension,
            ]
          : null,
      colorScheme: scheme,
      disabledColor: textColor.withValues(alpha: 0.38),
      scaffoldBackgroundColor: backgroundColor,
      // Chip 的半透明选中色绘在默认 Material 画布上，底色也须跟随阅读预设。
      canvasColor: backgroundColor,
      textTheme: base.textTheme.apply(
        bodyColor: textColor,
        displayColor: textColor,
      ),
      // Note: AppTheme fixes ListTile text colours explicitly; changing only
      // colorScheme leaves light-app/dark-reader chapter titles dark on dark.
      // See .agents/notes/implemented/bug-fix/2026-10-15-reader-directory-theme.md.
      listTileTheme: base.listTileTheme.copyWith(
        textColor: textColor,
        iconColor: mutedTextColor,
        selectedColor: accentColor,
        titleTextStyle: (base.listTileTheme.titleTextStyle ?? const TextStyle())
            .copyWith(color: textColor),
        subtitleTextStyle:
            (base.listTileTheme.subtitleTextStyle ?? const TextStyle())
                .copyWith(color: mutedTextColor),
      ),
      iconTheme: base.iconTheme.copyWith(color: mutedTextColor),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        fillColor: fieldColor,
        hintStyle: TextStyle(color: mutedTextColor),
        prefixIconColor: mutedTextColor,
        suffixIconColor: mutedTextColor,
      ),
      // 阅读明暗独立于软件主题，chip 子主题中的具体色值也须跟随阅读预设。
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: fieldColor,
        // ChoiceChip（笔记筛选 / 搜索排序）选中背景读 secondarySelectedColor，
        // FilterChip 选中读 selectedColor，两个字段都要覆盖。
        selectedColor: accentColor.withValues(alpha: 0.12),
        secondarySelectedColor: accentColor.withValues(alpha: 0.12),
        labelStyle: (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
          color: textColor,
        ),
      ),
      // 与 chipTheme 同一类泄漏：base 的 dialog / card / popup 子主题在构造时
      // 就按软件明暗解析好了具体色值，copyWith 只换 colorScheme 不会重算它们，
      // 深色软件 + 浅色阅读时弹出的对话框标题 / 卡片 / 菜单仍会漏出深色。这里
      // 一并补全，让阅读弹层配色自成一套。SnackBar 反过来保持跟随软件（深色
      // 吐司在白底阅读上才看得见），故意不覆盖。
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: sheetColor,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: (base.dialogTheme.titleTextStyle ?? const TextStyle())
            .copyWith(color: textColor),
        contentTextStyle:
            (base.dialogTheme.contentTextStyle ?? const TextStyle()).copyWith(
              color: mutedTextColor,
            ),
      ),
      cardTheme: base.cardTheme.copyWith(
        color: panelColor,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(
        color: panelColor,
        surfaceTintColor: Colors.transparent,
      ),
      // Divider 优先读 dividerTheme.color，只设 dividerColor 会被它盖住。
      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 0.6,
        space: 1,
      ),
      dividerColor: borderColor,
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: accentColor,
        inactiveTrackColor: borderColor,
        thumbColor: accentColor,
        overlayColor: accentColor.withValues(alpha: 0.12),
        trackHeight: 3,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: panelColor,
        surfaceTintColor: Colors.transparent,
        dragHandleColor: mutedTextColor.withValues(alpha: 0.3),
      ),
    );
  }
}

/// WCAG AA minimum contrast ratio for normal reading text.
const double kReaderLowContrastThreshold = 4.5;

/// WCAG 2.1 relative-luminance contrast ratio between two opaque colors (1..21).
double readerColorContrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// Formats a color as `#RRGGBB` when opaque, or `#AARRGGBB` otherwise.
String formatReaderHexColor(Color color) {
  final argb = color.toARGB32();
  if ((argb >> 24 & 0xff) == 0xff) {
    return '#${(argb & 0x00ffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }
  return '#${argb.toRadixString(16).padLeft(8, '0').toUpperCase()}';
}

/// A curated reading ink swatch shown in the reader text color picker.
@immutable
class ReaderTextColorSwatch {
  const ReaderTextColorSwatch({
    required this.id,
    required this.label,
    required this.color,
  });

  final String id;
  final String label;
  final Color color;
}

const List<ReaderTextColorSwatch> kReaderDayTextColorSwatches = [
  ReaderTextColorSwatch(id: 'charcoal', label: '墨炭', color: Color(0xFF292724)),
  ReaderTextColorSwatch(id: 'inkBlack', label: '纯黑', color: Color(0xFF141414)),
  ReaderTextColorSwatch(id: 'warmBrown', label: '暖棕', color: Color(0xFF493D2B)),
  ReaderTextColorSwatch(id: 'pineGreen', label: '松绿', color: Color(0xFF1E3A2F)),
  ReaderTextColorSwatch(id: 'slateBlue', label: '靛青', color: Color(0xFF1F3552)),
  ReaderTextColorSwatch(id: 'burgundy', label: '绛褐', color: Color(0xFF5A2A27)),
  ReaderTextColorSwatch(id: 'graphite', label: '烟灰', color: Color(0xFF4A4A4A)),
];

const List<ReaderTextColorSwatch> kReaderNightTextColorSwatches = [
  ReaderTextColorSwatch(id: 'softWhite', label: '柔白', color: Color(0xFFD2D2D2)),
  ReaderTextColorSwatch(id: 'pureWhite', label: '纯白', color: Color(0xFFF2F2F2)),
  ReaderTextColorSwatch(id: 'warmCream', label: '暖米', color: Color(0xFFD8CCB8)),
  ReaderTextColorSwatch(id: 'softMint', label: '护眼青', color: Color(0xFFB7D3BE)),
  ReaderTextColorSwatch(id: 'nightBlue', label: '雾蓝', color: Color(0xFFB8CCE0)),
  ReaderTextColorSwatch(id: 'warmAmber', label: '琥珀', color: Color(0xFFE2C290)),
  ReaderTextColorSwatch(id: 'mutedGray', label: '暗灰', color: Color(0xFF9A9A9A)),
];

const List<ReaderTextColorSwatch> kReaderEinkTextColorSwatches = [
  ReaderTextColorSwatch(id: 'einkBlack', label: '纯黑', color: Color(0xFF000000)),
  ReaderTextColorSwatch(id: 'einkDeep', label: '浓炭', color: Color(0xFF1A1A1A)),
  ReaderTextColorSwatch(id: 'einkDark', label: '深灰', color: Color(0xFF333333)),
  ReaderTextColorSwatch(id: 'einkMid', label: '中灰', color: Color(0xFF555555)),
  ReaderTextColorSwatch(id: 'einkWarm', label: '暖墨', color: Color(0xFF2B2118)),
  ReaderTextColorSwatch(id: 'einkSlate', label: '青墨', color: Color(0xFF1B2D3E)),
];

List<ReaderTextColorSwatch> readerTextColorSwatchesForMode(String suffix) {
  switch (suffix) {
    case 'Night':
      return kReaderNightTextColorSwatches;
    case 'EInk':
      return kReaderEinkTextColorSwatches;
    default:
      return kReaderDayTextColorSwatches;
  }
}

extension ReaderPreferencesThemeColors on ReaderPreferences {
  String get styleModeSuffix => themePreset.isEink
      ? 'EInk'
      : themePreset.isDark
      ? 'Night'
      : '';

  /// Mode suffix that accounts for global e-ink override as well as the saved
  /// [themePreset].
  String get effectiveColorModeSuffix =>
      einkModeNotifier.value ? 'EInk' : styleModeSuffix;

  bool get _bypassesReaderBackground =>
      themePreset.isEink || themePreset.isOled || einkModeNotifier.value;

  int get activeBackgroundType => _bypassesReaderBackground
      ? 0
      : style.integer('bgType$styleModeSuffix', -1);
  String get activeBackgroundPath => _bypassesReaderBackground
      ? ''
      : activeBackgroundType > 0
      ? style.text('bgStr$styleModeSuffix')
      : useCustomImage
      ? customImagePath
      : '';
  double get backgroundImageAlpha =>
      style.number('bgAlpha', 100).clamp(0, 100) / 100;

  Color get effectiveBackgroundColor {
    if (einkModeNotifier.value) return ReaderThemePreset.eink.backgroundColor;
    if (_bypassesReaderBackground) return themePreset.backgroundColor;
    if (activeBackgroundType == 0) {
      return readerStyleColor(style.values['bgStr$styleModeSuffix']) ??
          themePreset.backgroundColor;
    }
    if (activeBackgroundPath.isNotEmpty) return Colors.transparent;
    return useCustomImage
        ? Colors.transparent
        : customBackgroundColor == null
        ? themePreset.backgroundColor
        : Color(customBackgroundColor!);
  }

  /// Explicitly configured body text color for [suffix], or `null` when unset.
  Color? explicitTextColorFor(String suffix) =>
      readerStyleColor(style.values['textColor$suffix']);

  /// Explicitly configured body text color for the active mode, or `null`.
  Color? get explicitTextColor =>
      explicitTextColorFor(effectiveColorModeSuffix);

  /// Fallback body text color when no explicit manual text color is set.
  Color get defaultTextColor {
    if (einkModeNotifier.value) return ReaderThemePreset.eink.textColor;
    if (_bypassesReaderBackground) return themePreset.textColor;
    if (useCustomImage) {
      return customImageLightText ? Colors.white : Colors.black;
    }
    if (customBackgroundColor == null) {
      return themePreset.textColor;
    }
    final textContrastBackground = activeBackgroundPath.isNotEmpty
        ? Color(customBackgroundColor!)
        : effectiveBackgroundColor;
    return textContrastBackground.computeLuminance() > 0.179
        ? Colors.black
        : Colors.white;
  }

  /// Whether the user has explicitly picked a body text color different from
  /// the active preset's default ink.
  bool get hasCustomTextColor {
    final configured = explicitTextColor;
    if (configured == null) return false;
    return configured.toARGB32() != defaultTextColor.toARGB32();
  }

  Color get effectiveTextColor {
    final configured = explicitTextColor;
    if (configured != null) return configured;
    return defaultTextColor;
  }

  /// Best-effort opaque background color used for WCAG contrast guidance.
  /// Returns `null` when a user photographic image is active without a solid
  /// fallback reference.
  Color? get contrastReferenceBackground {
    if (einkModeNotifier.value) return ReaderThemePreset.eink.backgroundColor;
    if (_bypassesReaderBackground) return themePreset.backgroundColor;
    if (activeBackgroundType == 1) {
      final texture = ReaderBackgroundTextures.find(activeBackgroundPath);
      if (texture != null) {
        return texture.isDark
            ? ReaderThemePreset.dark.backgroundColor
            : ReaderThemePreset.parchment.backgroundColor;
      }
      return themePreset.backgroundColor;
    }
    if (activeBackgroundType == 2 || useCustomImage) {
      if (customImageOverlayOpacity >= 0.35) {
        return switch (customImageOverlayMode) {
          ReaderImageOverlayMode.black => const Color(0xFF171717),
          ReaderImageOverlayMode.white => const Color(0xFFFAF9F6),
          ReaderImageOverlayMode.followText =>
            effectiveTextColor.computeLuminance() > 0.4
                ? const Color(0xFF171717)
                : const Color(0xFFFAF9F6),
        };
      }
      return null;
    }
    final bg = effectiveBackgroundColor;
    return bg.a < 0.99 ? themePreset.backgroundColor : bg;
  }

  /// Current contrast ratio against [contrastReferenceBackground], or `null`
  /// when background contrast cannot be computed statically (e.g. raw photo).
  double? get textContrastRatio {
    final bg = contrastReferenceBackground;
    if (bg == null) return null;
    return readerColorContrast(effectiveTextColor, bg);
  }

  /// True when the active text/background contrast falls below WCAG AA (4.5:1).
  bool get hasLowTextContrast {
    final ratio = textContrastRatio;
    return ratio != null && ratio < kReaderLowContrastThreshold;
  }

  /// Returns a copy with [color] applied as the manual body text color for
  /// [modeSuffix] (or cleared back to preset default when [color] is `null`).
  ReaderPreferences withManualTextColor(Color? color, {String? modeSuffix}) {
    final suffix = modeSuffix ?? effectiveColorModeSuffix;
    final key = 'textColor$suffix';
    if (color == null) {
      return copyWith(style: style.remove([key]));
    }
    final opaque = Color(0xff000000 | (color.toARGB32() & 0x00ffffff));
    return copyWith(
      customImageLightText: useCustomImage
          ? opaque.computeLuminance() > 0.4
          : null,
      style: style.update({key: formatReaderHexColor(opaque)}),
    );
  }

  Color get effectiveAccentColor => themePreset.isEink || einkModeNotifier.value
      ? themePreset.accentColor
      : readerStyleColor(style.values['textAccentColor$styleModeSuffix']) ??
            themePreset.accentColor;

  Color get effectiveTitleColor {
    if (themePreset.isEink || einkModeNotifier.value) {
      return effectiveTextColor;
    }
    final night = themePreset.isDark
        ? readerStyleColor(style.values['titleColorNight'], zeroIsUnset: true)
        : null;
    return night ??
        readerStyleColor(style.values['titleColor'], zeroIsUnset: true) ??
        effectiveTextColor;
  }
}

Color? readerStyleColor(Object? raw, {bool zeroIsUnset = false}) {
  if (raw is int) return zeroIsUnset && raw == 0 ? null : Color(raw);
  if (raw is! String) return null;
  final hex = raw.trim().replaceFirst('#', '').replaceFirst('0x', '');
  final value = int.tryParse(hex, radix: 16);
  if (value == null || (hex.length != 6 && hex.length != 8)) return null;
  return Color(hex.length == 6 ? 0xff000000 | value : value);
}
