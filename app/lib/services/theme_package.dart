import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';

import 'app_style_tokens.dart';
import 'app_theme_style.dart';

/// Versioned, device-local theme data. Layout tokens come from [baseStyle].
/// Future capabilities belong in [extensions], never in executable code.
@immutable
class ThemeContrastIssue {
  const ThemeContrastIssue({
    required this.brightness,
    required this.surfaceLabel,
    required this.textLabel,
    required this.ratio,
  });

  final Brightness brightness;
  final String surfaceLabel;
  final String textLabel;
  final double ratio;

  String get brightnessLabel => brightness == Brightness.light ? '白天' : '夜间';

  String get description =>
      '$brightnessLabel · $surfaceLabel与$textLabel ${ratio.toStringAsFixed(2)}:1';
}

class ThemePackage {
  const ThemePackage({
    required this.id,
    required this.name,
    required this.baseStyle,
    required this.light,
    required this.dark,
    required this.radius,
    this.extensions = const {},
  });

  static const schemaVersion = 1;
  final String id;
  final String name;
  final AppThemeStyle baseStyle;
  final ThemeColors light;
  final ThemeColors dark;
  final double radius;

  /// Namespaces reserved for later phases: background, navigation, typography,
  /// covers and effects. Unknown JSON data survives editing and saving.
  final Map<String, dynamic> extensions;

  ThemeColors colors(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  ThemePackage copyWith({
    String? name,
    ThemeColors? light,
    ThemeColors? dark,
    double? radius,
    Map<String, dynamic>? extensions,
  }) => ThemePackage(
    id: id,
    name: name ?? this.name,
    baseStyle: baseStyle,
    light: light ?? this.light,
    dark: dark ?? this.dark,
    radius: radius ?? this.radius,
    extensions: extensions ?? this.extensions,
  );

  Map<String, dynamic> toJson() => {
    'version': schemaVersion,
    'id': id,
    'name': name,
    'baseStyle': baseStyle.name,
    'tokens': {
      'light': light.toJson(),
      'dark': dark.toJson(),
      'radius': radius,
    },
    'extensions': extensions,
  };

  static ThemePackage? fromJson(Object? raw) {
    if (raw is! Map || raw['version'] != schemaVersion) return null;
    final id = raw['id'];
    final name = raw['name'];
    final base = raw['baseStyle'];
    final tokens = raw['tokens'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 40 ||
        tokens is! Map ||
        !AppThemeStyle.values.any((style) => style.name == base)) {
      return null;
    }
    final light = ThemeColors.fromJson(tokens['light']);
    final dark = ThemeColors.fromJson(tokens['dark']);
    final radius = tokens['radius'];
    if (light == null ||
        dark == null ||
        radius is! num ||
        !radius.isFinite ||
        radius < 0 ||
        radius > 32) {
      return null;
    }
    return ThemePackage(
      id: id,
      name: name.trim(),
      baseStyle: AppThemeStyle.fromStorage(base),
      light: light,
      dark: dark,
      radius: radius.toDouble(),
      extensions: raw['extensions'] is Map
          ? Map<String, dynamic>.from(raw['extensions'] as Map)
          : const {},
    );
  }

  List<ThemeContrastIssue> get contrastIssues => [
    for (final entry in [(Brightness.light, light), (Brightness.dark, dark)])
      for (final surface in [
        ('背景', entry.$2.background),
        ('卡片', entry.$2.card),
      ])
        for (final text in [('正文', entry.$2.text), ('次要文字', entry.$2.muted)])
          if (ThemeColors.contrast(surface.$2, text.$2) < 4.5)
            ThemeContrastIssue(
              brightness: entry.$1,
              surfaceLabel: surface.$1,
              textLabel: text.$1,
              ratio: ThemeColors.contrast(surface.$2, text.$2),
            ),
  ];

  List<String> get contrastWarnings => [
    for (final issue in contrastIssues) issue.description,
  ];

  /// Phase two and three presentation options.  They intentionally remain
  /// namespaced in the versioned package so older builds can preserve them.
  ThemePresentation presentation(Brightness brightness) =>
      ThemePresentation.fromJson(extensions, brightness: brightness);

  ThemeSeedSpec get seed => ThemeSeedSpec.fromJson(extensions['seed']);

  ThemeMetadata get metadata => ThemeMetadata.fromJson(extensions['metadata']);

  ThemePackage withSeed(ThemeSeedSpec spec) =>
      copyWith(extensions: {...extensions, 'seed': spec.toJson()});

  ThemePackage withMetadata(ThemeMetadata meta) =>
      copyWith(extensions: {...extensions, 'metadata': meta.toJson()});
}

@immutable
class ThemeMetadata {
  const ThemeMetadata({
    this.author = '',
    this.version = '',
    this.description = '',
  });

  final String author;
  final String version;
  final String description;

  bool get isEmpty =>
      author.trim().isEmpty &&
      version.trim().isEmpty &&
      description.trim().isEmpty;

  ThemeMetadata copyWith({
    String? author,
    String? version,
    String? description,
  }) => ThemeMetadata(
    author: author ?? this.author,
    version: version ?? this.version,
    description: description ?? this.description,
  );

  Map<String, dynamic> toJson() => {
    'author': author.trim(),
    'version': version.trim(),
    'description': description.trim(),
  };

  factory ThemeMetadata.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeMetadata();
    String read(String key, int maxLength) {
      final value = raw[key];
      if (value is! String) return '';
      final trimmed = value.trim();
      return trimmed.length <= maxLength
          ? trimmed
          : trimmed.substring(0, maxLength);
    }

    return ThemeMetadata(
      author: read('author', 40),
      version: read('version', 24),
      description: read('description', 200),
    );
  }
}

@immutable
class ThemeSeedSpec {
  const ThemeSeedSpec({
    this.enabled = false,
    this.seedColor,
    this.paletteStyle = 'tonalSpot',
    this.contrastLevel = 0.0,
    this.pureBlack = false,
  });

  static const paletteStyles = <String>[
    'tonalSpot',
    'fidelity',
    'vibrant',
    'expressive',
    'neutral',
    'monochrome',
    'content',
    'rainbow',
    'fruitSalad',
  ];

  final bool enabled;
  final Color? seedColor;
  final String paletteStyle;
  final double contrastLevel;
  final bool pureBlack;

  DynamicSchemeVariant get variant => dynamicSchemeVariant(paletteStyle);

