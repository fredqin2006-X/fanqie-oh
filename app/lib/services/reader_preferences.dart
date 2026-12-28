import 'dart:convert';

import 'package:flutter/painting.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_auto_read_speed.dart';
import 'reader_config_values.dart';
import 'reader_tap_zones.dart';

part 'reader_preferences_codec.dart';

enum ReaderThemePreset { light, eyeCare, parchment, dark, eink, mistBlue }

enum ReaderImageOverlayMode { followText, black, white }

enum ReaderTitleAlignment { start, center, hidden }

enum ReaderPageMode { paged, scroll }

/// Independent text-writing layout. Paging and scrolling remain the physical
/// navigation mode; vertical text always flows from the top of each column.
enum ReaderTextLayoutMode { horizontal, vertical }

enum ReaderAutoReadPageMode { cover, scroll }

enum ReaderScrollChapterMode { replace, joined }

/// 墨水屏厂商 EPD 刷新模式：
/// - [system]：跟随系统默认刷新策略（沿用按页/滚动间隔触发刷新）
/// - [full]：翻页按整屏刷新间隔调用厂商全刷，切章和连续滚动停止后单独清残影
/// - [fast]：阅读时切入厂商快刷模式（如文石快速模式/A2），离开阅读页自动还原
enum EinkRefreshMode {
  system,
  full,
  fast;

  String get label => switch (this) {
    EinkRefreshMode.system => '跟随系统',
    EinkRefreshMode.full => '全刷清残影',
    EinkRefreshMode.fast => '快刷',
  };
}

enum ReaderDialogueHighlightStyle { automatic, background, underline }

/// 段评头像与评论图片显示策略：
/// - [automatic]：墨水屏默认隐藏（零网络请求、减少残影与刷屏负载），普通设备默认显示
/// - [show]：始终显示头像和图片
/// - [hide]：始终隐藏头像和图片
enum ReaderParagraphCommentImageMode { automatic, show, hide }

/// Compact mode keeps one footer; detailed mode also shows book/chapter data.
/// Note: 兼容旧开关的迁移见 .agents/notes/implemented/feature/2026-10-15-reader-info-modes.md
enum ReaderInfoMode { hidden, compact, detailed }

/// Page-turn animation for Flutter paged text: slide, cover, simulation,
/// instant, or one of three independent effects between stationary pages.
/// Persisted by name, so adding a style preserves older saved preferences.
enum ReaderPageTurnStyle {
  cover,
  slide,
  curl,
  none,
  ink,
  softWipe,
  cloud;

  static const shaderStyles = [ink, softWipe, cloud];
  bool get usesPageShader => shaderStyles.contains(this);
  String get label => switch (this) {
    cover => '覆盖',
    slide => '平移',
    curl => '仿真',
    none => '无动画',
    ink => '水墨消散',
    softWipe => '柔边扫过',
    cloud => '云雾消散',
  };
  String get shaderAsset => switch (this) {
    ink => 'assets/shaders/reader_ink_dissolve.frag',
    softWipe => 'assets/shaders/reader_soft_wipe.frag',
    cloud => 'assets/shaders/reader_cloud_dissolve.frag',
    _ => throw StateError('No page shader for $name'),
  };
}

ReaderPageTurnStyle _pageTurnStyle(
  Object? value,
  ReaderPageTurnStyle fallback,
) => value == 'ripple'
    ? ReaderPageTurnStyle.ink
    : _readerEnum(ReaderPageTurnStyle.values, value, fallback);

/// Column layout for paged reading:
/// [auto] switches to a two-column spread on tablet/desktop landscape
/// viewports; [single] forces one column; [dual] uses two columns whenever
/// the viewport is wide enough to fit two readable columns.
enum ReaderColumnMode {
  auto,
  single,
  dual;

  int resolveColumns(Size viewport) => switch (this) {
    ReaderColumnMode.single => 1,
    ReaderColumnMode.dual => viewport.width >= 420 ? 2 : 1,
    ReaderColumnMode.auto =>
      viewport.width >= 840 && viewport.width > viewport.height ? 2 : 1,
  };
}

@immutable
class ReaderPreferences {
  static Future<void>? _writes;

  static const List<double> fontSizes = <double>[
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    12,
    13,
    14,
    15,
    16,
    17,
    18,
    19,
    20,
    21,
    22,
    23,
    24,
    25,
    26,
    27,
    28,
    29,
    30,
    31,
    32,
    33,
    34,
    35,
    36,
    37,
    38,
    39,
    40,
    41,
    42,
    43,
    44,
    45,
    46,
    47,
    48,
    49,
    50,
  ];
  static const double defaultFontSize = 18;
  static double get minFontSize => 5;
  static double get maxFontSize => 50;
  static double snapFontSize(double value) =>
      value.isFinite ? value.roundToDouble().clamp(5, 50) : defaultFontSize;
  static int fontSizeIndex(double value) => snapFontSize(value).toInt() - 5;
  static double fontSizeAt(int index) => (index + 5).clamp(5, 50).toDouble();
  static const double minTitleSize = 5;
  static const double maxTitleSize = 70;
  static const double minNegativeBrightness = 0;
  static const double maxNegativeBrightness = 0.75;

