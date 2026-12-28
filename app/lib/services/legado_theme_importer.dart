import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';

import 'app_style_tokens.dart';
import 'app_theme.dart';
import 'app_theme_style.dart';
import 'theme_package.dart';

/// Result of parsing an external Legado / Legado NG / MD3 ZIP theme package.
/// Images remain raw bytes until validated and persisted by [ThemePackageFiles].
class LegadoThemeImportDraft {
  const LegadoThemeImportDraft({
    required this.name,
    required this.sourceFormat,
    required this.baseStyle,
    required this.light,
    required this.dark,
    required this.radius,
    required this.presentation,
    required this.ignoredCategories,
    required this.metadataExtension,
    this.metadata = const ThemeMetadata(),
    this.seed,
    this.dayBackgroundBytes,
    this.nightBackgroundBytes,
    this.defaultCoverBytes,
    this.coverAlbumBytes = const [],
    this.containerBackgroundBytes = const {},
    this.navIconBytes = const {},
    this.fontBytes,
  });

  final String name;
  final String sourceFormat;
  final AppThemeStyle baseStyle;
  final ThemeColors light;
  final ThemeColors dark;
  final double radius;
  final ThemePresentation presentation;
  final List<String> ignoredCategories;
  final Map<String, dynamic> metadataExtension;
  final ThemeMetadata metadata;
  final ThemeSeedSpec? seed;
  final Uint8List? dayBackgroundBytes;
  final Uint8List? nightBackgroundBytes;
  final Uint8List? defaultCoverBytes;
  final List<Uint8List> coverAlbumBytes;
  final Map<String, Uint8List> containerBackgroundBytes;
  final Map<String, Uint8List> navIconBytes;
  final Uint8List? fontBytes;
}

/// Safe ZIP reader and format mapper for external Legado theme packages:
/// 1. `manifest.json` (legado_NG / legado-with-MD3 PORTABLE_V1)
/// 2. `application_theme.json` (legacy legado-with-MD3 V1)
/// 3. `theme.json` (rimvoid/legado single-side theme package)
class LegadoThemeImporter {
  static const maxEntries = 256;
  static const maxManifestBytes = 512 * 1024;
  static const maxEntryBytes = 10 * 1024 * 1024;
  static const maxTotalBytes = 32 * 1024 * 1024;
  static const maxCompressionRatio = 100;
  static const _ratioCheckMinBytes = 64 * 1024;

  static bool looksLikeZip(Uint8List bytes) =>
      bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