  static DynamicSchemeVariant dynamicSchemeVariant(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'fidelity':
        return DynamicSchemeVariant.fidelity;
      case 'monochrome':
        return DynamicSchemeVariant.monochrome;
      case 'neutral':
        return DynamicSchemeVariant.neutral;
      case 'vibrant':
        return DynamicSchemeVariant.vibrant;
      case 'expressive':
        return DynamicSchemeVariant.expressive;
      case 'content':
        return DynamicSchemeVariant.content;
      case 'rainbow':
        return DynamicSchemeVariant.rainbow;
      case 'fruitsalad':
      case 'fruit_salad':
        return DynamicSchemeVariant.fruitSalad;
      default:
        return DynamicSchemeVariant.tonalSpot;
    }
  }

  static String paletteStyleLabel(String style) {
    switch (style) {
      case 'fidelity':
        return '忠实';
      case 'vibrant':
        return '鲜明';
      case 'expressive':
        return '表现';
      case 'neutral':
        return '中性';
      case 'monochrome':
        return '单色';
      case 'content':
        return '内容';
      case 'rainbow':
        return '彩虹';
      case 'fruitSalad':
        return '果盘';
      default:
        return '柔和';
    }
  }

  ThemeSeedSpec copyWith({
    bool? enabled,
    Color? seedColor,
    String? paletteStyle,
    double? contrastLevel,
    bool? pureBlack,
  }) => ThemeSeedSpec(
    enabled: enabled ?? this.enabled,
    seedColor: seedColor ?? this.seedColor,
    paletteStyle: paletteStyle ?? this.paletteStyle,
    contrastLevel: (contrastLevel ?? this.contrastLevel).clamp(-1.0, 1.0),
    pureBlack: pureBlack ?? this.pureBlack,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    if (seedColor != null) 'seedColor': seedColor!.toARGB32(),
    'paletteStyle': paletteStyles.contains(paletteStyle)
        ? paletteStyle
        : 'tonalSpot',
    'contrastLevel': contrastLevel.clamp(-1.0, 1.0),
    'pureBlack': pureBlack,
  };

  factory ThemeSeedSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeSeedSpec();
    final rawSeed = raw['seedColor'];
    final seedColor =
        rawSeed is int && rawSeed >= 0xff000000 && rawSeed <= 0xffffffff
        ? Color(rawSeed)
        : null;
    final style = raw['paletteStyle'];
    final contrast = raw['contrastLevel'];
    return ThemeSeedSpec(
      enabled: raw['enabled'] == true && seedColor != null,
      seedColor: seedColor,
      paletteStyle: style is String && paletteStyles.contains(style)
          ? style
          : 'tonalSpot',
      contrastLevel: contrast is num && contrast.isFinite
          ? contrast.toDouble().clamp(-1.0, 1.0)
          : 0.0,
      pureBlack: raw['pureBlack'] == true,
    );
  }
}

/// Optional theme capabilities.  Keeping these as small value objects makes
/// the package forward compatible: unknown extension keys are retained by the
/// store and can be consumed by a later editor without migration code.
@immutable
class ThemeBackgroundSpec {
  const ThemeBackgroundSpec({this.path, this.blur = 0, this.dim = .16});
  final String? path;
  final double blur;
  final double dim;

  Map<String, dynamic> toJson() => {
    'path': path,
    'blur': blur.clamp(0, 24),
    'dim': dim.clamp(0, .85),
  };

  factory ThemeBackgroundSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeBackgroundSpec();
    final path = raw['path'];
    final blur = raw['blur'];
    final dim = raw['dim'];
    return ThemeBackgroundSpec(
      path: path is String && path.isNotEmpty ? path : null,
      blur: blur is num && blur.isFinite ? blur.toDouble().clamp(0, 24) : 0,
      dim: dim is num && dim.isFinite ? dim.toDouble().clamp(0, .85) : .16,
    );
  }
}

@immutable
class ThemeDockSpec {
  const ThemeDockSpec({
    this.floating = true,
    this.opacity = 1,
    this.position = 'center',
    this.bottomInset = 0,
  });
  final bool floating;
  final double opacity;
  final String position;
  final double bottomInset;

  Map<String, dynamic> toJson() => {
    'floating': floating,
    'opacity': opacity.clamp(.25, 1),
    'position': position,
    'bottomInset': bottomInset.clamp(0, 40),
  };

  factory ThemeDockSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeDockSpec();
    final position = raw['position'];
    return ThemeDockSpec(
      floating: raw['floating'] is bool ? raw['floating'] as bool : true,
      opacity: raw['opacity'] is num && (raw['opacity'] as num).isFinite
          ? (raw['opacity'] as num).toDouble().clamp(.25, 1)
          : 1,
      position: position == 'left' || position == 'right'
          ? position as String
          : 'center',
      bottomInset:
          raw['bottomInset'] is num && (raw['bottomInset'] as num).isFinite
          ? (raw['bottomInset'] as num).toDouble().clamp(0, 40)
          : 0,
    );
  }
}

@immutable
class ThemeNavigationSpec {
  const ThemeNavigationSpec({
    this.iconSet = 'outline',
    this.customIcons = const {},
    this.launcherIcon = 'default',
  });
  static const iconSets = ['outline', 'filled', 'rounded'];
  static const iconSlots = ['home', 'drama', 'shelf', 'profile'];
  static const launcherIcons = ['default', 'archive', 'study', 'minimal'];
  final String iconSet;
  final Map<String, String> customIcons;
  final String launcherIcon;

  ThemeNavigationSpec copyWith({
    String? iconSet,
    Map<String, String>? customIcons,
    String? launcherIcon,
  }) => ThemeNavigationSpec(
    iconSet: iconSet ?? this.iconSet,
    customIcons: customIcons ?? this.customIcons,
    launcherIcon: launcherIcon ?? this.launcherIcon,
  );

  Map<String, dynamic> toJson() => {
    'iconSet': iconSet,
    if (customIcons.isNotEmpty) 'customIcons': customIcons,
    if (launcherIcon != 'default') 'launcherIcon': launcherIcon,
  };

  factory ThemeNavigationSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeNavigationSpec();
    final rawIcons = raw['customIcons'];
    final customIcons = <String, String>{};
    if (rawIcons is Map) {
      for (final slot in iconSlots) {
        final v = rawIcons[slot];
        if (v is String && v.isNotEmpty) customIcons[slot] = v;
      }
    }
    return ThemeNavigationSpec(
      iconSet: iconSets.contains(raw['iconSet'])
          ? raw['iconSet'] as String
          : 'outline',
      customIcons: customIcons,
      launcherIcon: launcherIcons.contains(raw['launcherIcon'])
          ? raw['launcherIcon'] as String
          : 'default',
    );
  }
}

@immutable
class ThemeTypographySpec {
  const ThemeTypographySpec({
    this.fontFamily = 'system',
    this.customFontPath,
    this.customFontFamily,
  });
  static const fontFamilies = ['system', 'serif', 'Home Serif', 'monospace'];
  final String fontFamily;
  final String? customFontPath;
  final String? customFontFamily;

