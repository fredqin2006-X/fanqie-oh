import 'package:flutter/material.dart';

import '../../services/reader_preferences.dart';

/// Official 7.0.9.32: un4.j.e (b7h/b7j/b7k/b7l),
/// ReaderCommonColor.getGlobalButtonTextColor / getGlobalText70Color.
extension ReaderPlayerColors on ReaderThemePreset {
  Color get playerBackground => switch (this) {
    ReaderThemePreset.light => const Color(0xFF6B6B6B),
    ReaderThemePreset.eyeCare => const Color(0xFF6A7065),
    ReaderThemePreset.parchment => const Color(0xFF7E6E52),
    ReaderThemePreset.dark => const Color(0xFF333333),
    ReaderThemePreset.eink => Colors.black,
    ReaderThemePreset.mistBlue => const Color(0xFF496A89),
  };

  Color get playerText => switch (this) {
    ReaderThemePreset.eyeCare => const Color(0xFFEDFAE9),
    ReaderThemePreset.parchment => const Color(0xFFFFF1E0),
    ReaderThemePreset.dark => const Color(0x99FFFFFF),
    _ => Colors.white,
  };
}