  static const _styleKey = 'reader_style_v1';
  static const _fontSizeKey = 'reader_font_size';
  static const _fontWeightKey = 'reader_font_weight';
  static const _lineHeightKey = 'reader_line_height';
  static const _paragraphSpacingKey = 'reader_paragraph_spacing';
  static const _horizontalPaddingKey = 'reader_horizontal_padding';
  static const _themePresetKey = 'reader_theme_preset';
  static const _customBackgroundKey = 'reader_custom_background';
  static const _customImagePathKey = 'reader_custom_image_path';
  static const _useCustomImageKey = 'reader_use_custom_image';
  static const _customImageOverlayModeKey = 'reader_custom_image_overlay_mode';
  static const _customImageOverlayOpacityKey =
      'reader_custom_image_overlay_opacity';
  static const _customImageLightTextKey = 'reader_custom_image_light_text';
  static const _letterSpacingKey = 'reader_letter_spacing';
  static const _verticalPaddingKey = 'reader_vertical_padding';
  static const _titleSizeKey = 'reader_title_size';
  static const _titleAlignmentKey = 'reader_title_alignment';
  static const _showReadingInfoKey = 'reader_show_reading_info';
  static const _readingInfoModeKey = 'reader_info_mode';
  static const _showSystemStatusBarKey = 'reader_show_system_status_bar';
  static const _showSystemNavigationBarKey =
      'reader_show_system_navigation_bar';
  static const _followSystemBrightnessKey = 'reader_follow_system_brightness';
  static const _brightnessKey = 'reader_brightness';
  static const _negativeBrightnessKey = 'reader_negative_brightness';
  static const _fontPathKey = 'reader_font_path';
  static const _fontNameKey = 'reader_font_name';
  static const _builtinSerifFontKey = 'reader_builtin_serif_font';
  static const _firstLineIndentKey = 'reader_first_line_indent';
  static const _justifyTextKey = 'reader_justify_text';
  static const _pageModeKey = 'reader_page_mode';
  static const _textLayoutModeKey = 'reader_text_layout_mode';
  static const _pageTurnStyleKey = 'reader_page_turn_style';
  static const _columnModeKey = 'reader_column_mode';
  static const _volumeKeyTurnKey = 'reader_volume_key_turn';
  static const _keepScreenOnKey = 'reader_keep_screen_on';
  static const _autoTurnSecondsKey = 'reader_auto_turn_seconds';
  static const _autoReadPageModeKey = 'reader_auto_read_page_mode';
  static const _listeningFollowKey = 'reader_listening_follow';
  static const _narrationHighlightKey = 'reader_narration_highlight';
  static const _narrationHighlightColorKey = 'reader_narration_highlight_color';
  static const _narrationHighlightStyleKey = 'reader_narration_highlight_style';
  static const _dialogueHighlightKey = 'reader_dialogue_highlight';
  static const _dialogueHighlightStyleKey = 'reader_dialogue_highlight_style';
  static const _continuousReadingKey = 'reader_continuous_reading';
  static const _scrollChapterModeKey = 'reader_scroll_chapter_mode';
  static const _einkRefreshIntervalKey = 'reader_eink_refresh_interval';
  static const _einkRefreshModeKey = 'reader_eink_refresh_mode';
  static const _instantSwipeTurnKey = 'reader_instant_swipe_turn';
  static const _tapLeftTurnsNextKey = 'reader_tap_left_turns_next';
  static const _tapZonesKey = 'reader_tap_zones';
  static const _showParagraphBubblesKey = 'reader_show_paragraph_bubbles';
  static const _paragraphCommentCountKey = 'reader_paragraph_comment_count';
  static const _commentReplyBatchCountKey = 'reader_comment_reply_batch_count';
  static const _paragraphCommentImageModeKey =
      'reader_paragraph_comment_image_mode';
  static const _showVideoButtonKey = 'reader_show_video_button';
  static const _videoChapterSyncKey = 'reader_video_chapter_sync';
  static const _desktopSidebarOpenKey = 'reader_desktop_sidebar_open';
  static const _neighborChapterPrefetchCountKey =
      'reader_neighbor_chapter_prefetch_count';

  final ReaderConfigValues style;
  final double fontSize;
  final int fontWeight;
  final double lineHeight;
  final double paragraphSpacing;
  final double horizontalPadding;
  final ReaderThemePreset themePreset;
  final int? customBackgroundColor;
  final String customImagePath;
  final bool useCustomImage;
  final ReaderImageOverlayMode customImageOverlayMode;
  final double customImageOverlayOpacity;
  final bool customImageLightText;
  final double letterSpacing;
  final double verticalPadding;
  final double titleSize;
  final ReaderTitleAlignment titleAlignment;
  final ReaderInfoMode readingInfoMode;
  final bool showSystemStatusBar;
  final bool showSystemNavigationBar;
  bool get showReadingInfo => readingInfoMode != ReaderInfoMode.hidden;
  final bool followSystemBrightness;
  final double brightness;
  final double negativeBrightness;
  final String fontPath;
  final String fontName;
  final bool builtinSerifFont;
  final bool firstLineIndent;
  final bool justifyText;
  final ReaderPageMode pageMode;
  final ReaderTextLayoutMode textLayoutMode;
  final ReaderPageTurnStyle pageTurnStyle;
  final ReaderColumnMode columnMode;
  final bool volumeKeyTurn;
  final bool keepScreenOn;
  final int autoTurnSeconds;
  final ReaderAutoReadPageMode autoReadPageMode;

  /// While the audio page narrates this chapter, the reader follows the
  /// playback (听书跟随翻页).
  final bool listeningFollow;

  /// While the audio page narrates this chapter, paint a background wash
  /// behind the sentence being spoken (朗读句高亮, #25). Independent of
  /// [listeningFollow]: the highlight can show without auto page turns.
  final bool narrationHighlight;

  /// 朗读句高亮的自定义底色（ARGB，半透明）。null = 跟随当前阅读背景自动
  /// 派生（背景同色系深一档），见 [ReaderThemePreset.narrationHighlightColor]。
  ///
  /// 设置入口：设置 → 听书 → 高亮颜色。
  final int? narrationHighlightColor;

  /// 可选的高亮色（ARGB，半透明）：暖黄/橙/绿/蓝/紫。
  static const narrationHighlightPresets = <int>[
    0x47FFC107,
    0x47FA6725,
    0x4716A34A,
    0x472F6FED,
    0x477C3AED,
  ];

  /// 朗读句高亮的呈现方式：[narrationHighlightStyleWash] = 背景色块，
  /// [narrationHighlightStyleUnderline] = 文字下划线。
  /// null = 自动：**墨水屏用下划线**（色块会整屏拖影），其余背景色块。
  ///
  /// 设置入口：设置 → 听书 → 高亮样式。
  final int? narrationHighlightStyle;

  /// 高亮样式 = 背景色块。
  static const int narrationHighlightStyleWash = 1;

  /// 高亮样式 = 文字下划线。
  static const int narrationHighlightStyleUnderline = 2;

  /// 该偏好最终用哪种样式：显式选了样式就用它，否则墨水屏下划线、其余背景。
  bool narrationUnderlineFor(ReaderThemePreset preset) =>
      switch (narrationHighlightStyle) {
        narrationHighlightStyleUnderline => true,
        narrationHighlightStyleWash => false,
        _ => preset == ReaderThemePreset.eink,
      };

  /// Marks quoted dialogue in the reading text, independently of playback.
  final bool dialogueHighlight;
  final ReaderDialogueHighlightStyle dialogueHighlightStyle;

  bool dialogueUnderlineFor(ReaderThemePreset preset) =>
      switch (dialogueHighlightStyle) {
        ReaderDialogueHighlightStyle.automatic =>
          preset == ReaderThemePreset.eink,
        ReaderDialogueHighlightStyle.background => false,
        ReaderDialogueHighlightStyle.underline => true,
      };

  /// 滚动模式连续阅读：到底继续下拉进入下一章。默认开启。
  /// 普通分页始终直接跨章，不受这个滚动手势开关影响。
  final bool continuousReading;

  /// Automatically prefetches this many chapters on either side of the
  /// current chapter. Zero disables neighboring chapter prefetching.
  final int neighborChapterPrefetchCount;

  /// 滚动模式默认预加载相邻章节并以分割线拼接；也可选择直接切章。
  final ReaderScrollChapterMode scrollChapterMode;

  /// 墨水屏整屏刷新间隔（页）：翻够这么多页调用一次厂商 EPD 全刷压残影。
  /// 0 表示关闭。默认 10 页，无厂商接口时退回软件白闪。
  final int einkRefreshInterval;

  /// 墨水屏厂商 EPD 刷新模式：默认跟随系统；无厂商接口时静默降级。
  final EinkRefreshMode einkRefreshMode;