  String? get resolvedFontFamily {
    if (customFontFamily != null && customFontFamily!.isNotEmpty) {
      return customFontFamily;
    }
    return fontFamily == 'system' ? null : fontFamily;
  }

  ThemeTypographySpec copyWith({
    String? fontFamily,
    String? customFontPath,
    String? customFontFamily,
    bool clearCustomFont = false,
  }) => ThemeTypographySpec(
    fontFamily: fontFamily ?? this.fontFamily,
    customFontPath: clearCustomFont
        ? null
        : (customFontPath ?? this.customFontPath),
    customFontFamily: clearCustomFont
        ? null
        : (customFontFamily ?? this.customFontFamily),
  );

  ThemeData apply(ThemeData base) {
    final family = resolvedFontFamily;
    if (family == null) return base;
    TextStyle? withFont(TextStyle? style) =>
        style?.copyWith(fontFamily: family);
    return base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: family),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: family),
      appBarTheme: base.appBarTheme.copyWith(
        titleTextStyle: withFont(base.appBarTheme.titleTextStyle),
        toolbarTextStyle: withFont(base.appBarTheme.toolbarTextStyle),
      ),
      dialogTheme: base.dialogTheme.copyWith(
        titleTextStyle: withFont(base.dialogTheme.titleTextStyle),
        contentTextStyle: withFont(base.dialogTheme.contentTextStyle),
      ),
      listTileTheme: base.listTileTheme.copyWith(
        titleTextStyle: withFont(base.listTileTheme.titleTextStyle),
        subtitleTextStyle: withFont(base.listTileTheme.subtitleTextStyle),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'fontFamily': fontFamily,
    if (customFontPath != null && customFontPath!.isNotEmpty)
      'customFontPath': customFontPath,
    if (customFontFamily != null && customFontFamily!.isNotEmpty)
      'customFontFamily': customFontFamily,
  };

  factory ThemeTypographySpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeTypographySpec();
    final path = raw['customFontPath'];
    final customFamily = raw['customFontFamily'];
    return ThemeTypographySpec(
      fontFamily: fontFamilies.contains(raw['fontFamily'])
          ? raw['fontFamily'] as String
          : 'system',
      customFontPath: path is String && path.isNotEmpty ? path : null,
      customFontFamily: customFamily is String && customFamily.isNotEmpty
          ? customFamily
          : null,
    );
  }
}

@immutable
class ThemeCoverSpec {
  const ThemeCoverSpec({
    this.shape = 'rounded',
    this.overlay = false,
    this.defaultCoverPath,
    this.albumPaths = const [],
    this.rotateAlbum = false,
  });
  static const shapes = ['rounded', 'square', 'oval'];
  static const maxAlbumImages = 12;
  final String shape;
  final bool overlay;
  final String? defaultCoverPath;
  final List<String> albumPaths;
  final bool rotateAlbum;

  /// Picks a deterministic cover path from [albumPaths] when rotation is
  /// enabled, falling back to [defaultCoverPath].
  String? resolveCoverPath([String? seedKey]) {
    if (rotateAlbum && albumPaths.isNotEmpty) {
      final hash = (seedKey ?? '').codeUnits.fold<int>(
        0,
        (acc, c) => (acc * 31 + c) & 0x7fffffff,
      );
      return albumPaths[hash % albumPaths.length];
    }
    if (defaultCoverPath != null && defaultCoverPath!.isNotEmpty) {
      return defaultCoverPath;
    }
    if (albumPaths.isNotEmpty) return albumPaths.first;
    return null;
  }

  ThemeCoverSpec copyWith({
    String? shape,
    bool? overlay,
    String? defaultCoverPath,
    bool clearDefaultCover = false,
    List<String>? albumPaths,
    bool? rotateAlbum,
  }) => ThemeCoverSpec(
    shape: shape ?? this.shape,
    overlay: overlay ?? this.overlay,
    defaultCoverPath: clearDefaultCover
        ? null
        : (defaultCoverPath ?? this.defaultCoverPath),
    albumPaths: albumPaths ?? this.albumPaths,
    rotateAlbum: rotateAlbum ?? this.rotateAlbum,
  );

  Map<String, dynamic> toJson() => {
    'shape': shape,
    'overlay': overlay,
    if (defaultCoverPath != null && defaultCoverPath!.isNotEmpty)
      'defaultCoverPath': defaultCoverPath,
    if (albumPaths.isNotEmpty) 'albumPaths': albumPaths,
    if (rotateAlbum) 'rotateAlbum': rotateAlbum,
  };

  factory ThemeCoverSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeCoverSpec();
    final def = raw['defaultCoverPath'];
    final rawAlbums = raw['albumPaths'];
    final albums = <String>[
      if (rawAlbums is List)
        for (final item in rawAlbums)
          if (item is String && item.isNotEmpty) item,
    ];
    return ThemeCoverSpec(
      shape: shapes.contains(raw['shape']) ? raw['shape'] as String : 'rounded',
      overlay: raw['overlay'] is bool ? raw['overlay'] as bool : false,
      defaultCoverPath: def is String && def.isNotEmpty ? def : null,
      albumPaths: albums.length > maxAlbumImages
          ? albums.sublist(0, maxAlbumImages)
          : albums,
      rotateAlbum: raw['rotateAlbum'] == true,
    );
  }
}

@immutable
class ThemeContainerBackgroundSpec {
  const ThemeContainerBackgroundSpec({
    this.path,
    this.blur = 0,
    this.opacity = 1.0,
    this.glassBlur = 0,
  });

  final String? path;
  final double blur;
  final double opacity;
  final double glassBlur;

  bool get hasCustomization =>
      (path != null && path!.isNotEmpty) ||
      glassBlur > 0 ||
      blur > 0 ||
      opacity < 0.99;

  ThemeContainerBackgroundSpec copyWith({
    String? path,
    bool clearPath = false,
    double? blur,
    double? opacity,
    double? glassBlur,
  }) => ThemeContainerBackgroundSpec(
    path: clearPath ? null : (path ?? this.path),
    blur: (blur ?? this.blur).clamp(0, 24),
    opacity: (opacity ?? this.opacity).clamp(.25, 1),
    glassBlur: (glassBlur ?? this.glassBlur).clamp(0, 24),
  );

  Map<String, dynamic> toJson() => {
    if (path != null && path!.isNotEmpty) 'path': path,
    'blur': blur.clamp(0, 24),
    'opacity': opacity.clamp(.25, 1),
    'glassBlur': glassBlur.clamp(0, 24),
  };

  factory ThemeContainerBackgroundSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeContainerBackgroundSpec();
    final path = raw['path'];
    final resolvedPath = path is String && path.isNotEmpty ? path : null;
    final blur = raw['blur'];
    final opacity = raw['opacity'];
    final glassBlur = raw['glassBlur'];
    return ThemeContainerBackgroundSpec(
      path: resolvedPath,
      blur: blur is num && blur.isFinite ? blur.toDouble().clamp(0, 24) : 0,
      opacity: opacity is num && opacity.isFinite
          ? opacity.toDouble().clamp(.25, 1)
          : (resolvedPath != null ? 0.85 : 1.0),
      glassBlur: glassBlur is num && glassBlur.isFinite
          ? glassBlur.toDouble().clamp(0, 24)
          : 0,
    );
  }
}

@immutable
class ThemeContainersSpec {
  const ThemeContainersSpec({
    this.detail = const ThemeContainerBackgroundSpec(),
    this.panel = const ThemeContainerBackgroundSpec(),
    this.search = const ThemeContainerBackgroundSpec(),
    this.drawer = const ThemeContainerBackgroundSpec(),
  });

  static const slots = ['detail', 'panel', 'search', 'drawer'];
  final ThemeContainerBackgroundSpec detail;
  final ThemeContainerBackgroundSpec panel;
  final ThemeContainerBackgroundSpec search;
  final ThemeContainerBackgroundSpec drawer;

  ThemeContainerBackgroundSpec forSlot(String slot) => switch (slot) {
    'detail' => detail,
    'panel' => panel,
    'search' => search,
    'drawer' => drawer,
    _ => const ThemeContainerBackgroundSpec(),
  };

  ThemeContainersSpec withSlot(
    String slot,
    ThemeContainerBackgroundSpec spec,
  ) => switch (slot) {
    'detail' => copyWith(detail: spec),
    'panel' => copyWith(panel: spec),
    'search' => copyWith(search: spec),
    'drawer' => copyWith(drawer: spec),
    _ => this,
  };

  ThemeContainersSpec copyWith({
    ThemeContainerBackgroundSpec? detail,
    ThemeContainerBackgroundSpec? panel,
    ThemeContainerBackgroundSpec? search,
    ThemeContainerBackgroundSpec? drawer,
  }) => ThemeContainersSpec(
    detail: detail ?? this.detail,
    panel: panel ?? this.panel,
    search: search ?? this.search,
    drawer: drawer ?? this.drawer,
  );

  Map<String, dynamic> toJson() => {
    if (detail.hasCustomization) 'detail': detail.toJson(),
    if (panel.hasCustomization) 'panel': panel.toJson(),
    if (search.hasCustomization) 'search': search.toJson(),
    if (drawer.hasCustomization) 'drawer': drawer.toJson(),
  };

  factory ThemeContainersSpec.fromJson(Object? raw) {
    if (raw is! Map) return const ThemeContainersSpec();
    return ThemeContainersSpec(
      detail: ThemeContainerBackgroundSpec.fromJson(raw['detail']),
      panel: ThemeContainerBackgroundSpec.fromJson(raw['panel']),
      search: ThemeContainerBackgroundSpec.fromJson(raw['search']),
      drawer: ThemeContainerBackgroundSpec.fromJson(raw['drawer']),
    );
  }
}

@immutable
class ThemeEffectsSpec {
  const ThemeEffectsSpec({this.mode = 'none', this.gradient = false});
  static const modes = ['none', 'gradient', 'aurora'];
  final String mode;
  final bool gradient;
  String get resolvedMode => modes.contains(mode)
      ? mode
      : gradient
      ? 'gradient'
      : 'none';
  Map<String, dynamic> toJson() => {
    'mode': resolvedMode,
    'gradient': resolvedMode != 'none',
  };
  factory ThemeEffectsSpec.fromJson(Object? raw) {
    final map = raw is Map ? raw : const <String, dynamic>{};
    final mode = map['mode'];
    final legacyGradient = map['gradient'] == true;
    final resolved = modes.contains(mode)
        ? mode as String
        : legacyGradient
        ? 'gradient'
        : 'none';
    return ThemeEffectsSpec(
      mode: resolved,
      gradient: legacyGradient || resolved != 'none',
    );
  }
}

@immutable
class ThemePresentation extends ThemeExtension<ThemePresentation> {
  const ThemePresentation({
    this.dayBackground = const ThemeBackgroundSpec(),
    this.nightBackground = const ThemeBackgroundSpec(),
    this.dock = const ThemeDockSpec(),
    this.navigation = const ThemeNavigationSpec(),
    this.typography = const ThemeTypographySpec(),
    this.covers = const ThemeCoverSpec(),
    this.effects = const ThemeEffectsSpec(),
    this.containers = const ThemeContainersSpec(),
  });
  final ThemeBackgroundSpec dayBackground;
  final ThemeBackgroundSpec nightBackground;
  final ThemeDockSpec dock;
  final ThemeNavigationSpec navigation;
  final ThemeTypographySpec typography;
  final ThemeCoverSpec covers;
  final ThemeEffectsSpec effects;
  final ThemeContainersSpec containers;

  ThemeBackgroundSpec background(Brightness brightness) =>
      brightness == Brightness.dark ? nightBackground : dayBackground;

  /// All local file paths referenced by this presentation (backgrounds,
  /// covers, container backgrounds, custom nav icons, and custom font).
  Iterable<String> get allAssetPaths => <String>[
    if (dayBackground.path != null) dayBackground.path!,
    if (nightBackground.path != null) nightBackground.path!,
    if (covers.defaultCoverPath != null) covers.defaultCoverPath!,
    ...covers.albumPaths,
    for (final slot in ThemeContainersSpec.slots)
      if (containers.forSlot(slot).path != null) containers.forSlot(slot).path!,
    ...navigation.customIcons.values,
    if (typography.customFontPath != null) typography.customFontPath!,
  ];

  static ThemePresentation fromJson(
    Map<String, dynamic> raw, {
    Brightness brightness = Brightness.light,
  }) {
    final value = raw['presentation'];
    final map = value is Map
        ? Map<String, dynamic>.from(value)
        : const <String, dynamic>{};
    return ThemePresentation(
      dayBackground: ThemeBackgroundSpec.fromJson(map['dayBackground']),
      nightBackground: ThemeBackgroundSpec.fromJson(map['nightBackground']),
      dock: ThemeDockSpec.fromJson(map['dock']),
      navigation: ThemeNavigationSpec.fromJson(map['navigation']),
      typography: ThemeTypographySpec.fromJson(map['typography']),
      covers: ThemeCoverSpec.fromJson(map['covers']),
      effects: ThemeEffectsSpec.fromJson(map['effects']),
      containers: ThemeContainersSpec.fromJson(map['containers']),
    );
  }