  /// Parses a standalone Legado / legado_NG JSON file (not wrapped in a ZIP),
  /// such as community `theme.json` links (`themeName`, `accentColor`,
  /// `backgroundColor`, `bottomBackground`, `primaryColor`, `isNightTheme`)
  /// or a JSON array of Legado theme objects. Returns `null` if [decoded] is
  /// not a recognized Legado theme JSON payload.
  static LegadoThemeImportDraft? tryParseStandaloneJson(
    Object? decoded, {
    AppThemeStyle fallbackBaseStyle = AppThemeStyle.classic,
  }) {
    Map<String, dynamic>? root;
    if (decoded is Map<String, dynamic>) {
      root = decoded;
    } else if (decoded is List) {
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          root = item;
          break;
        }
      }
    }
    if (root == null) return null;
    if (root['format'] == 'fqapp-theme') return null;

    if (root['formatVersion'] == 1 && root['config'] is Map<String, dynamic>) {
      return _parsePortableManifest('', root, const {}, fallbackBaseStyle);
    }
    if (root.containsKey('cPrimary') ||
        root.containsKey('cNPrimary') ||
        root.containsKey('paletteStyle')) {
      return _parseLegacyApplicationTheme(
        '',
        root,
        const {},
        fallbackBaseStyle,
      );
    }
    if (root.containsKey('themeName') ||
        root.containsKey('accentColor') ||
        root.containsKey('backgroundColor') ||
        root.containsKey('primaryColor')) {
      return _parseRimvoidTheme('', root, const {}, fallbackBaseStyle);
    }
    return null;
  }

  static LegadoThemeImportDraft parseZip(
    Uint8List bytes, {
    AppThemeStyle fallbackBaseStyle = AppThemeStyle.classic,
  }) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } catch (_) {
      throw const FormatException('主题压缩包已损坏或不是有效的 ZIP 文件');
    }

    if (archive.files.length > maxEntries) {
      throw const FormatException('主题压缩包内文件数量超过安全上限（256 个）');
    }

    final entries = <String, ArchiveFile>{};
    final lowerNames = <String>{};
    var totalUncompressed = 0;

    for (final file in archive.files) {
      final normalized = _validateEntryPath(file.name, isDir: !file.isFile);
      if (normalized.isEmpty) continue;
      final lower = normalized.toLowerCase();
      if (!lowerNames.add(lower)) {
        throw FormatException('主题压缩包包含重名路径：$normalized');
      }
      if (!file.isFile) continue;

      final declaredSize = file.size;
      if (declaredSize < 0 || declaredSize > maxEntryBytes) {
        throw FormatException('主题压缩包内文件过大：$normalized');
      }
      final compressedSize = file.rawContent?.length ?? 0;
      if (declaredSize > _ratioCheckMinBytes &&
          compressedSize > 0 &&
          declaredSize / compressedSize > maxCompressionRatio) {
        throw FormatException('主题压缩包压缩比异常，已拦截：$normalized');
      }
      totalUncompressed += declaredSize;
      if (totalUncompressed > maxTotalBytes) {
        throw const FormatException('主题压缩包解压后总大小超过 32 MB 上限');
      }
      entries[normalized] = file;
    }

    final manifestEntry = _findManifest(entries, 'manifest.json');
    final legacyEntry = _findManifest(entries, 'application_theme.json');
    final rimvoidEntry = _findManifest(entries, 'theme.json');

    final foundCount = [
      manifestEntry,
      legacyEntry,
      rimvoidEntry,
    ].where((e) => e != null).length;
    if (foundCount == 0) {
      throw const FormatException(
        '主题压缩包缺少 manifest.json、application_theme.json 或 theme.json',
      );
    }
    if (foundCount > 1) {
      throw const FormatException('主题压缩包同时包含多种主题清单，无法确定格式');
    }

    if (manifestEntry != null) {
      return _parsePortableManifest(
        manifestEntry.key,
        _readManifestJson(manifestEntry.value),
        entries,
        fallbackBaseStyle,
      );
    }
    if (legacyEntry != null) {
      return _parseLegacyApplicationTheme(
        legacyEntry.key,
        _readManifestJson(legacyEntry.value),
        entries,
        fallbackBaseStyle,
      );
    }
    return _parseRimvoidTheme(
      rimvoidEntry!.key,
      _readManifestJson(rimvoidEntry.value),
      entries,
      fallbackBaseStyle,
    );
  }

  static MapEntry<String, ArchiveFile>? _findManifest(
    Map<String, ArchiveFile> entries,
    String fileName,
  ) {
    for (final entry in entries.entries) {
      final base = entry.key.split('/').last.toLowerCase();
      if (base == fileName) return entry;
    }
    return null;
  }

  static Map<String, dynamic> _readManifestJson(ArchiveFile file) {
    final data = _readEntryBytes(file, maxBytes: maxManifestBytes);
    try {
      final decoded = jsonDecode(utf8.decode(data));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('主题清单根节点不是有效的 JSON 对象');
      }
      return decoded;
    } on FormatException catch (error) {
      throw FormatException('主题清单 JSON 格式无效：${error.message}');
    }
  }

  static Uint8List _readEntryBytes(ArchiveFile file, {required int maxBytes}) {
    final content = file.content;
    if (content.length > maxBytes) {
      throw FormatException('主题包内文件超过大小限制：${file.name}');
    }
    return content;
  }

  static String _validateEntryPath(String raw, {required bool isDir}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (isDir) return '';
      throw const FormatException('主题压缩包包含空路径条目');
    }
    if (trimmed.startsWith('/') ||
        trimmed.startsWith('\\') ||
        trimmed.contains(':')) {
      throw FormatException('主题压缩包包含非法绝对路径：$raw');
    }
    final normalized = trimmed.replaceAll('\\', '/');
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) {
      if (isDir) return '';
      throw FormatException('主题压缩包包含非法路径：$raw');
    }
    for (final segment in segments) {
      if (segment == '.' || segment == '..') {
        throw FormatException('主题压缩包包含非法路径穿越：$raw');
      }
      if (segment.codeUnits.any((c) => c < 32)) {
        throw FormatException('主题压缩包包含非法控制字符路径：$raw');
      }
    }
    return segments.join('/');
  }

  static String _parentPrefix(String manifestPath) {
    final index = manifestPath.lastIndexOf('/');
    return index < 0 ? '' : manifestPath.substring(0, index + 1);
  }

  static Uint8List? _resolveImageBytes(
    Map<String, ArchiveFile> entries,
    String basePrefix,
    String? rawPath,
  ) {
    if (rawPath == null || rawPath.trim().isEmpty) return null;
    final clean = rawPath.trim().replaceAll('\\', '/');
    if (clean.startsWith('/') || clean.contains('..') || clean.contains(':')) {
      return null;
    }
    final candidates = <String>[
      clean,
      if (basePrefix.isNotEmpty) '$basePrefix$clean',
      clean.split('/').last,
    ];
    for (final candidate in candidates) {
      final exact = entries[candidate];
      if (exact != null) {
        return _readEntryBytes(exact, maxBytes: maxEntryBytes);
      }
      final lower = candidate.toLowerCase();
      for (final entry in entries.entries) {
        if (entry.key.toLowerCase() == lower) {
          return _readEntryBytes(entry.value, maxBytes: maxEntryBytes);
        }
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 1. legado_NG / legado-with-MD3 PORTABLE_V1 (manifest.json)
  // ---------------------------------------------------------------------------
  static LegadoThemeImportDraft _parsePortableManifest(
    String manifestPath,
    Map<String, dynamic> root,
    Map<String, ArchiveFile> entries,
    AppThemeStyle fallbackBaseStyle,
  ) {
    final formatVersion = root['formatVersion'];
    if (formatVersion != 1) {
      throw FormatException('不支持的 manifest.json 版本：$formatVersion');
    }
    final config = root['config'];
    if (config is! Map<String, dynamic>) {
      throw const FormatException('manifest.json 缺少有效的 config 对象');
    }
    final resources = root['resources'] is Map
        ? (root['resources'] as Map).map(
            (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
          )
        : const <String, String>{};
    final name =
        _nonEmptyString(root['name']) ??
        _nonEmptyString(config['themeName']) ??
        'Legado 主题';
    return _mapMd3Config(
      name: name,
      sourceFormat: 'legado-ng-portable-v1',
      manifestPath: manifestPath,
      root: root,
      config: config,
      resources: resources,
      entries: entries,
      fallbackBaseStyle: fallbackBaseStyle,
    );
  }

  // ---------------------------------------------------------------------------
  // 2. Legacy legado-with-MD3 (application_theme.json)
  // ---------------------------------------------------------------------------
  static LegadoThemeImportDraft _parseLegacyApplicationTheme(
    String manifestPath,
    Map<String, dynamic> root,
    Map<String, ArchiveFile> entries,
    AppThemeStyle fallbackBaseStyle,
  ) {
    final config = root['config'] is Map<String, dynamic>
        ? root['config'] as Map<String, dynamic>
        : root;
    final name =
        _nonEmptyString(root['name']) ??
        _nonEmptyString(config['themeName']) ??
        'Legado 主题';
    return _mapMd3Config(
      name: name,
      sourceFormat: 'legado-md3-legacy-v1',
      manifestPath: manifestPath,
      root: root,
      config: config,
      resources: const {},
      entries: entries,
      fallbackBaseStyle: fallbackBaseStyle,
    );
  }

  static LegadoThemeImportDraft _mapMd3Config({
    required String name,
    required String sourceFormat,
    required String manifestPath,
    required Map<String, dynamic> root,
    required Map<String, dynamic> config,
    required Map<String, String> resources,
    required Map<String, ArchiveFile> entries,
    required AppThemeStyle fallbackBaseStyle,
  }) {
    final basePrefix = _parentPrefix(manifestPath);
    final paletteStyle =
        _nonEmptyString(config['paletteStyle']) ??
        _nonEmptyString(config['customMode']) ??
        'tonalSpot';
    final variant = _mapDynamicSchemeVariant(paletteStyle);
    final contrastLevel = _mapContrastLevel(config['customContrast']);
    final pureBlack = config['isPureBlack'] == true;

    final defaultLight = ThemeColors.fromTheme(
      AppTheme.createTheme(Brightness.light, style: fallbackBaseStyle),
    );
    final defaultDark = ThemeColors.fromTheme(
      AppTheme.createTheme(Brightness.dark, style: fallbackBaseStyle),
    );

    final lightSeed = _parseColorInt(config['cPrimary']);
    final darkSeed = _parseColorInt(config['cNPrimary']) ?? lightSeed;

    final lightBase = lightSeed != null
        ? ThemeColors.fromSeed(
            seed: lightSeed,
            brightness: Brightness.light,
            variant: variant,
            contrastLevel: contrastLevel,
            pureBlack: false,
          )
        : defaultLight;
    final darkBase = darkSeed != null
        ? ThemeColors.fromSeed(
            seed: darkSeed,
            brightness: Brightness.dark,
            variant: variant,
            contrastLevel: contrastLevel,
            pureBlack: pureBlack,
          )
        : (pureBlack
              ? defaultDark.withManualOverride(
                  background: const Color(0xff000000),
                  card: const Color(0xff141418),
                )
              : defaultDark);

    final light = lightBase.withManualOverride(
      accent: _parseColorInt(config['themeColor']),
      background: _parseColorInt(config['themeBackgroundColor']),
      card:
          _parseColorInt(config['labelContainerColor']) ??
          _parseColorInt(config['bookshelfCardColor']),
      text: _parseColorInt(config['primaryTextColor']),
      muted: _parseColorInt(config['secondaryTextColor']),
    );
    final dark = darkBase.withManualOverride(
      accent: _parseColorInt(config['themeColorNight']),
      background: _parseColorInt(config['themeBackgroundColorNight']),
      card:
          _parseColorInt(config['labelContainerColorNight']) ??
          _parseColorInt(config['bookshelfCardColorDark']),
      text: _parseColorInt(config['primaryTextColorNight']),
      muted: _parseColorInt(config['secondaryTextColorNight']),
    );

    final overrideRadius = config['overrideBaseCardCornerRadius'] == true;
    final rawRadius = _parseDouble(config['baseCardCornerRadius']);
    final radius = overrideRadius && rawRadius != null
        ? rawRadius.clamp(0.0, 32.0)
        : AppStyleTokens.forStyle(fallbackBaseStyle).panelRadius;

    final dayBgPath =
        _nonEmptyString(resources['bgImageLight']) ??
        _nonEmptyString(config['bgImageLight']);
    final nightBgPath =
        _nonEmptyString(resources['bgImageDark']) ??
        _nonEmptyString(config['bgImageDark']);
    final dayBgBytes = _resolveImageBytes(entries, basePrefix, dayBgPath);
    final nightBgBytes = _resolveImageBytes(entries, basePrefix, nightBgPath);

    final dayBlur =
        (_parseDouble(config['bgImageLightBlur']) ??
                _parseDouble(config['backgroundImgBlur']) ??
                0.0)
            .clamp(0.0, 24.0);
    final nightBlur =
        (_parseDouble(config['bgImageDarkBlur']) ??
                _parseDouble(config['backgroundImgBlur']) ??
                0.0)
            .clamp(0.0, 24.0);

    final rawBottomOpacity = _parseDouble(config['bottomBarOpacity']);
    final dockOpacity = rawBottomOpacity != null
        ? (rawBottomOpacity / 100.0).clamp(0.25, 1.0)
        : 0.96;
    final dockFloating =
        config['transparentNavBar'] == true ||
        (rawBottomOpacity != null && rawBottomOpacity < 100);

    final defaultCoverPath =
        _nonEmptyString(resources['coverDefaultImage']) ??
        _nonEmptyString(config['coverDefaultImage']) ??
        _nonEmptyString(resources['coverDefaultImageDark']) ??
        _nonEmptyString(config['coverDefaultImageDark']);
    final defaultCoverBytes = _resolveImageBytes(
      entries,
      basePrefix,
      defaultCoverPath,
    );

    final coverAlbumBytes = <Uint8List>[];
    if (root['coverAlbums'] is List) {
      for (final item in (root['coverAlbums'] as List)) {
        if (coverAlbumBytes.length >= ThemeCoverSpec.maxAlbumImages) break;
        final path = item is String
            ? _nonEmptyString(item)
            : (item is Map ? _nonEmptyString(item['path']) : null);
        final bytes = _resolveImageBytes(entries, basePrefix, path);
        if (bytes != null) coverAlbumBytes.add(bytes);
      }
    }

    final containerBgBytes = <String, Uint8List>{};
    void tryContainer(String slot, List<String?> candidates) {
      for (final raw in candidates) {
        final bytes = _resolveImageBytes(entries, basePrefix, raw);
        if (bytes != null) {
          containerBgBytes[slot] = bytes;
          return;
        }
      }
    }

    tryContainer('detail', [
      _nonEmptyString(resources['containerDetail']),
      _nonEmptyString(resources['largeContainerBackgroundImageLight']),
      _nonEmptyString(config['largeContainerBackgroundImageLight']),
    ]);
    tryContainer('panel', [
      _nonEmptyString(resources['containerPanel']),
      _nonEmptyString(resources['itemBackgroundImageLight']),
      _nonEmptyString(config['itemBackgroundImageLight']),
    ]);
    tryContainer('search', [_nonEmptyString(resources['containerSearch'])]);
    tryContainer('drawer', [_nonEmptyString(resources['containerDrawer'])]);

    final enableBlur =
        config['enableBlur'] == true || config['enableProgressiveBlur'] == true;
    final glassBlur =
        (_parseDouble(config['containerGlassBlur']) ??
                _parseDouble(config['cardBackgroundBlur']) ??
                (enableBlur ? 12.0 : 0.0))
            .clamp(0.0, 24.0);
    final explicitOpacity = _parseDouble(config['containerOpacity']);
    ThemeContainerBackgroundSpec buildContainerSpec(String slot) {
      final hasImage = containerBgBytes.containsKey(slot);
      final customized =
          hasImage || glassBlur > 0 || explicitOpacity != null || enableBlur;
      if (!customized) return const ThemeContainerBackgroundSpec();
      final opacity =
          (explicitOpacity ??
                  (enableBlur
                      ? 0.84
                      : hasImage
                      ? 0.82
                      : 1.0))
              .clamp(0.25, 1.0);
      return ThemeContainerBackgroundSpec(
        blur: hasImage && (slot == 'detail' || slot == 'panel') ? dayBlur : 0,
        opacity: opacity,
        glassBlur: glassBlur,
      );
    }

    final containersSpec = ThemeContainersSpec(
      detail: buildContainerSpec('detail'),
      panel: buildContainerSpec('panel'),
      search: buildContainerSpec('search'),
      drawer: buildContainerSpec('drawer'),
    );

    final navIconBytes = <String, Uint8List>{};
    const navKeyMap = <String, List<String>>{
      'home': ['navIconHome', 'navIconDiscover'],
      'drama': ['navIconDrama', 'navIconExplore'],
      'shelf': ['navIconShelf', 'navIconBookshelf'],
      'profile': ['navIconProfile', 'navIconMine'],
    };
    for (final entry in navKeyMap.entries) {
      for (final key in entry.value) {
        final raw =
            _nonEmptyString(resources[key]) ?? _nonEmptyString(config[key]);
        final bytes = _resolveImageBytes(entries, basePrefix, raw);
        if (bytes != null) {
          navIconBytes[entry.key] = bytes;
          break;
        }
      }
    }

    final fontPath =
        _nonEmptyString(resources['appFontPath']) ??
        _nonEmptyString(config['appFontPath']) ??
        _firstFontEntry(entries);
    final fontBytes = _resolveImageBytes(entries, basePrefix, fontPath);

    final presentation = ThemePresentation(
      dayBackground: ThemeBackgroundSpec(blur: dayBlur),
      nightBackground: ThemeBackgroundSpec(blur: nightBlur),
      dock: ThemeDockSpec(floating: dockFloating, opacity: dockOpacity),
      navigation: ThemeNavigationSpec(
        launcherIcon: _nonEmptyString(config['launcherIcon']) ?? 'default',
      ),
      covers: ThemeCoverSpec(
        rotateAlbum:
            config['rotateCoverAlbum'] == true || coverAlbumBytes.length > 1,
      ),
      containers: containersSpec,
    );

    final ignored = _collectMd3IgnoredCategories(
      root,
      config,
      resources,
      entries,
    );
    final unknownSummary = _extractUnknownSummary(config, _knownMd3Keys);

    final metadata = ThemeMetadata(
      author:
          _nonEmptyString(root['author']) ??
          _nonEmptyString(config['author']) ??
          '',
      version:
          _nonEmptyString(root['version']) ??
          _nonEmptyString(config['version']) ??
          '',
      description:
          _nonEmptyString(root['description']) ??
          _nonEmptyString(config['description']) ??
          '',
    );
    final seedSpec = lightSeed != null
        ? ThemeSeedSpec(
            enabled: true,
            seedColor: lightSeed,
            paletteStyle: ThemeSeedSpec.paletteStyles.contains(paletteStyle)
                ? paletteStyle
                : 'tonalSpot',
            contrastLevel: contrastLevel,
            pureBlack: pureBlack,
          )
        : null;

    return LegadoThemeImportDraft(
      name: name,
      sourceFormat: sourceFormat,
      baseStyle: fallbackBaseStyle,
      light: light,
      dark: dark,
      radius: radius,
      presentation: presentation,
      ignoredCategories: ignored,
      metadataExtension: {
        'sourceFormat': sourceFormat,
        'paletteStyle': paletteStyle,
        'pureBlack': pureBlack,
        if (unknownSummary.isNotEmpty) 'unknownKeys': unknownSummary,
      },
      metadata: metadata,
      seed: seedSpec,
      dayBackgroundBytes: dayBgBytes,
      nightBackgroundBytes: nightBgBytes,
      defaultCoverBytes: defaultCoverBytes,
      coverAlbumBytes: coverAlbumBytes,
      containerBackgroundBytes: containerBgBytes,
      navIconBytes: navIconBytes,
      fontBytes: fontBytes,
    );
  }

  // ---------------------------------------------------------------------------
  // 3. rimvoid/legado single-side theme package (theme.json)
  // ---------------------------------------------------------------------------
  static LegadoThemeImportDraft _parseRimvoidTheme(
    String manifestPath,
    Map<String, dynamic> root,
    Map<String, ArchiveFile> entries,
    AppThemeStyle fallbackBaseStyle,
  ) {
    final basePrefix = _parentPrefix(manifestPath);
    final config = root['config'] is Map<String, dynamic>
        ? root['config'] as Map<String, dynamic>
        : root;
    final isNight =
        root['isNightTheme'] == true || config['isNightTheme'] == true;
    final name =
        _nonEmptyString(root['name']) ??
        _nonEmptyString(config['themeName']) ??
        'Legado 主题';

    final defaultLight = ThemeColors.fromTheme(
      AppTheme.createTheme(Brightness.light, style: fallbackBaseStyle),
    );
    final defaultDark = ThemeColors.fromTheme(
      AppTheme.createTheme(Brightness.dark, style: fallbackBaseStyle),
    );
    final baseSide = isNight ? defaultDark : defaultLight;

    final mappedSide = ThemeColors(
      accent:
          _parseHexColor(config['accentColor']) ??
          _parseHexColor(config['primaryColor']) ??
          baseSide.accent,
      background:
          _parseHexColor(config['backgroundColor']) ?? baseSide.background,
      card:
          _parseHexColor(config['cardColor']) ??
          _parseHexColor(config['bottomBackground']) ??
          baseSide.card,
      text:
          _parseHexColor(config['uiFontColor']) ??
          _parseHexColor(config['titleFontColor']) ??
          baseSide.text,
      muted: _parseHexColor(config['mutedColor']) ?? baseSide.muted,
    );

    final bgPath = _nonEmptyString(config['backgroundImgPath']);
    final bgBytes = _resolveImageBytes(entries, basePrefix, bgPath);
    final blur = (_parseDouble(config['backgroundImgBlur']) ?? 0.0).clamp(
      0.0,
      24.0,
    );

    final cornerScale = _parseDouble(config['uiCornerScale']);
    final baseRadius = AppStyleTokens.forStyle(fallbackBaseStyle).panelRadius;
    final radius = cornerScale != null
        ? (baseRadius * cornerScale).clamp(0.0, 32.0)
        : baseRadius;

    final dockFloating = config['transparentNavBar'] == true;
    final presentation = ThemePresentation(
      dayBackground: isNight
          ? const ThemeBackgroundSpec()
          : ThemeBackgroundSpec(blur: blur),
      nightBackground: isNight
          ? ThemeBackgroundSpec(blur: blur)
          : const ThemeBackgroundSpec(),
      dock: ThemeDockSpec(floating: dockFloating),
    );

    final ignored = <String>[];
    if (_nonEmptyString(config['bookInfoBackgroundImgPath']) != null ||
        _nonEmptyString(config['panelBackgroundImgPath']) != null) {
      ignored.add('容器独立背景');
    }
    if (_parseDouble(config['cardBackgroundBlur']) != null ||
        config['cardShadow'] != null ||
        _nonEmptyString(config['panelBorderColor']) != null ||
        config['uiLayoutAlpha'] != null ||
        config['dialogAlpha'] != null) {
      ignored.add('抽屉与毛玻璃参数');
    }
    if (_nonEmptyString(config['uiFontPath']) != null ||
        _nonEmptyString(config['titleFontPath']) != null ||
        _hasFontEntry(entries)) {
      ignored.add('自定义字体文件');
    }

    final unknownSummary = _extractUnknownSummary(config, _knownRimvoidKeys);

    return LegadoThemeImportDraft(
      name: name,
      sourceFormat: 'rimvoid-legado-v1',
      baseStyle: fallbackBaseStyle,
      light: isNight ? defaultLight : mappedSide,
      dark: isNight ? mappedSide : defaultDark,
      radius: radius,
      presentation: presentation,
      ignoredCategories: ignored,
      metadataExtension: {
        'sourceFormat': 'rimvoid-legado-v1',
        'isNightTheme': isNight,
        if (unknownSummary.isNotEmpty) 'unknownKeys': unknownSummary,
      },
      dayBackgroundBytes: isNight ? null : bgBytes,
      nightBackgroundBytes: isNight ? bgBytes : null,
    );
  }

  /// Encodes a [ThemePackage] into a legado_NG PORTABLE_V1 (`manifest.json`)
  /// ZIP archive that can be imported by legado_NG and losslessly re-imported
  /// by [parseZip].
  static Uint8List encodePortableZip(
    ThemePackage package, {
    Uint8List? dayBackgroundBytes,
    Uint8List? nightBackgroundBytes,
    Uint8List? defaultCoverBytes,
    List<Uint8List> coverAlbumBytes = const [],
    Map<String, Uint8List> containerBackgroundBytes = const {},
    Map<String, Uint8List> navIconBytes = const {},
    Uint8List? fontBytes,
  }) {
    final seed = package.seed;
    final meta = package.metadata;
    final presentation = package.presentation(Brightness.light);
    final resources = <String, String>{};
    if (dayBackgroundBytes != null && dayBackgroundBytes.isNotEmpty) {
      resources['bgImageLight'] = 'resources/bg_light.png';
    }
    if (nightBackgroundBytes != null && nightBackgroundBytes.isNotEmpty) {
      resources['bgImageDark'] = 'resources/bg_dark.png';
    }
    if (defaultCoverBytes != null && defaultCoverBytes.isNotEmpty) {
      resources['coverDefaultImage'] = 'resources/cover_default.png';
    }
    final coverAlbums = <String>[];
    for (var i = 0; i < coverAlbumBytes.length; i++) {
      if (coverAlbumBytes[i].isEmpty) continue;
      coverAlbums.add('resources/cover_album_$i.png');
    }
    const containerResourceKeys = <String, String>{
      'detail': 'containerDetail',
      'panel': 'containerPanel',
      'search': 'containerSearch',
      'drawer': 'containerDrawer',
    };
    for (final entry in containerBackgroundBytes.entries) {
      final resKey = containerResourceKeys[entry.key];
      if (resKey != null && entry.value.isNotEmpty) {
        resources[resKey] = 'resources/container_${entry.key}.png';
      }
    }
    const navResourceKeys = <String, String>{
      'home': 'navIconHome',
      'drama': 'navIconDrama',
      'shelf': 'navIconShelf',
      'profile': 'navIconProfile',
    };
    for (final entry in navIconBytes.entries) {
      final resKey = navResourceKeys[entry.key];
      if (resKey != null && entry.value.isNotEmpty) {
        resources[resKey] = 'resources/nav_${entry.key}.png';
      }
    }
    if (fontBytes != null && fontBytes.isNotEmpty) {
      resources['appFontPath'] = 'resources/theme_font.ttf';
    }
    final detailContainer = presentation.containers.detail;
    final manifest = <String, dynamic>{
      'formatVersion': 1,
      'name': package.name,
      if (meta.author.isNotEmpty) 'author': meta.author,
      if (meta.version.isNotEmpty) 'version': meta.version,
      if (meta.description.isNotEmpty) 'description': meta.description,
      if (coverAlbums.isNotEmpty) 'coverAlbums': coverAlbums,
      'config': <String, dynamic>{
        'themeName': package.name,
        'paletteStyle': seed.paletteStyle,
        'customContrast': seed.contrastLevel,
        'isPureBlack': seed.pureBlack,
        if (seed.enabled && seed.seedColor != null) ...{
          'cPrimary': seed.seedColor!.toARGB32(),
          'cNPrimary': seed.seedColor!.toARGB32(),
        },
        'themeColor': package.light.accent.toARGB32(),
        'themeColorNight': package.dark.accent.toARGB32(),
        'themeBackgroundColor': package.light.background.toARGB32(),
        'themeBackgroundColorNight': package.dark.background.toARGB32(),
        'labelContainerColor': package.light.card.toARGB32(),
        'labelContainerColorNight': package.dark.card.toARGB32(),
        'primaryTextColor': package.light.text.toARGB32(),
        'primaryTextColorNight': package.dark.text.toARGB32(),
        'secondaryTextColor': package.light.muted.toARGB32(),
        'secondaryTextColorNight': package.dark.muted.toARGB32(),
        'overrideBaseCardCornerRadius': true,
        'baseCardCornerRadius': package.radius,
        'bgImageLightBlur': presentation.dayBackground.blur,
        'bgImageDarkBlur': presentation.nightBackground.blur,
        'bottomBarOpacity': (presentation.dock.opacity * 100).round(),
        'transparentNavBar': presentation.dock.floating,
        if (presentation.covers.rotateAlbum) 'rotateCoverAlbum': true,
        if (presentation.navigation.launcherIcon != 'default')
          'launcherIcon': presentation.navigation.launcherIcon,
        if (detailContainer.glassBlur > 0) ...{
          'enableBlur': true,
          'containerGlassBlur': detailContainer.glassBlur,
        },
        if (detailContainer.opacity < 0.99)
          'containerOpacity': detailContainer.opacity,
      },
      if (resources.isNotEmpty) 'resources': resources,
    };

    final archive = Archive();
    final manifestBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
    archive.addFile(
      ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
    );
    if (dayBackgroundBytes != null && dayBackgroundBytes.isNotEmpty) {
      archive.addFile(
        ArchiveFile(
          'resources/bg_light.png',
          dayBackgroundBytes.length,
          dayBackgroundBytes,
        ),
      );
    }
    if (nightBackgroundBytes != null && nightBackgroundBytes.isNotEmpty) {
      archive.addFile(
        ArchiveFile(
          'resources/bg_dark.png',
          nightBackgroundBytes.length,
          nightBackgroundBytes,
        ),
      );
    }
    if (defaultCoverBytes != null && defaultCoverBytes.isNotEmpty) {
      archive.addFile(
        ArchiveFile(
          'resources/cover_default.png',
          defaultCoverBytes.length,
          defaultCoverBytes,
        ),
      );
    }
    for (var i = 0; i < coverAlbumBytes.length; i++) {
      final bytes = coverAlbumBytes[i];
      if (bytes.isEmpty) continue;
      archive.addFile(
        ArchiveFile('resources/cover_album_$i.png', bytes.length, bytes),
      );
    }
    for (final entry in containerBackgroundBytes.entries) {
      if (entry.value.isEmpty) continue;
      archive.addFile(
        ArchiveFile(
          'resources/container_${entry.key}.png',
          entry.value.length,
          entry.value,
        ),
      );
    }
    for (final entry in navIconBytes.entries) {
      if (entry.value.isEmpty) continue;
      archive.addFile(
        ArchiveFile(
          'resources/nav_${entry.key}.png',
          entry.value.length,
          entry.value,
        ),
      );
    }
    if (fontBytes != null && fontBytes.isNotEmpty) {
      archive.addFile(
        ArchiveFile('resources/theme_font.ttf', fontBytes.length, fontBytes),
      );
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static DynamicSchemeVariant _mapDynamicSchemeVariant(String raw) =>
      ThemeSeedSpec.dynamicSchemeVariant(raw);

  static double _mapContrastLevel(Object? raw) {
    if (raw is num && raw.isFinite) return raw.toDouble().clamp(-1.0, 1.0);
    if (raw is String) {
      final parsed = double.tryParse(raw.trim());
      if (parsed != null && parsed.isFinite) return parsed.clamp(-1.0, 1.0);
      switch (raw.trim().toLowerCase()) {
        case 'reduced':
        case 'low':
          return -1.0;
        case 'medium':
          return 0.5;
        case 'high':
          return 1.0;
        default:
          return 0.0;
      }
    }
    return 0.0;
  }

  /// Zero or null means "fall back to seed-generated color", never transparent black.
  static Color? _parseColorInt(Object? raw) {
    if (raw is int) {
      if (raw == 0) return null;
      final argb = raw & 0xFFFFFFFF;
      return Color((argb & 0xFF000000) == 0 ? (0xFF000000 | argb) : argb);
    }
    if (raw is String) return _parseHexColor(raw);
    return null;
  }

  static Color? _parseHexColor(Object? raw) {
    if (raw is! String) return null;
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 6 && RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(clean)) {
      return Color(0xFF000000 | int.parse(clean, radix: 16));
    }
    if (clean.length == 8 && RegExp(r'^[0-9a-fA-F]{8}$').hasMatch(clean)) {
      final value = int.parse(clean, radix: 16);
      return value == 0 ? null : Color(value);
    }
    return null;
  }

  static double? _parseDouble(Object? raw) =>
      raw is num && raw.isFinite ? raw.toDouble() : null;

  static String? _nonEmptyString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String? _firstFontEntry(Map<String, ArchiveFile> entries) {
    for (final key in entries.keys) {
      final lower = key.toLowerCase();
      if (lower.endsWith('.ttf') || lower.endsWith('.otf')) {
        return key;
      }
    }
    return null;
  }

  static bool _hasFontEntry(Map<String, ArchiveFile> entries) =>
      entries.keys.any((k) {
        final lower = k.toLowerCase();
        return lower.endsWith('.ttf') ||
            lower.endsWith('.otf') ||
            lower.endsWith('.woff') ||
            lower.endsWith('.woff2');
      });

  static List<String> _collectMd3IgnoredCategories(
    Map<String, dynamic> root,
    Map<String, dynamic> config,
    Map<String, String> resources,
    Map<String, ArchiveFile> entries,
  ) {
    final ignored = <String>[];
    final engine = _nonEmptyString(config['composeEngine'])?.toLowerCase();
    if ((engine != null && engine != 'material') ||
        config.keys.any(
          (k) =>
              k.toLowerCase().contains('shader') ||
              k.toLowerCase().contains('script'),
        )) {
      ignored.add('特效脚本与专有渲染器');
    }
    return ignored;
  }

  static List<String> _extractUnknownSummary(
    Map<String, dynamic> config,
    Set<String> knownKeys,
  ) {
    final unknown = <String>[];
    for (final key in config.keys) {
      if (!knownKeys.contains(key)) {
        unknown.add(key);
        if (unknown.length >= 24) break;
      }
    }
    return unknown;
  }

  static const _knownMd3Keys = <String>{
    'themeName',
    'appTheme',
    'themeMode',
    'isPureBlack',
    'paletteStyle',
    'customMode',
    'customContrast',
    'cPrimary',
    'cNPrimary',
    'themeColor',
    'themeColorNight',
    'themeBackgroundColor',
    'themeBackgroundColorNight',
    'labelContainerColor',
    'labelContainerColorNight',
    'bookshelfCardColor',
    'bookshelfCardColorDark',
    'primaryTextColor',
    'primaryTextColorNight',
    'secondaryTextColor',
    'secondaryTextColorNight',
    'overrideBaseCardCornerRadius',
    'baseCardCornerRadius',
    'bgImageLight',
    'bgImageDark',
    'bgImageLightBlur',
    'bgImageDarkBlur',
    'backgroundImgBlur',
    'bottomBarOpacity',
    'transparentNavBar',
  };

  static const _knownRimvoidKeys = <String>{
    'themeName',
    'isNightTheme',
    'primaryColor',
    'accentColor',
    'backgroundColor',
    'bottomBackground',
    'cardColor',
    'mutedColor',
    'uiFontColor',
    'titleFontColor',
    'transparentNavBar',
    'backgroundImgPath',
    'backgroundImgBlur',
    'uiCornerScale',
  };
}