  /// 分页模式“滑动直翻”：滑动越过阈值直接翻页，不显示翻页过渡页面与动画。
  /// 适合墨水屏（翻页动画/残影明显）。仅分页模式生效，开启后翻页方式被强制为“无”。
  final bool instantSwipeTurn;

  /// “点击左侧翻右”：旧单手模式开关，已由点击区域九宫格取代。
  /// 仅用于首次加载迁移：无九宫格配置且该开关开着时，迁移为单手九宫格。
  final bool tapLeftTurnsNext;

  /// 点击区域九宫格：9 个动作，行优先（上行 0-2，中行 3-5，下行 6-8）。
  final List<ReaderTapZoneAction> tapZones;

  /// 段评气泡：段落末尾的评论数气泡，点按打开段评。默认开启。
  /// 关闭只关气泡渲染，段评本身仍从段落菜单和章节末尾打开。
  final bool showParagraphBubbles;
  final int paragraphCommentCount;
  final int commentReplyBatchCount;
  final ReaderParagraphCommentImageMode paragraphCommentImageMode;

  /// 段评头像与评论图片是否按隐藏模式渲染：
  /// [ReaderParagraphCommentImageMode.automatic] 下墨水屏默认隐藏，其余默认显示。
  bool hideParagraphCommentImagesFor(ReaderThemePreset preset) =>
      switch (paragraphCommentImageMode) {
        ReaderParagraphCommentImageMode.automatic =>
          preset == ReaderThemePreset.eink,
        ReaderParagraphCommentImageMode.hide => true,
        ReaderParagraphCommentImageMode.show => false,
      };
  final bool showVideoButton;
  final bool videoChapterSync;
  final bool desktopSidebarOpen;

  double get paddingLeft => style.number('paddingLeft', horizontalPadding);
  double get paddingRight => style.number('paddingRight', horizontalPadding);
  double get paddingTop => style.number('paddingTop', verticalPadding);
  double get paddingBottom => style.number('paddingBottom', verticalPadding);
  int get paragraphIndentCount => style.values['paragraphIndent'] is String
      ? style.text('paragraphIndent').runes.length.clamp(0, 4)
      : firstLineIndent
      ? 2
      : 0;

  int columnsFor(Size viewport) {
    if (textLayoutMode == ReaderTextLayoutMode.vertical) return 1;
    if (pageMode == ReaderPageMode.scroll) return 1;
    final mode = style.values['doubleHorizontalPage'];
    if (mode is! num) return columnMode.resolveColumns(viewport);
    final landscape = viewport.width > viewport.height;
    return switch (mode.toInt()) {
      1 => 2,
      2 => landscape ? 2 : 1,
      3 => viewport.shortestSide >= 600 || landscape ? 2 : 1,
      _ => 1,
    };
  }

  const ReaderPreferences({
    this.style = const ReaderConfigValues({'_unitsV1': true}),
    this.fontSize = defaultFontSize,
    this.fontWeight = 400,
    this.lineHeight = 1.2,
    this.paragraphSpacing = 2,
    this.horizontalPadding = 20,
    this.themePreset = ReaderThemePreset.light,
    this.customBackgroundColor,
    this.customImagePath = '',
    this.useCustomImage = false,
    this.customImageOverlayMode = ReaderImageOverlayMode.followText,
    this.customImageOverlayOpacity = 0.28,
    this.customImageLightText = false,
    this.letterSpacing = 0,
    this.verticalPadding = 16,
    this.titleSize = 22,
    this.titleAlignment = ReaderTitleAlignment.start,
    bool? showReadingInfo,
    ReaderInfoMode readingInfoMode = ReaderInfoMode.compact,
    this.showSystemStatusBar = true,
    this.showSystemNavigationBar = false,
    this.followSystemBrightness = true,
    this.brightness = 0.5,
    this.negativeBrightness = 0,
    this.fontPath = '',
    this.fontName = '',
    this.builtinSerifFont = false,
    this.firstLineIndent = true,
    this.justifyText = true,
    this.pageMode = ReaderPageMode.paged,
    this.textLayoutMode = ReaderTextLayoutMode.horizontal,
    this.pageTurnStyle = ReaderPageTurnStyle.slide,
    this.columnMode = ReaderColumnMode.auto,
    this.volumeKeyTurn = false,
    this.keepScreenOn = false,
    this.autoTurnSeconds = 10,
    this.autoReadPageMode = ReaderAutoReadPageMode.cover,
    this.listeningFollow = true,
    this.narrationHighlight = true,
    this.narrationHighlightColor,
    this.narrationHighlightStyle,
    this.dialogueHighlight = false,
    this.dialogueHighlightStyle = ReaderDialogueHighlightStyle.automatic,
    this.continuousReading = true,
    this.neighborChapterPrefetchCount = 1,
    this.scrollChapterMode = ReaderScrollChapterMode.joined,
    this.einkRefreshInterval = 10,
    this.einkRefreshMode = EinkRefreshMode.system,
    this.instantSwipeTurn = false,
    this.tapLeftTurnsNext = false,
    this.tapZones = defaultReaderTapZones,
    this.showParagraphBubbles = true,
    this.paragraphCommentCount = 20,
    this.commentReplyBatchCount = 5,
    this.paragraphCommentImageMode = ReaderParagraphCommentImageMode.automatic,
    this.showVideoButton = true,
    this.videoChapterSync = true,
    this.desktopSidebarOpen = true,
  }) : readingInfoMode = showReadingInfo == false
           ? ReaderInfoMode.hidden
           : readingInfoMode;