  Map<String, dynamic> toJson() {
    final containersJson = containers.toJson();
    return {
      'dayBackground': dayBackground.toJson(),
      'nightBackground': nightBackground.toJson(),
      'dock': dock.toJson(),
      'navigation': navigation.toJson(),
      'typography': typography.toJson(),
      'covers': covers.toJson(),
      'effects': effects.toJson(),
      if (containersJson.isNotEmpty) 'containers': containersJson,
    };
  }

  /// Edits known fields without erasing future keys in nested namespaces.
  Map<String, dynamic> mergeExtensions(Map<String, dynamic> existing) {
    Map<String, dynamic> mergeSection(
      Map old,
      Map<String, dynamic> next,
      Set<String> managedKeys,
    ) {
      final result = <String, dynamic>{};
      for (final entry in old.entries) {
        if (entry.key is! String) continue;
        final key = entry.key as String;
        if (!managedKeys.contains(key)) result[key] = entry.value;
      }
      for (final entry in next.entries) {
        result[entry.key] = entry.value;
      }
      return result;
    }

    final result = <String, dynamic>{
      for (final entry in existing.entries) entry.key: entry.value,
    };
    final oldPresentation = existing['presentation'] is Map
        ? Map<String, dynamic>.from(existing['presentation'] as Map)
        : const <String, dynamic>{};
    final nextPresentation = toJson();
    final mergedPresentation = <String, dynamic>{};
    for (final entry in oldPresentation.entries) {
      if (!const {
        'dayBackground',
        'nightBackground',
        'dock',
        'navigation',
        'typography',
        'covers',
        'effects',
        'containers',
      }.contains(entry.key)) {
        mergedPresentation[entry.key] = entry.value;
      }
    }

    Map<String, dynamic> oldSub(String key) => oldPresentation[key] is Map
        ? Map<String, dynamic>.from(oldPresentation[key] as Map)
        : const <String, dynamic>{};

    mergedPresentation['dayBackground'] = mergeSection(
      oldSub('dayBackground'),
      dayBackground.toJson(),
      const {'path', 'blur', 'dim'},
    );
    mergedPresentation['nightBackground'] = mergeSection(
      oldSub('nightBackground'),
      nightBackground.toJson(),
      const {'path', 'blur', 'dim'},
    );
    mergedPresentation['dock'] = mergeSection(
      oldSub('dock'),
      dock.toJson(),
      const {'floating', 'opacity', 'position', 'bottomInset'},
    );
    mergedPresentation['navigation'] = mergeSection(
      oldSub('navigation'),
      navigation.toJson(),
      const {'iconSet', 'customIcons', 'launcherIcon'},
    );
    mergedPresentation['typography'] = mergeSection(
      oldSub('typography'),
      typography.toJson(),
      const {'fontFamily', 'customFontPath', 'customFontFamily'},
    );
    mergedPresentation['covers'] = mergeSection(
      oldSub('covers'),
      covers.toJson(),
      const {
        'shape',
        'overlay',
        'defaultCoverPath',
        'albumPaths',
        'rotateAlbum',
      },
    );
    mergedPresentation['effects'] = mergeSection(
      oldSub('effects'),
      effects.toJson(),
      const {'mode', 'gradient'},
    );

    final oldContainers = oldSub('containers');
    final nextContainers =
        nextPresentation['containers'] as Map<String, dynamic>? ??
        const <String, dynamic>{};
    final mergedContainers = <String, dynamic>{};
    for (final entry in oldContainers.entries) {
      if (!ThemeContainersSpec.slots.contains(entry.key)) {
        mergedContainers[entry.key] = entry.value;
      }
    }
    for (final slot in ThemeContainersSpec.slots) {
      final oldSlot = oldContainers[slot] is Map
          ? Map<String, dynamic>.from(oldContainers[slot] as Map)
          : const <String, dynamic>{};
      final nextSlot = nextContainers[slot] is Map<String, dynamic>
          ? nextContainers[slot] as Map<String, dynamic>
          : null;
      if (nextSlot != null) {
        mergedContainers[slot] = mergeSection(oldSlot, nextSlot, const {
          'path',
          'blur',
          'opacity',
          'glassBlur',
        });
      } else {
        final preserved = mergeSection(oldSlot, const {}, const {
          'path',
          'blur',
          'opacity',
          'glassBlur',
        });
        if (preserved.isNotEmpty) mergedContainers[slot] = preserved;
      }
    }
    if (mergedContainers.isNotEmpty) {
      mergedPresentation['containers'] = mergedContainers;
    }

    result['presentation'] = mergedPresentation;
    return result;
  }

  @override
  ThemePresentation copyWith({
    ThemeBackgroundSpec? dayBackground,
    ThemeBackgroundSpec? nightBackground,
    ThemeDockSpec? dock,
    ThemeNavigationSpec? navigation,
    ThemeTypographySpec? typography,
    ThemeCoverSpec? covers,
    ThemeEffectsSpec? effects,
    ThemeContainersSpec? containers,
  }) => ThemePresentation(
    dayBackground: dayBackground ?? this.dayBackground,
    nightBackground: nightBackground ?? this.nightBackground,
    dock: dock ?? this.dock,
    navigation: navigation ?? this.navigation,
    typography: typography ?? this.typography,
    covers: covers ?? this.covers,
    effects: effects ?? this.effects,
    containers: containers ?? this.containers,
  );

  @override
  ThemePresentation lerp(ThemePresentation? other, double t) =>
      other == null ? this : (t < .5 ? this : other);
}

@immutable
class ThemeColors extends ThemeExtension<ThemeColors> {
  const ThemeColors({
    required this.accent,
    required this.background,
    required this.card,
    required this.text,
    required this.muted,
    this.secondary,
    this.onSecondary,
    this.tertiary,
    this.onTertiary,
    this.primaryContainer,
    this.onPrimaryContainer,
    this.secondaryContainer,
    this.onSecondaryContainer,
    this.tertiaryContainer,
    this.onTertiaryContainer,
    this.surfaceContainerLowest,
    this.surfaceContainerLow,
    this.surfaceContainer,
    this.surfaceContainerHigh,
    this.surfaceContainerHighest,
    this.outline,
    this.outlineVariant,
  });

  final Color accent;
  final Color background;
  final Color card;
  final Color text;
  final Color muted;

  // Extended MD3 roles (optional for backward compatibility with 5-color themes).
  final Color? secondary;
  final Color? onSecondary;
  final Color? tertiary;
  final Color? onTertiary;
  final Color? primaryContainer;
  final Color? onPrimaryContainer;
  final Color? secondaryContainer;
  final Color? onSecondaryContainer;
  final Color? tertiaryContainer;
  final Color? onTertiaryContainer;
  final Color? surfaceContainerLowest;
  final Color? surfaceContainerLow;
  final Color? surfaceContainer;
  final Color? surfaceContainerHigh;
  final Color? surfaceContainerHighest;
  final Color? outline;
  final Color? outlineVariant;

