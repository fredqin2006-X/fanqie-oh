import 'package:flutter/material.dart';

import 'app_theme_style.dart';

/// Shared appearance tokens. Layout preferences and reading typography remain
/// owned by their existing stores; a style switch changes presentation only.
@immutable
class AppStyleTokens extends ThemeExtension<AppStyleTokens> {
  const AppStyleTokens({
    required this.style,
    required this.panelRadius,
    required this.coverRadius,
    required this.panelPadding,
    required this.pageGutter,
    required this.sectionGap,
    required this.entryGap,
    required this.showDecorativeCodes,
  });

  const AppStyleTokens.archive()
    : style = AppThemeStyle.archive,
      panelRadius = 4,
      coverRadius = 3,
      panelPadding = 16,
      pageGutter = 24,
      sectionGap = 24,
      entryGap = 14,
      showDecorativeCodes = true;

  const AppStyleTokens.classic()
    : style = AppThemeStyle.classic,
      panelRadius = 16,
      coverRadius = 10,
      panelPadding = 12,
      pageGutter = 16,
      sectionGap = 16,
      entryGap = 8,
      showDecorativeCodes = false;

  const AppStyleTokens.minimal()
    : style = AppThemeStyle.minimal,
      panelRadius = 20,
      coverRadius = 10,
      panelPadding = 16,
      pageGutter = 16,
      sectionGap = 16,
      entryGap = 12,
      showDecorativeCodes = false;

  /// 书斋：宣纸暖底 + 黛青点缀，圆角介于经典与极简之间，留白略宽。
  const AppStyleTokens.study()
    : style = AppThemeStyle.study,
      panelRadius = 12,
      coverRadius = 6,
      panelPadding = 16,
      pageGutter = 20,
      sectionGap = 20,
      entryGap = 12,
      showDecorativeCodes = false;

  factory AppStyleTokens.forStyle(AppThemeStyle style) => switch (style) {
    AppThemeStyle.classic => const AppStyleTokens.classic(),
    AppThemeStyle.archive => const AppStyleTokens.archive(),
    AppThemeStyle.minimal => const AppStyleTokens.minimal(),
    AppThemeStyle.study => const AppStyleTokens.study(),
  };

  static AppStyleTokens of(BuildContext context) =>
      Theme.of(context).extension<AppStyleTokens>() ??
      const AppStyleTokens.archive();

  final AppThemeStyle style;
  final double panelRadius;
  final double coverRadius;
  final double panelPadding;
  final double pageGutter;
  final double sectionGap;
  final double entryGap;
  final bool showDecorativeCodes;

  /// Non-archive card shell shared by classic, minimal and study; use
  /// [isMinimal], [isStudy] or [style] where they diverge.
  bool get isClassic => style != AppThemeStyle.archive;
  bool get isMinimal => style == AppThemeStyle.minimal;
  bool get isStudy => style == AppThemeStyle.study;
  bool get isArchive => style == AppThemeStyle.archive;

  @override
  AppStyleTokens copyWith({
    AppThemeStyle? style,
    double? panelRadius,
    double? coverRadius,
    double? panelPadding,
    double? pageGutter,
    double? sectionGap,
    double? entryGap,
    bool? showDecorativeCodes,
  }) => AppStyleTokens(
    style: style ?? this.style,
    panelRadius: panelRadius ?? this.panelRadius,
    coverRadius: coverRadius ?? this.coverRadius,
    panelPadding: panelPadding ?? this.panelPadding,
    pageGutter: pageGutter ?? this.pageGutter,
    sectionGap: sectionGap ?? this.sectionGap,
    entryGap: entryGap ?? this.entryGap,
    showDecorativeCodes: showDecorativeCodes ?? this.showDecorativeCodes,
  );

  @override
  AppStyleTokens lerp(AppStyleTokens? other, double t) {
    if (other == null) return this;
    double blend(double a, double b) => a + (b - a) * t;
    return AppStyleTokens(
      style: t < .5 ? style : other.style,
      panelRadius: blend(panelRadius, other.panelRadius),
      coverRadius: blend(coverRadius, other.coverRadius),
      panelPadding: blend(panelPadding, other.panelPadding),
      pageGutter: blend(pageGutter, other.pageGutter),
      sectionGap: blend(sectionGap, other.sectionGap),
      entryGap: blend(entryGap, other.entryGap),
      showDecorativeCodes: t < .5
          ? showDecorativeCodes
          : other.showDecorativeCodes,
    );
  }
}