  ReaderPreferences copyWith({
    ReaderConfigValues? style,
    double? fontSize,
    int? fontWeight,
    double? lineHeight,
    double? paragraphSpacing,
    double? horizontalPadding,
    ReaderThemePreset? themePreset,
    int? customBackgroundColor,
    bool clearCustomBackground = false,
    String? customImagePath,
    bool clearCustomImagePath = false,
    bool? useCustomImage,
    ReaderImageOverlayMode? customImageOverlayMode,
    double? customImageOverlayOpacity,
    bool? customImageLightText,
    double? letterSpacing,
    double? verticalPadding,
    double? titleSize,
    ReaderTitleAlignment? titleAlignment,
    bool? showReadingInfo,
    ReaderInfoMode? readingInfoMode,
    bool? showSystemStatusBar,
    bool? showSystemNavigationBar,
    bool? followSystemBrightness,
    double? brightness,
    double? negativeBrightness,
    String? fontPath,
    String? fontName,
    bool? builtinSerifFont,
    bool? firstLineIndent,
    bool? justifyText,
    ReaderPageMode? pageMode,
    ReaderTextLayoutMode? textLayoutMode,
    ReaderPageTurnStyle? pageTurnStyle,
    ReaderColumnMode? columnMode,
    bool? volumeKeyTurn,
    bool? keepScreenOn,
    int? autoTurnSeconds,
    ReaderAutoReadPageMode? autoReadPageMode,
    bool? listeningFollow,
    bool? narrationHighlight,
    int? narrationHighlightColor,

    /// true = 恢复「自动跟随背景派生」；此时 [narrationHighlightColor] 不生效。
    /// （copyWith 的 null 约定是「不改」，清除必须显式说明。）
    bool autoNarrationHighlightColor = false,
    int? narrationHighlightStyle,

    /// true = 恢复「自动」（墨水屏下划线，其余背景色块）。
    bool autoNarrationHighlightStyle = false,
    bool? dialogueHighlight,
    ReaderDialogueHighlightStyle? dialogueHighlightStyle,
    bool? continuousReading,
    int? neighborChapterPrefetchCount,
    ReaderScrollChapterMode? scrollChapterMode,
    int? einkRefreshInterval,
    EinkRefreshMode? einkRefreshMode,
    bool? instantSwipeTurn,
    bool? tapLeftTurnsNext,
    List<ReaderTapZoneAction>? tapZones,
    bool? showParagraphBubbles,
    int? paragraphCommentCount,
    int? commentReplyBatchCount,
    ReaderParagraphCommentImageMode? paragraphCommentImageMode,
    bool? showVideoButton,
    bool? videoChapterSync,
    bool? desktopSidebarOpen,
  }) {
    var nextStyle = style ?? this.style;
    if (style == null) {
      nextStyle = nextStyle.update({
        if (firstLineIndent != null)
          'paragraphIndent': firstLineIndent ? '　　' : '',
        'paddingLeft': ?horizontalPadding,
        'paddingRight': ?horizontalPadding,
        'paddingTop': ?verticalPadding,
        'paddingBottom': ?verticalPadding,
        if (columnMode != null)
          'doubleHorizontalPage': switch (columnMode) {
            ReaderColumnMode.single => 0,
            ReaderColumnMode.dual => 1,
            ReaderColumnMode.auto => 3,
          },
      });
    }
    return ReaderPreferences(
      style: nextStyle,
      fontSize: fontSize ?? this.fontSize,
      fontWeight: fontWeight ?? this.fontWeight,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      horizontalPadding: horizontalPadding ?? this.horizontalPadding,
      themePreset: themePreset ?? this.themePreset,
      customBackgroundColor: clearCustomBackground
          ? null
          : customBackgroundColor ?? this.customBackgroundColor,
      customImagePath: clearCustomImagePath
          ? ''
          : customImagePath ?? this.customImagePath,
      useCustomImage: useCustomImage ?? this.useCustomImage,
      customImageOverlayMode:
          customImageOverlayMode ?? this.customImageOverlayMode,
      customImageOverlayOpacity:
          customImageOverlayOpacity ?? this.customImageOverlayOpacity,
      customImageLightText: customImageLightText ?? this.customImageLightText,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      verticalPadding: verticalPadding ?? this.verticalPadding,
      titleSize:
          titleSize ??
          ((fontSize ?? this.fontSize) +
              (this.titleSize - this.fontSize).clamp(0, 20)),
      titleAlignment: titleAlignment ?? this.titleAlignment,
      readingInfoMode:
          readingInfoMode ??
          (showReadingInfo == false
              ? ReaderInfoMode.hidden
              : showReadingInfo == true && !this.showReadingInfo
              ? ReaderInfoMode.compact
              : this.readingInfoMode),
      showSystemStatusBar: showSystemStatusBar ?? this.showSystemStatusBar,
      showSystemNavigationBar:
          showSystemNavigationBar ?? this.showSystemNavigationBar,
      followSystemBrightness:
          followSystemBrightness ?? this.followSystemBrightness,
      brightness: brightness ?? this.brightness,
      negativeBrightness: negativeBrightness ?? this.negativeBrightness,
      fontPath: fontPath ?? this.fontPath,
      fontName: fontName ?? this.fontName,
      builtinSerifFont: builtinSerifFont ?? this.builtinSerifFont,
      firstLineIndent: firstLineIndent ?? this.firstLineIndent,
      justifyText: justifyText ?? this.justifyText,
      pageMode: pageMode ?? this.pageMode,
      textLayoutMode: textLayoutMode ?? this.textLayoutMode,
      pageTurnStyle: pageTurnStyle ?? this.pageTurnStyle,
      columnMode: columnMode ?? this.columnMode,
      volumeKeyTurn: volumeKeyTurn ?? this.volumeKeyTurn,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      autoTurnSeconds: autoTurnSeconds ?? this.autoTurnSeconds,
      autoReadPageMode: autoReadPageMode ?? this.autoReadPageMode,
      listeningFollow: listeningFollow ?? this.listeningFollow,
      narrationHighlight: narrationHighlight ?? this.narrationHighlight,
      narrationHighlightColor: autoNarrationHighlightColor
          ? null
          : narrationHighlightColor ?? this.narrationHighlightColor,
      narrationHighlightStyle: autoNarrationHighlightStyle
          ? null
          : narrationHighlightStyle ?? this.narrationHighlightStyle,
      dialogueHighlight: dialogueHighlight ?? this.dialogueHighlight,
      dialogueHighlightStyle:
          dialogueHighlightStyle ?? this.dialogueHighlightStyle,
      continuousReading: continuousReading ?? this.continuousReading,
      neighborChapterPrefetchCount:
          neighborChapterPrefetchCount ?? this.neighborChapterPrefetchCount,
      scrollChapterMode: scrollChapterMode ?? this.scrollChapterMode,
      einkRefreshInterval: einkRefreshInterval ?? this.einkRefreshInterval,
      einkRefreshMode: einkRefreshMode ?? this.einkRefreshMode,
      instantSwipeTurn: instantSwipeTurn ?? this.instantSwipeTurn,
      tapLeftTurnsNext: tapLeftTurnsNext ?? this.tapLeftTurnsNext,
      tapZones: tapZones ?? this.tapZones,
      showParagraphBubbles: showParagraphBubbles ?? this.showParagraphBubbles,
      paragraphCommentCount:
          paragraphCommentCount ?? this.paragraphCommentCount,
      commentReplyBatchCount:
          commentReplyBatchCount ?? this.commentReplyBatchCount,
      paragraphCommentImageMode:
          paragraphCommentImageMode ?? this.paragraphCommentImageMode,
      showVideoButton: showVideoButton ?? this.showVideoButton,
      videoChapterSync: videoChapterSync ?? this.videoChapterSync,
      desktopSidebarOpen: desktopSidebarOpen ?? this.desktopSidebarOpen,
    ).normalized();
  }