  static ThemeColors? of(BuildContext context) =>
      Theme.of(context).extension<ThemeColors>();

  factory ThemeColors.fromTheme(ThemeData theme) {
    final scheme = theme.colorScheme;
    return ThemeColors(
      accent: scheme.primary,
      background: theme.scaffoldBackgroundColor,
      card: scheme.surface,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      secondary: scheme.secondary,
      onSecondary: scheme.onSecondary,
      tertiary: scheme.tertiary,
      onTertiary: scheme.onTertiary,
      primaryContainer: scheme.primaryContainer,
      onPrimaryContainer: scheme.onPrimaryContainer,
      secondaryContainer: scheme.secondaryContainer,
      onSecondaryContainer: scheme.onSecondaryContainer,
      tertiaryContainer: scheme.tertiaryContainer,
      onTertiaryContainer: scheme.onTertiaryContainer,
      surfaceContainerLowest: scheme.surfaceContainerLowest,
      surfaceContainerLow: scheme.surfaceContainerLow,
      surfaceContainer: scheme.surfaceContainer,
      surfaceContainerHigh: scheme.surfaceContainerHigh,
      surfaceContainerHighest: scheme.surfaceContainerHighest,
      outline: scheme.outline,
      outlineVariant: scheme.outlineVariant,
    );
  }

