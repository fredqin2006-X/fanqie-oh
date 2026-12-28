import 'package:flutter/foundation.dart';

/// Metadata for one bundled reader paper/background texture in
/// `assets/reader/backgrounds/`.
@immutable
class ReaderBackgroundTexture {
  const ReaderBackgroundTexture({
    required this.fileName,
    required this.label,
    this.isDark = false,
  });

  final String fileName;
  final String label;
  final bool isDark;

  String get assetPath => '${ReaderBackgroundTextures.assetPrefix}$fileName';
}

/// Registry and resolver for the built-in reader texture gallery.
class ReaderBackgroundTextures {
  const ReaderBackgroundTextures._();

  static const assetPrefix = 'assets/reader/backgrounds/';

  /// Legacy Legado `.png` names that were re-encoded as `.webp` in this repo.
  static const legacyAliases = <String, String>{
    '暖色渐变.png': '暖色渐变.webp',
    '竹影之韵.png': '竹影之韵.webp',
    '灰色雾霭.png': '灰色雾霭.webp',
    '秋山书意-日间.png': '秋山书意-日间.webp',
    '秋山书意-夜间.png': '秋山书意-夜间.webp',
  };

  static const all = <ReaderBackgroundTexture>[
    ReaderBackgroundTexture(fileName: '羊皮纸1.jpg', label: '羊皮纸 1'),
    ReaderBackgroundTexture(fileName: '羊皮纸2.jpg', label: '羊皮纸 2'),
    ReaderBackgroundTexture(fileName: '羊皮纸3.jpg', label: '羊皮纸 3'),
    ReaderBackgroundTexture(fileName: '羊皮纸4.jpg', label: '羊皮纸 4'),
    ReaderBackgroundTexture(fileName: '新羊皮纸.jpg', label: '新羊皮纸'),
    ReaderBackgroundTexture(fileName: '护眼漫绿.jpg', label: '护眼漫绿'),
    ReaderBackgroundTexture(fileName: '山水画.jpg', label: '山水画'),
    ReaderBackgroundTexture(fileName: '竹影之韵.webp', label: '竹影之韵'),
    ReaderBackgroundTexture(fileName: '秋山书意-日间.webp', label: '秋山日间'),
    ReaderBackgroundTexture(fileName: '暖色渐变.webp', label: '暖色渐变'),
    ReaderBackgroundTexture(fileName: '清新时光.jpg', label: '清新时光'),
    ReaderBackgroundTexture(fileName: '午后沙滩.jpg', label: '午后沙滩'),
    ReaderBackgroundTexture(fileName: '明媚倾城.jpg', label: '明媚倾城'),
    ReaderBackgroundTexture(fileName: '山水墨影.jpg', label: '山水墨影'),
    ReaderBackgroundTexture(fileName: '灰色雾霭.webp', label: '灰色雾霭'),
    ReaderBackgroundTexture(fileName: '起点读书.jpg', label: '浅暖纸纹'),
    ReaderBackgroundTexture(fileName: '边彩画布.jpg', label: '边彩画布'),
    ReaderBackgroundTexture(
      fileName: '秋山书意-夜间.webp',
      label: '秋山夜间',
      isDark: true,
    ),
    ReaderBackgroundTexture(fileName: '宁静夜色.jpg', label: '宁静夜色', isDark: true),
    ReaderBackgroundTexture(fileName: '深宫魅影.jpg', label: '深宫魅影', isDark: true),
  ];

  static final Map<String, ReaderBackgroundTexture> _byFileName = {
    for (final texture in all) texture.fileName: texture,
  };

  /// Resolves a stored `bgStr` value (bare filename, legacy `.png` alias, or
  /// full `assets/reader/backgrounds/...` path) to its texture metadata.
  static ReaderBackgroundTexture? find(String raw) {
    final trimmed = raw.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) return null;
    final stripped = trimmed.startsWith(assetPrefix)
        ? trimmed.substring(assetPrefix.length)
        : trimmed;
    final canonical = legacyAliases[stripped] ?? stripped;
    return _byFileName[canonical];
  }

  /// Resolves a stored `bgStr` value to a bundled Flutter asset path, or `null`
  /// if it does not match any bundled texture.
  static String? resolveAssetPath(String raw) => find(raw)?.assetPath;
}