  ReaderPreferences normalized() {
    final normalizedWeight = ((fontWeight.clamp(100, 900) / 100).round() * 100)
        .clamp(100, 900);
    return ReaderPreferences(
      style: _normalizeReaderStyle(style).update({'_unitsV1': true}),
      fontSize: snapFontSize(fontSize),
      fontWeight: normalizedWeight,
      lineHeight: lineHeight.isFinite ? lineHeight.clamp(0, 2.5) : 1.2,
      paragraphSpacing: paragraphSpacing.isFinite
          ? paragraphSpacing.clamp(0, 20)
          : 2,
      horizontalPadding: horizontalPadding.isFinite
          ? horizontalPadding.clamp(0, 100)
          : 20,
      themePreset: themePreset,
      customBackgroundColor: customBackgroundColor == null
          ? null
          : 0xFF000000 | (customBackgroundColor! & 0x00FFFFFF),
      customImagePath: customImagePath,
      useCustomImage: useCustomImage && customImagePath.isNotEmpty,
      customImageOverlayMode: customImageOverlayMode,
      customImageOverlayOpacity: customImageOverlayOpacity.isFinite
          ? customImageOverlayOpacity.clamp(0, 0.8)
          : 0.28,
      customImageLightText: customImageLightText,
      letterSpacing: letterSpacing.isFinite
          ? letterSpacing.clamp(-0.5, 0.5)
          : 0,
      verticalPadding: verticalPadding.isFinite
          ? verticalPadding.clamp(0, 200)
          : 16,
      titleSize: titleSize.isFinite
          ? titleSize.clamp(snapFontSize(fontSize), snapFontSize(fontSize) + 20)
          : snapFontSize(fontSize) + 4,
      titleAlignment: titleAlignment,
      readingInfoMode: readingInfoMode,
      showSystemStatusBar: showSystemStatusBar,
      showSystemNavigationBar: showSystemNavigationBar,
      followSystemBrightness: followSystemBrightness,
      brightness: brightness.isFinite ? brightness.clamp(0.02, 1) : 0.5,
      negativeBrightness: negativeBrightness.isFinite
          ? negativeBrightness.clamp(
              minNegativeBrightness,
              maxNegativeBrightness,
            )
          : minNegativeBrightness,
      fontPath: fontPath,
      fontName: fontPath.isEmpty ? '' : fontName,
      builtinSerifFont: builtinSerifFont,
      firstLineIndent: style.values['paragraphIndent'] is String
          ? paragraphIndentCount > 0
          : firstLineIndent,
      justifyText: justifyText,
      pageMode: pageMode,
      textLayoutMode: textLayoutMode,
      pageTurnStyle: pageTurnStyle,
      columnMode: columnMode,
      volumeKeyTurn: volumeKeyTurn,
      keepScreenOn: keepScreenOn,
      autoTurnSeconds: readerAutoReadSnapSeconds(autoTurnSeconds),
      autoReadPageMode: autoReadPageMode,
      listeningFollow: listeningFollow,
      narrationHighlight: narrationHighlight,
      narrationHighlightColor: narrationHighlightColor,
      narrationHighlightStyle: narrationHighlightStyle,
      dialogueHighlight: dialogueHighlight,
      dialogueHighlightStyle: dialogueHighlightStyle,
      continuousReading: continuousReading,
      neighborChapterPrefetchCount: neighborChapterPrefetchCount.clamp(0, 3),
      scrollChapterMode: scrollChapterMode,
      einkRefreshInterval: einkRefreshInterval.clamp(0, 100),
      einkRefreshMode: einkRefreshMode,
      instantSwipeTurn: instantSwipeTurn,
      tapLeftTurnsNext: tapLeftTurnsNext,
      tapZones: ensureReaderTapZonesHaveMenu(tapZones),
      showParagraphBubbles: showParagraphBubbles,
      paragraphCommentCount: paragraphCommentCount.clamp(1, 50),
      commentReplyBatchCount: commentReplyBatchCount.clamp(1, 50),
      paragraphCommentImageMode: paragraphCommentImageMode,
      showVideoButton: showVideoButton,
      videoChapterSync: videoChapterSync,
      desktopSidebarOpen: desktopSidebarOpen,
    );
  }

  Map<String, dynamic> toJson() => {
    'style': {..._durableReaderStyle(style), '_unitsV1': true},
    'fontSize': fontSize,
    'fontWeight': fontWeight,
    'lineHeight': lineHeight,
    'paragraphSpacing': paragraphSpacing,
    'horizontalPadding': horizontalPadding,
    'themePreset': themePreset.name,
    'customBackgroundColor': customBackgroundColor,
    'customImagePath': customImagePath,
    'useCustomImage': useCustomImage,
    'customImageOverlayMode': customImageOverlayMode.name,
    'customImageOverlayOpacity': customImageOverlayOpacity,
    'customImageLightText': customImageLightText,
    'letterSpacing': letterSpacing,
    'verticalPadding': verticalPadding,
    'titleSize': titleSize,
    'titleAlignment': titleAlignment.name,
    'readingInfoMode': readingInfoMode.name,
    'showSystemStatusBar': showSystemStatusBar,
    'showSystemNavigationBar': showSystemNavigationBar,
    'followSystemBrightness': followSystemBrightness,
    'brightness': brightness,
    'negativeBrightness': negativeBrightness,
    'fontPath': fontPath,
    'fontName': fontName,
    'builtinSerifFont': builtinSerifFont,
    'firstLineIndent': firstLineIndent,
    'justifyText': justifyText,
    'pageMode': pageMode.name,
    'textLayoutMode': textLayoutMode.name,
    'pageTurnStyle': pageTurnStyle.name,
    'columnMode': columnMode.name,
    'volumeKeyTurn': volumeKeyTurn,
    'keepScreenOn': keepScreenOn,
    'autoTurnSeconds': autoTurnSeconds,
    'autoReadPageMode': autoReadPageMode.name,
    'listeningFollow': listeningFollow,
    'narrationHighlight': narrationHighlight,
    'narrationHighlightColor': narrationHighlightColor,
    'narrationHighlightStyle': narrationHighlightStyle,
    'dialogueHighlight': dialogueHighlight,
    'dialogueHighlightStyle': dialogueHighlightStyle.name,
    'continuousReading': continuousReading,
    'neighborChapterPrefetchCount': neighborChapterPrefetchCount,
    'scrollChapterMode': scrollChapterMode.name,
    'einkRefreshInterval': einkRefreshInterval,
    'einkRefreshMode': einkRefreshMode.name,
    'instantSwipeTurn': instantSwipeTurn,
    'tapLeftTurnsNext': tapLeftTurnsNext,
    'tapZones': encodeReaderTapZones(tapZones),
    'showParagraphBubbles': showParagraphBubbles,
    'paragraphCommentCount': paragraphCommentCount,
    'commentReplyBatchCount': commentReplyBatchCount,
    'paragraphCommentImageMode': paragraphCommentImageMode.name,
    'showVideoButton': showVideoButton,
    'videoChapterSync': videoChapterSync,
    'desktopSidebarOpen': desktopSidebarOpen,
  };