  factory ThemeColors.fromSeed({
    required Color seed,
    required Brightness brightness,
    DynamicSchemeVariant variant = DynamicSchemeVariant.tonalSpot,
    double contrastLevel = 0.0,
    bool pureBlack = false,
  }) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: variant,
      contrastLevel: contrastLevel.clamp(-1.0, 1.0),
    );
    final oled = pureBlack && brightness == Brightness.dark;
    return ThemeColors(
      accent: scheme.primary,
      background: oled ? const Color(0xff000000) : scheme.surface,
      card: oled ? const Color(0xff121212) : scheme.surfaceContainer,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      secondary: scheme.secondary,
      onSecondary: scheme.onSecondary,
      tertiary: scheme.tertiary,
      onTertiary: scheme.onTertiary,
      primaryContainer: scheme.primaryContainer,
      onPrimaryContainer: scheme.onPrimaryContainer,
      secondaryContainer: scheme.secondaryContainer,
      onSecondaryContainer: scheme.onSecondaryContainer,
      tertiaryContainer: scheme.tertiaryContainer,
      onTertiaryContainer: scheme.onTertiaryContainer,
      surfaceContainerLowest: oled
          ? const Color(0xff000000)
          : scheme.surfaceContainerLowest,
      surfaceContainerLow: oled
          ? const Color(0xff0c0c0e)
          : scheme.surfaceContainerLow,
      surfaceContainer: oled
          ? const Color(0xff121212)
          : scheme.surfaceContainer,
      surfaceContainerHigh: oled
          ? const Color(0xff1e1e24)
          : scheme.surfaceContainerHigh,
      surfaceContainerHighest: oled
          ? const Color(0xff282830)
          : scheme.surfaceContainerHighest,
      outline: scheme.outline,
      outlineVariant: oled ? const Color(0xff3a3a44) : scheme.outlineVariant,
    );
  }

  /// Applies a manual override to one or more of the 5 core colors while
  /// clearing only the dependent derived roles so nested surfaces stay
  /// harmonious and the manual value always takes priority.
  ThemeColors withManualOverride({
    Color? accent,
    Color? background,
    Color? card,
    Color? text,
    Color? muted,
  }) => ThemeColors(
    accent: accent ?? this.accent,
    background: background ?? this.background,
    card: card ?? this.card,
    text: text ?? this.text,
    muted: muted ?? this.muted,
    secondary: secondary,
    onSecondary: onSecondary,
    tertiary: tertiary,
    onTertiary: onTertiary,
    primaryContainer: accent != null || card != null ? null : primaryContainer,
    onPrimaryContainer: accent != null || text != null
        ? null
        : onPrimaryContainer,
    secondaryContainer: card != null ? null : secondaryContainer,
    onSecondaryContainer: text != null ? null : onSecondaryContainer,
    tertiaryContainer: card != null ? null : tertiaryContainer,
    onTertiaryContainer: text != null ? null : onTertiaryContainer,
    surfaceContainerLowest: background != null ? null : surfaceContainerLowest,
    surfaceContainerLow: background != null || card != null
        ? null
        : surfaceContainerLow,
    surfaceContainer: card != null ? null : surfaceContainer,
    surfaceContainerHigh: card != null || text != null
        ? null
        : surfaceContainerHigh,
    surfaceContainerHighest: card != null || text != null
        ? null
        : surfaceContainerHighest,
    outline: muted != null ? null : outline,
    outlineVariant: card != null || text != null ? null : outlineVariant,
  );

  @override
  ThemeColors copyWith({
    Color? accent,
    Color? background,
    Color? card,
    Color? text,
    Color? muted,
    Color? secondary,
    Color? onSecondary,
    Color? tertiary,
    Color? onTertiary,
    Color? primaryContainer,
    Color? onPrimaryContainer,
    Color? secondaryContainer,
    Color? onSecondaryContainer,
    Color? tertiaryContainer,
    Color? onTertiaryContainer,
    Color? surfaceContainerLowest,
    Color? surfaceContainerLow,
    Color? surfaceContainer,
    Color? surfaceContainerHigh,
    Color? surfaceContainerHighest,
    Color? outline,
    Color? outlineVariant,
  }) => ThemeColors(
    accent: accent ?? this.accent,
    background: background ?? this.background,
    card: card ?? this.card,
    text: text ?? this.text,
    muted: muted ?? this.muted,
    secondary: secondary ?? this.secondary,
    onSecondary: onSecondary ?? this.onSecondary,
    tertiary: tertiary ?? this.tertiary,
    onTertiary: onTertiary ?? this.onTertiary,
    primaryContainer: primaryContainer ?? this.primaryContainer,
    onPrimaryContainer: onPrimaryContainer ?? this.onPrimaryContainer,
    secondaryContainer: secondaryContainer ?? this.secondaryContainer,
    onSecondaryContainer: onSecondaryContainer ?? this.onSecondaryContainer,
    tertiaryContainer: tertiaryContainer ?? this.tertiaryContainer,
    onTertiaryContainer: onTertiaryContainer ?? this.onTertiaryContainer,
    surfaceContainerLowest:
        surfaceContainerLowest ?? this.surfaceContainerLowest,
    surfaceContainerLow: surfaceContainerLow ?? this.surfaceContainerLow,
    surfaceContainer: surfaceContainer ?? this.surfaceContainer,
    surfaceContainerHigh: surfaceContainerHigh ?? this.surfaceContainerHigh,
    surfaceContainerHighest:
        surfaceContainerHighest ?? this.surfaceContainerHighest,
    outline: outline ?? this.outline,
    outlineVariant: outlineVariant ?? this.outlineVariant,
  );

  @override
  ThemeColors lerp(ThemeColors? other, double t) => other == null
      ? this
      : ThemeColors(
          accent: Color.lerp(accent, other.accent, t)!,
          background: Color.lerp(background, other.background, t)!,
          card: Color.lerp(card, other.card, t)!,
          text: Color.lerp(text, other.text, t)!,
          muted: Color.lerp(muted, other.muted, t)!,
          secondary: Color.lerp(resolvedSecondary, other.resolvedSecondary, t),
          onSecondary: Color.lerp(
            resolvedOnSecondary,
            other.resolvedOnSecondary,
            t,
          ),
          tertiary: Color.lerp(resolvedTertiary, other.resolvedTertiary, t),
          onTertiary: Color.lerp(
            resolvedOnTertiary,
            other.resolvedOnTertiary,
            t,
          ),
          primaryContainer: Color.lerp(
            resolvedPrimaryContainer,
            other.resolvedPrimaryContainer,
            t,
          ),
          onPrimaryContainer: Color.lerp(
            resolvedOnPrimaryContainer,
            other.resolvedOnPrimaryContainer,
            t,
          ),
          secondaryContainer: Color.lerp(
            resolvedSecondaryContainer,
            other.resolvedSecondaryContainer,
            t,
          ),
          onSecondaryContainer: Color.lerp(
            resolvedOnSecondaryContainer,
            other.resolvedOnSecondaryContainer,
            t,
          ),
          tertiaryContainer: Color.lerp(
            resolvedTertiaryContainer,
            other.resolvedTertiaryContainer,
            t,
          ),
          onTertiaryContainer: Color.lerp(
            resolvedOnTertiaryContainer,
            other.resolvedOnTertiaryContainer,
            t,
          ),
          surfaceContainerLowest: Color.lerp(
            resolvedSurfaceContainerLowest,
            other.resolvedSurfaceContainerLowest,
            t,
          ),
          surfaceContainerLow: Color.lerp(
            resolvedSurfaceContainerLow,
            other.resolvedSurfaceContainerLow,
            t,
          ),
          surfaceContainer: Color.lerp(
            resolvedSurfaceContainer,
            other.resolvedSurfaceContainer,
            t,
          ),
          surfaceContainerHigh: Color.lerp(
            resolvedSurfaceContainerHigh,
            other.resolvedSurfaceContainerHigh,
            t,
          ),
          surfaceContainerHighest: Color.lerp(
            resolvedSurfaceContainerHighest,
            other.resolvedSurfaceContainerHighest,
            t,
          ),
          outline: Color.lerp(resolvedOutline, other.resolvedOutline, t),
          outlineVariant: Color.lerp(
            resolvedOutlineVariant,
            other.resolvedOutlineVariant,
            t,
          ),
        );

  Map<String, dynamic> toJson() => {
    'accent': accent.toARGB32(),
    'background': background.toARGB32(),
    'card': card.toARGB32(),
    'text': text.toARGB32(),
    'muted': muted.toARGB32(),
    if (secondary != null) 'secondary': secondary!.toARGB32(),
    if (onSecondary != null) 'onSecondary': onSecondary!.toARGB32(),
    if (tertiary != null) 'tertiary': tertiary!.toARGB32(),
    if (onTertiary != null) 'onTertiary': onTertiary!.toARGB32(),
    if (primaryContainer != null)
      'primaryContainer': primaryContainer!.toARGB32(),
    if (onPrimaryContainer != null)
      'onPrimaryContainer': onPrimaryContainer!.toARGB32(),
    if (secondaryContainer != null)
      'secondaryContainer': secondaryContainer!.toARGB32(),
    if (onSecondaryContainer != null)
      'onSecondaryContainer': onSecondaryContainer!.toARGB32(),
    if (tertiaryContainer != null)
      'tertiaryContainer': tertiaryContainer!.toARGB32(),
    if (onTertiaryContainer != null)
      'onTertiaryContainer': onTertiaryContainer!.toARGB32(),
    if (surfaceContainerLowest != null)
      'surfaceContainerLowest': surfaceContainerLowest!.toARGB32(),
    if (surfaceContainerLow != null)
      'surfaceContainerLow': surfaceContainerLow!.toARGB32(),
    if (surfaceContainer != null)
      'surfaceContainer': surfaceContainer!.toARGB32(),
    if (surfaceContainerHigh != null)
      'surfaceContainerHigh': surfaceContainerHigh!.toARGB32(),
    if (surfaceContainerHighest != null)
      'surfaceContainerHighest': surfaceContainerHighest!.toARGB32(),
    if (outline != null) 'outline': outline!.toARGB32(),
    if (outlineVariant != null) 'outlineVariant': outlineVariant!.toARGB32(),
  };

  static Color? _optionalColor(Map raw, String key) {
    final value = raw[key];
    return value is int && value >= 0xff000000 && value <= 0xffffffff
        ? Color(value)
        : null;
  }

  static ThemeColors? fromJson(Object? raw) {
    if (raw is! Map) return null;
    const keys = ['accent', 'background', 'card', 'text', 'muted'];
    if (!keys.every(
      (key) =>
          raw[key] is int &&
          (raw[key] as int) >= 0xff000000 &&
          (raw[key] as int) <= 0xffffffff,
    )) {
      return null;
    }
    return ThemeColors(
      accent: Color(raw['accent'] as int),
      background: Color(raw['background'] as int),
      card: Color(raw['card'] as int),
      text: Color(raw['text'] as int),
      muted: Color(raw['muted'] as int),
      secondary: _optionalColor(raw, 'secondary'),
      onSecondary: _optionalColor(raw, 'onSecondary'),
      tertiary: _optionalColor(raw, 'tertiary'),
      onTertiary: _optionalColor(raw, 'onTertiary'),
      primaryContainer: _optionalColor(raw, 'primaryContainer'),
      onPrimaryContainer: _optionalColor(raw, 'onPrimaryContainer'),
      secondaryContainer: _optionalColor(raw, 'secondaryContainer'),
      onSecondaryContainer: _optionalColor(raw, 'onSecondaryContainer'),
      tertiaryContainer: _optionalColor(raw, 'tertiaryContainer'),
      onTertiaryContainer: _optionalColor(raw, 'onTertiaryContainer'),
      surfaceContainerLowest: _optionalColor(raw, 'surfaceContainerLowest'),
      surfaceContainerLow: _optionalColor(raw, 'surfaceContainerLow'),
      surfaceContainer: _optionalColor(raw, 'surfaceContainer'),
      surfaceContainerHigh: _optionalColor(raw, 'surfaceContainerHigh'),
      surfaceContainerHighest: _optionalColor(raw, 'surfaceContainerHighest'),
      outline: _optionalColor(raw, 'outline'),
      outlineVariant: _optionalColor(raw, 'outlineVariant'),
    );
  }

  static double contrast(Color a, Color b) {
    final first = a.computeLuminance();
    final second = b.computeLuminance();
    return (first > second
        ? (first + .05) / (second + .05)
        : (second + .05) / (first + .05));
  }

  static Color _bestOn(Color bg) =>
      contrast(bg, Colors.white) >= contrast(bg, Colors.black)
      ? Colors.white
      : Colors.black;

  static Color _shiftHue(Color base, double degrees, {double satScale = 0.85}) {
    final hsl = HSLColor.fromColor(base);
    return hsl
        .withHue((hsl.hue + degrees) % 360)
        .withSaturation((hsl.saturation * satScale).clamp(0.0, 1.0))
        .toColor();
  }

  Color get onAccent => _bestOn(accent);
  Color get line =>
      outlineVariant ?? Color.alphaBlend(text.withValues(alpha: .16), card);

  Color get resolvedSecondary => secondary ?? _shiftHue(accent, 24);
  Color get resolvedOnSecondary => onSecondary ?? _bestOn(resolvedSecondary);
  Color get resolvedTertiary =>
      tertiary ?? _shiftHue(accent, -36, satScale: 0.9);
  Color get resolvedOnTertiary => onTertiary ?? _bestOn(resolvedTertiary);

  Color get resolvedPrimaryContainer =>
      primaryContainer ?? Color.alphaBlend(accent.withValues(alpha: .14), card);
  Color get resolvedOnPrimaryContainer => onPrimaryContainer ?? text;
  Color get resolvedSecondaryContainer =>
      secondaryContainer ??
      Color.alphaBlend(resolvedSecondary.withValues(alpha: .14), card);
  Color get resolvedOnSecondaryContainer => onSecondaryContainer ?? text;
  Color get resolvedTertiaryContainer =>
      tertiaryContainer ??
      Color.alphaBlend(resolvedTertiary.withValues(alpha: .14), card);
  Color get resolvedOnTertiaryContainer => onTertiaryContainer ?? text;

  Color get resolvedSurfaceContainerLowest =>
      surfaceContainerLowest ?? background;
  Color get resolvedSurfaceContainerLow =>
      surfaceContainerLow ??
      Color.alphaBlend(card.withValues(alpha: .6), background);
  Color get resolvedSurfaceContainer => surfaceContainer ?? card;
  Color get resolvedSurfaceContainerHigh =>
      surfaceContainerHigh ??
      Color.alphaBlend(text.withValues(alpha: .05), card);
  Color get resolvedSurfaceContainerHighest =>
      surfaceContainerHighest ??
      Color.alphaBlend(text.withValues(alpha: .10), card);
  Color get resolvedOutline => outline ?? muted;
  Color get resolvedOutlineVariant => line;

  ThemeData apply(ThemeData base, {double? radius}) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius ?? 16),
      side: BorderSide(color: resolvedOutlineVariant, width: .6),
    );
    final scheme = base.colorScheme.copyWith(
      primary: accent,
      onPrimary: onAccent,
      secondary: resolvedSecondary,
      onSecondary: resolvedOnSecondary,
      tertiary: resolvedTertiary,
      onTertiary: resolvedOnTertiary,
      primaryContainer: resolvedPrimaryContainer,
      onPrimaryContainer: resolvedOnPrimaryContainer,
      secondaryContainer: resolvedSecondaryContainer,
      onSecondaryContainer: resolvedOnSecondaryContainer,
      tertiaryContainer: resolvedTertiaryContainer,
      onTertiaryContainer: resolvedOnTertiaryContainer,
      surface: card,
      onSurface: text,
      onSurfaceVariant: muted,
      surfaceDim: background,
      surfaceBright: card,
      surfaceContainerLowest: resolvedSurfaceContainerLowest,
      surfaceContainerLow: resolvedSurfaceContainerLow,
      surfaceContainer: resolvedSurfaceContainer,
      surfaceContainerHigh: resolvedSurfaceContainerHigh,
      surfaceContainerHighest: resolvedSurfaceContainerHighest,
      outline: resolvedOutline,
      outlineVariant: resolvedOutlineVariant,
      surfaceTint: Colors.transparent,
    );
    return base.copyWith(
      extensions: [
        ...base.extensions.values.where(
          (e) => e is! ThemeColors && e is! AppStyleTokens,
        ),
        this,
        (base.extension<AppStyleTokens>() ?? const AppStyleTokens.archive())
            .copyWith(panelRadius: radius),
      ],
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      primaryColor: accent,
      disabledColor: text.withValues(alpha: 0.38),
      dividerColor: line,
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: base.brightness,
        primaryColor: accent,
        primaryContrastingColor: onAccent,
        scaffoldBackgroundColor: background,
        barBackgroundColor: card,
      ),
      textTheme: base.textTheme.apply(bodyColor: text, displayColor: text),
      iconTheme: base.iconTheme.copyWith(color: text),
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: background,
        foregroundColor: text,
        titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(color: text),
        iconTheme: base.appBarTheme.iconTheme?.copyWith(color: text),
      ),
      cardTheme: base.cardTheme.copyWith(color: card, shape: shape),
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: card,
        shape: shape,
        titleTextStyle: base.dialogTheme.titleTextStyle?.copyWith(color: text),
        contentTextStyle: base.dialogTheme.contentTextStyle?.copyWith(
          color: muted,
        ),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: card,
        modalBackgroundColor: card,
        shape: shape,
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(color: card, shape: shape),
      dividerTheme: base.dividerTheme.copyWith(color: line),
      listTileTheme: base.listTileTheme.copyWith(
        textColor: text,
        iconColor: muted,
        titleTextStyle: base.listTileTheme.titleTextStyle?.copyWith(
          color: text,
        ),
        subtitleTextStyle: base.listTileTheme.subtitleTextStyle?.copyWith(
          color: muted,
        ),
      ),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(fillColor: card),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: card,
        selectedColor: scheme.primaryContainer,
        secondarySelectedColor: scheme.primaryContainer,
        labelStyle: (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
          color: text,
        ),
      ),
    );
  }
}
