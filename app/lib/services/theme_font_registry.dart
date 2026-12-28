import 'dart:io';

import 'package:flutter/services.dart';

/// Dynamically registers bundled theme `.ttf`/`.otf` font files with Flutter's
/// [FontLoader] so custom theme packages can distribute and apply typefaces
/// without recompiling the app.
class ThemeFontRegistry {
  static const maxFontBytes = 12 * 1024 * 1024;
  static final Set<String> _loadedFamilies = <String>{};

  /// Validates that [bytes] is a supported TrueType / OpenType / TTC font
  /// binary and within [maxFontBytes].
  static bool isValidFontBytes(Uint8List bytes) {
    if (bytes.length < 12 || bytes.length > maxFontBytes) return false;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];
    // TrueType (0x00010000)
    if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return true;
    // OpenType ('OTTO')
    if (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) return true;
    // Apple TrueType ('true')
    if (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) return true;
    // TrueType Collection ('ttcf')
    if (b0 == 0x74 && b1 == 0x74 && b2 == 0x63 && b3 == 0x66) return true;
    return false;
  }

  /// Ensures [family] backed by [path] is loaded into the Flutter engine.
  /// Safe to call repeatedly; no-ops if already loaded or if the file is gone.
  static Future<bool> ensureLoaded({
    required String? family,
    required String? path,
  }) async {
    if (family == null || family.isEmpty || path == null || path.isEmpty) {
      return false;
    }
    if (_loadedFamilies.contains(family)) return true;
    try {
      final file = File(path);
      if (!await file.exists()) return false;
      final length = await file.length();
      if (length <= 0 || length > maxFontBytes) return false;
      final bytes = await file.readAsBytes();
      if (!isValidFontBytes(bytes)) return false;
      final loader = FontLoader(family);
      loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedFamilies.add(family);
      return true;
    } catch (_) {
      return false;
    }
  }
}
