import 'package:flutter/material.dart';

import '../../../services/app_locale_service.dart';

/// Converts [value] to Traditional Chinese when Traditional Chinese is active.
String appText(BuildContext context, String value) =>
    AppLocaleService.instance.convert(value);

class AppText extends Text {
  const AppText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
  });

  @override
  String? get data {
    final raw = super.data;
    if (raw == null) return null;
    return AppLocaleService.instance.convert(raw);
  }

  @override
  String? get semanticsLabel {
    final raw = super.semanticsLabel;
    if (raw == null) return null;
    return AppLocaleService.instance.convert(raw);
  }
}