  factory ReaderPreferences.fromJson(Object? raw) {
    if (raw is! Map || raw.isEmpty) {
      return const ReaderPreferences().normalized();
    }
    final map = Map<String, dynamic>.from(raw);
    const defaults = ReaderPreferences();
    double number(String key, double fallback) {
      final value = map[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    final snapshot = ReaderPreferences(
      style: ReaderConfigValues.fromJson(map['style']),
      fontSize: number('fontSize', defaults.fontSize),
      fontWeight: number('fontWeight', defaults.fontWeight.toDouble()).round(),
      lineHeight: number('lineHeight', defaults.lineHeight),
      paragraphSpacing: number('paragraphSpacing', defaults.paragraphSpacing),
      horizontalPadding: number(
        'horizontalPadding',
        defaults.horizontalPadding,
      ),
      themePreset: _readerEnum(
        ReaderThemePreset.values,
        map['themePreset'],
        defaults.themePreset,
      ),
      customBackgroundColor: map['customBackgroundColor'] is num
          ? (map['customBackgroundColor'] as num).toInt()
          : null,
      customImagePath: map['customImagePath'] is String
          ? map['customImagePath'] as String
          : defaults.customImagePath,
      useCustomImage: map['useCustomImage'] is bool
          ? map['useCustomImage'] as bool
          : defaults.useCustomImage,
      customImageOverlayMode: _readerEnum(
        ReaderImageOverlayMode.values,
        map['customImageOverlayMode'],
        defaults.customImageOverlayMode,
      ),
      customImageOverlayOpacity: number(
        'customImageOverlayOpacity',
        defaults.customImageOverlayOpacity,
      ),
      customImageLightText: map['customImageLightText'] is bool
          ? map['customImageLightText'] as bool
          : defaults.customImageLightText,
      letterSpacing: number('letterSpacing', defaults.letterSpacing),
      verticalPadding: number('verticalPadding', defaults.verticalPadding),
      titleSize: number('titleSize', defaults.titleSize),
      titleAlignment: _readerEnum(
        ReaderTitleAlignment.values,
        map['titleAlignment'],
        defaults.titleAlignment,
      ),
      readingInfoMode: _readerEnum(
        ReaderInfoMode.values,
        map['readingInfoMode'],
        defaults.readingInfoMode,
      ),
      showSystemStatusBar: map['showSystemStatusBar'] is bool
          ? map['showSystemStatusBar'] as bool
          : defaults.showSystemStatusBar,
      showSystemNavigationBar: map['showSystemNavigationBar'] is bool
          ? map['showSystemNavigationBar'] as bool
          : defaults.showSystemNavigationBar,
      followSystemBrightness: map['followSystemBrightness'] is bool
          ? map['followSystemBrightness'] as bool
          : defaults.followSystemBrightness,
      brightness: number('brightness', defaults.brightness),
      negativeBrightness: number(
        'negativeBrightness',
        defaults.negativeBrightness,
      ),
      fontPath: map['fontPath'] is String
          ? map['fontPath'] as String
          : defaults.fontPath,
      fontName: map['fontName'] is String
          ? map['fontName'] as String
          : defaults.fontName,
      builtinSerifFont: map['builtinSerifFont'] is bool
          ? map['builtinSerifFont'] as bool
          : defaults.builtinSerifFont,
      firstLineIndent: map['firstLineIndent'] is bool
          ? map['firstLineIndent'] as bool
          : defaults.firstLineIndent,
      justifyText: map['justifyText'] is bool
          ? map['justifyText'] as bool
          : defaults.justifyText,
      pageMode: _readerEnum(
        ReaderPageMode.values,
        map['pageMode'],
        defaults.pageMode,
      ),
      textLayoutMode: _readerEnum(
        ReaderTextLayoutMode.values,
        map['textLayoutMode'],
        defaults.textLayoutMode,
      ),
      pageTurnStyle: _pageTurnStyle(
        map['pageTurnStyle'],
        defaults.pageTurnStyle,
      ),
      columnMode: _readerEnum(
        ReaderColumnMode.values,
        map['columnMode'],
        defaults.columnMode,
      ),
      volumeKeyTurn: map['volumeKeyTurn'] is bool
          ? map['volumeKeyTurn'] as bool
          : defaults.volumeKeyTurn,
      keepScreenOn: map['keepScreenOn'] is bool
          ? map['keepScreenOn'] as bool
          : defaults.keepScreenOn,
      autoTurnSeconds: number(
        'autoTurnSeconds',
        defaults.autoTurnSeconds.toDouble(),
      ).round(),
      autoReadPageMode: _readerEnum(
        ReaderAutoReadPageMode.values,
        map['autoReadPageMode'],
        defaults.autoReadPageMode,
      ),
      listeningFollow: map['listeningFollow'] is bool
          ? map['listeningFollow'] as bool
          : defaults.listeningFollow,
      narrationHighlight: map['narrationHighlight'] is bool
          ? map['narrationHighlight'] as bool
          : defaults.narrationHighlight,
      narrationHighlightColor: map['narrationHighlightColor'] is num
          ? (map['narrationHighlightColor'] as num).toInt()
          : null,
      narrationHighlightStyle: map['narrationHighlightStyle'] is num
          ? (map['narrationHighlightStyle'] as num).toInt()
          : null,
      dialogueHighlight: map['dialogueHighlight'] is bool
          ? map['dialogueHighlight'] as bool
          : defaults.dialogueHighlight,
      dialogueHighlightStyle: _readerEnum(
        ReaderDialogueHighlightStyle.values,
        map['dialogueHighlightStyle'],
        defaults.dialogueHighlightStyle,
      ),
      continuousReading: map['continuousReading'] is bool
          ? map['continuousReading'] as bool
          : defaults.continuousReading,
      neighborChapterPrefetchCount: number(
        'neighborChapterPrefetchCount',
        defaults.neighborChapterPrefetchCount.toDouble(),
      ).round(),
      scrollChapterMode: _readerEnum(
        ReaderScrollChapterMode.values,
        map['scrollChapterMode'],
        defaults.scrollChapterMode,
      ),
      einkRefreshInterval: number(
        'einkRefreshInterval',
        defaults.einkRefreshInterval.toDouble(),
      ).round(),
      einkRefreshMode: _readerEnum(
        EinkRefreshMode.values,
        map['einkRefreshMode'],
        defaults.einkRefreshMode,
      ),
      instantSwipeTurn: map['instantSwipeTurn'] is bool
          ? map['instantSwipeTurn'] as bool
          : defaults.instantSwipeTurn,
      tapLeftTurnsNext: map['tapLeftTurnsNext'] is bool
          ? map['tapLeftTurnsNext'] as bool
          : defaults.tapLeftTurnsNext,
      tapZones: map['tapZones'] is List
          ? normalizeReaderTapZones(
              (map['tapZones'] as List).whereType<String>().toList(),
            )
          : defaults.tapZones,
      showParagraphBubbles: map['showParagraphBubbles'] is bool
          ? map['showParagraphBubbles'] as bool
          : defaults.showParagraphBubbles,
      paragraphCommentCount: number(
        'paragraphCommentCount',
        defaults.paragraphCommentCount.toDouble(),
      ).round(),
      commentReplyBatchCount: number(
        'commentReplyBatchCount',
        defaults.commentReplyBatchCount.toDouble(),
      ).round(),
      paragraphCommentImageMode: _readerEnum(
        ReaderParagraphCommentImageMode.values,
        map['paragraphCommentImageMode'],
        defaults.paragraphCommentImageMode,
      ),
      showVideoButton: map['showVideoButton'] is bool
          ? map['showVideoButton'] as bool
          : defaults.showVideoButton,
      videoChapterSync: map['videoChapterSync'] is bool
          ? map['videoChapterSync'] as bool
          : defaults.videoChapterSync,
      desktopSidebarOpen: map['desktopSidebarOpen'] is bool
          ? map['desktopSidebarOpen'] as bool
          : defaults.desktopSidebarOpen,
    );
    return _migrateReaderUnits(snapshot).normalized();
  }

  static Future<ReaderPreferences> load() async {
    await _writes;
    final preferences = await SharedPreferences.getInstance();
    const defaults = ReaderPreferences();
    final hasSavedLayout =
        preferences.containsKey(_fontSizeKey) ||
        preferences.containsKey(_styleKey);
    final rawPreset = preferences.get(_themePresetKey);
    final preset = ReaderThemePreset.values.firstWhere(
      (value) => value.name == rawPreset,
      orElse: () => ReaderThemePreset.light,
    );
    final snapshot = ReaderPreferences(
      style: hasSavedLayout
          ? _readReaderStyle(preferences.getString(_styleKey))
          : defaults.style,
      fontSize: _number(preferences, _fontSizeKey) ?? defaultFontSize,
      fontWeight: (_number(preferences, _fontWeightKey) ?? 400).round(),
      lineHeight:
          _number(preferences, _lineHeightKey) ??
          (hasSavedLayout ? 1.8 : defaults.lineHeight),
      paragraphSpacing:
          _number(preferences, _paragraphSpacingKey) ??
          (hasSavedLayout ? 12 : defaults.paragraphSpacing),
      horizontalPadding: _number(preferences, _horizontalPaddingKey) ?? 20,
      themePreset: preset,
      customBackgroundColor: _number(
        preferences,
        _customBackgroundKey,
      )?.toInt(),
      customImagePath: _string(preferences, _customImagePathKey),
      useCustomImage: _boolean(preferences, _useCustomImageKey) ?? false,
      customImageOverlayMode: ReaderImageOverlayMode.values.firstWhere(
        (mode) => mode.name == preferences.get(_customImageOverlayModeKey),
        orElse: () => ReaderImageOverlayMode.followText,
      ),
      customImageOverlayOpacity:
          _number(preferences, _customImageOverlayOpacityKey) ?? 0.28,
      customImageLightText:
          _boolean(preferences, _customImageLightTextKey) ?? false,
      letterSpacing: _number(preferences, _letterSpacingKey) ?? 0,
      verticalPadding: _number(preferences, _verticalPaddingKey) ?? 16,
      titleSize:
          _number(preferences, _titleSizeKey) ??
          (hasSavedLayout
              ? ReaderPreferences.snapFontSize(
                      _number(preferences, _fontSizeKey) ?? defaultFontSize,
                    ) +
                    2
              : defaults.titleSize),
      titleAlignment: ReaderTitleAlignment.values.firstWhere(
        (value) => value.name == preferences.get(_titleAlignmentKey),
        orElse: () => ReaderTitleAlignment.start,
      ),
      readingInfoMode: ReaderInfoMode.values.firstWhere(
        (mode) => mode.name == preferences.get(_readingInfoModeKey),
        orElse: () => _boolean(preferences, _showReadingInfoKey) == false
            ? ReaderInfoMode.hidden
            : ReaderInfoMode.compact,
      ),
      showSystemStatusBar:
          _boolean(preferences, _showSystemStatusBarKey) ?? true,
      showSystemNavigationBar:
          _boolean(preferences, _showSystemNavigationBarKey) ?? false,
      followSystemBrightness:
          _boolean(preferences, _followSystemBrightnessKey) ?? true,
      brightness: _number(preferences, _brightnessKey) ?? 0.5,
      negativeBrightness: _number(preferences, _negativeBrightnessKey) ?? 0,
      fontPath: _string(preferences, _fontPathKey),
      fontName: _string(preferences, _fontNameKey),
      builtinSerifFont: _boolean(preferences, _builtinSerifFontKey) ?? false,
      firstLineIndent: _boolean(preferences, _firstLineIndentKey) ?? true,
      justifyText: _boolean(preferences, _justifyTextKey) ?? true,
      pageMode: ReaderPageMode.values.firstWhere(
        (value) => value.name == preferences.get(_pageModeKey),
        orElse: () => ReaderPageMode.paged,
      ),
      textLayoutMode: ReaderTextLayoutMode.values.firstWhere(
        (value) => value.name == preferences.get(_textLayoutModeKey),
        orElse: () => ReaderTextLayoutMode.horizontal,
      ),
      pageTurnStyle: _pageTurnStyle(
        preferences.get(_pageTurnStyleKey),
        ReaderPageTurnStyle.slide,
      ),
      columnMode: ReaderColumnMode.values.firstWhere(
        (value) => value.name == preferences.get(_columnModeKey),
        orElse: () => ReaderColumnMode.auto,
      ),
      volumeKeyTurn: _boolean(preferences, _volumeKeyTurnKey) ?? false,
      keepScreenOn: _boolean(preferences, _keepScreenOnKey) ?? false,
      autoTurnSeconds: (_number(preferences, _autoTurnSecondsKey) ?? 10)
          .round(),
      autoReadPageMode: ReaderAutoReadPageMode.values.firstWhere(
        (mode) => mode.name == preferences.get(_autoReadPageModeKey),
        orElse: () => ReaderAutoReadPageMode.cover,
      ),
      listeningFollow: _boolean(preferences, _listeningFollowKey) ?? true,
      narrationHighlight: _boolean(preferences, _narrationHighlightKey) ?? true,
      narrationHighlightColor: _number(
        preferences,
        _narrationHighlightColorKey,
      )?.toInt(),
      narrationHighlightStyle: _number(
        preferences,
        _narrationHighlightStyleKey,
      )?.toInt(),
      dialogueHighlight: _boolean(preferences, _dialogueHighlightKey) ?? false,
      dialogueHighlightStyle: ReaderDialogueHighlightStyle.values.firstWhere(
        (style) => style.name == preferences.get(_dialogueHighlightStyleKey),
        orElse: () => ReaderDialogueHighlightStyle.automatic,
      ),
      continuousReading: _boolean(preferences, _continuousReadingKey) ?? true,
      neighborChapterPrefetchCount:
          (_number(preferences, _neighborChapterPrefetchCountKey) ?? 1).round(),
      scrollChapterMode: ReaderScrollChapterMode.values.firstWhere(
        (mode) => mode.name == preferences.getString(_scrollChapterModeKey),
        orElse: () => ReaderScrollChapterMode.joined,
      ),
      einkRefreshInterval: (_number(preferences, _einkRefreshIntervalKey) ?? 10)
          .round(),
      einkRefreshMode: _readerEnum(
        EinkRefreshMode.values,
        preferences.get(_einkRefreshModeKey),
        EinkRefreshMode.system,
      ),
      instantSwipeTurn: _boolean(preferences, _instantSwipeTurnKey) ?? false,
      tapLeftTurnsNext: _boolean(preferences, _tapLeftTurnsNextKey) ?? false,
      tapZones: _tapZones(preferences),
      showParagraphBubbles:
          _boolean(preferences, _showParagraphBubblesKey) ?? true,
      paragraphCommentCount:
          (_number(preferences, _paragraphCommentCountKey) ?? 20).round(),
      commentReplyBatchCount:
          (_number(preferences, _commentReplyBatchCountKey) ?? 5).round(),
      paragraphCommentImageMode: _readerEnum(
        ReaderParagraphCommentImageMode.values,
        preferences.get(_paragraphCommentImageModeKey),
        ReaderParagraphCommentImageMode.automatic,
      ),
      showVideoButton: _boolean(preferences, _showVideoButtonKey) ?? true,
      videoChapterSync: _boolean(preferences, _videoChapterSyncKey) ?? true,
      desktopSidebarOpen: _boolean(preferences, _desktopSidebarOpenKey) ?? true,
    );
    return _migrateReaderUnits(snapshot).normalized();
  }

  Future<void> save() {
    final snapshot = normalized();
    final previous = _writes ?? Future<void>.value();
    final write = previous.then((_) => snapshot._write());
    final settled = write.catchError((Object _) {});
    _writes = settled;
    return write.whenComplete(() {
      if (identical(_writes, settled)) _writes = null;
    });
  }

  Future<void> _write() async {
    final preferences = await SharedPreferences.getInstance();
    final value = normalized();
    await Future.wait<bool>([
      preferences.setString(
        _styleKey,
        jsonEncode(_durableReaderStyle(value.style)),
      ),
      preferences.setDouble(_fontSizeKey, value.fontSize),
      preferences.setInt(_fontWeightKey, value.fontWeight),
      preferences.setDouble(_lineHeightKey, value.lineHeight),
      preferences.setDouble(_paragraphSpacingKey, value.paragraphSpacing),
      preferences.setDouble(_horizontalPaddingKey, value.horizontalPadding),
      preferences.setString(_themePresetKey, value.themePreset.name),
      if (value.customBackgroundColor == null)
        preferences.remove(_customBackgroundKey)
      else
        preferences.setInt(_customBackgroundKey, value.customBackgroundColor!),
      if (value.customImagePath.isEmpty)
        preferences.remove(_customImagePathKey)
      else
        preferences.setString(_customImagePathKey, value.customImagePath),
      preferences.setBool(_useCustomImageKey, value.useCustomImage),
      preferences.setString(
        _customImageOverlayModeKey,
        value.customImageOverlayMode.name,
      ),
      preferences.setDouble(
        _customImageOverlayOpacityKey,
        value.customImageOverlayOpacity,
      ),
      preferences.setBool(_customImageLightTextKey, value.customImageLightText),
      preferences.setDouble(_letterSpacingKey, value.letterSpacing),
      preferences.setDouble(_verticalPaddingKey, value.verticalPadding),
      preferences.setDouble(_titleSizeKey, value.titleSize),
      preferences.setString(_titleAlignmentKey, value.titleAlignment.name),
      preferences.setBool(_showReadingInfoKey, value.showReadingInfo),
      preferences.setString(_readingInfoModeKey, value.readingInfoMode.name),
      preferences.setBool(_showSystemStatusBarKey, value.showSystemStatusBar),
      preferences.setBool(
        _showSystemNavigationBarKey,
        value.showSystemNavigationBar,
      ),
      preferences.setBool(
        _followSystemBrightnessKey,
        value.followSystemBrightness,
      ),
      preferences.setDouble(_brightnessKey, value.brightness),
      preferences.setDouble(_negativeBrightnessKey, value.negativeBrightness),
      preferences.setString(_fontPathKey, value.fontPath),
      preferences.setString(_fontNameKey, value.fontName),
      preferences.setBool(_builtinSerifFontKey, value.builtinSerifFont),
      preferences.setBool(_firstLineIndentKey, value.firstLineIndent),
      preferences.setBool(_justifyTextKey, value.justifyText),
      preferences.setString(_pageModeKey, value.pageMode.name),
      preferences.setString(_textLayoutModeKey, value.textLayoutMode.name),
      preferences.setString(_pageTurnStyleKey, value.pageTurnStyle.name),
      preferences.setString(_columnModeKey, value.columnMode.name),
      preferences.setBool(_volumeKeyTurnKey, value.volumeKeyTurn),
      preferences.setBool(_keepScreenOnKey, value.keepScreenOn),
      preferences.setInt(_autoTurnSecondsKey, value.autoTurnSeconds),
      preferences.setString(_autoReadPageModeKey, value.autoReadPageMode.name),
      preferences.setBool(_listeningFollowKey, value.listeningFollow),
      preferences.setBool(_narrationHighlightKey, value.narrationHighlight),
      if (value.narrationHighlightColor == null)
        preferences.remove(_narrationHighlightColorKey)
      else
        preferences.setInt(
          _narrationHighlightColorKey,
          value.narrationHighlightColor!,
        ),
      if (value.narrationHighlightStyle == null)
        preferences.remove(_narrationHighlightStyleKey)
      else
        preferences.setInt(
          _narrationHighlightStyleKey,
          value.narrationHighlightStyle!,
        ),
      preferences.setBool(_dialogueHighlightKey, value.dialogueHighlight),
      preferences.setString(
        _dialogueHighlightStyleKey,
        value.dialogueHighlightStyle.name,
      ),
      preferences.setBool(_continuousReadingKey, value.continuousReading),
      preferences.setInt(
        _neighborChapterPrefetchCountKey,
        value.neighborChapterPrefetchCount,
      ),
      preferences.setString(
        _scrollChapterModeKey,
        value.scrollChapterMode.name,
      ),
      preferences.setInt(_einkRefreshIntervalKey, value.einkRefreshInterval),
      preferences.setString(_einkRefreshModeKey, value.einkRefreshMode.name),
      preferences.setBool(_instantSwipeTurnKey, value.instantSwipeTurn),
      preferences.setBool(_tapLeftTurnsNextKey, value.tapLeftTurnsNext),
      preferences.setStringList(
        _tapZonesKey,
        encodeReaderTapZones(value.tapZones),
      ),
      preferences.setBool(_showParagraphBubblesKey, value.showParagraphBubbles),
      preferences.setInt(
        _paragraphCommentCountKey,
        value.paragraphCommentCount,
      ),
      preferences.setInt(
        _commentReplyBatchCountKey,
        value.commentReplyBatchCount,
      ),
      preferences.setString(
        _paragraphCommentImageModeKey,
        value.paragraphCommentImageMode.name,
      ),
      preferences.setBool(_showVideoButtonKey, value.showVideoButton),
      preferences.setBool(_videoChapterSyncKey, value.videoChapterSync),
      preferences.setBool(_desktopSidebarOpenKey, value.desktopSidebarOpen),
    ]);
  }
}
