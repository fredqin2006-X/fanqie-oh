import 'package:flutter/foundation.dart';

import 'text_replacement_rule.dart';

/// Strict allowlist of portable app/reader/shelf/audio preference keys.
///
/// Kept in pure model code (no Flutter UI / SharedPreferences imports) so
/// [LibraryBackup.decode] and [LibraryBackup.capture] stay lightweight and
/// safe inside background [Isolate.run] workers.
const Set<String> portableSettingsAllowlist = {
  // Reader preferences (strictly excluding local image/font file paths).
  'reader_style_v1',
  'reader_font_size',
  'reader_font_weight',
  'reader_line_height',
  'reader_paragraph_spacing',
  'reader_horizontal_padding',
  'reader_theme_preset',
  'reader_custom_background',
  'reader_custom_image_overlay_mode',
  'reader_custom_image_overlay_opacity',
  'reader_custom_image_light_text',
  'reader_letter_spacing',
  'reader_vertical_padding',
  'reader_title_size',
  'reader_title_alignment',
  'reader_show_reading_info',
  'reader_info_mode',
  'reader_show_system_status_bar',
  'reader_show_system_navigation_bar',
  'reader_follow_system_brightness',
  'reader_brightness',
  'reader_negative_brightness',
  'reader_builtin_serif_font',
  'reader_first_line_indent',
  'reader_justify_text',
  'reader_page_mode',
  'reader_page_turn_style',
  'reader_column_mode',
  'reader_volume_key_turn',
  'reader_keep_screen_on',
  'reader_auto_turn_seconds',
  'reader_auto_read_page_mode',
  'reader_listening_follow',
  'reader_narration_highlight',
  'reader_narration_highlight_color',
  'reader_narration_highlight_style',
  'reader_dialogue_highlight',
  'reader_dialogue_highlight_style',
  'reader_continuous_reading',
  'reader_scroll_chapter_mode',
  'reader_eink_refresh_interval',
  'reader_eink_refresh_mode',
  'reader_instant_swipe_turn',
  'reader_tap_left_turns_next',
  'reader_tap_zones',
  'reader_show_paragraph_bubbles',
  'reader_paragraph_comment_count',
  'reader_comment_reply_batch_count',
  'reader_paragraph_comment_image_mode',
  'reader_show_video_button',
  'reader_video_chapter_sync',
  'reader_desktop_sidebar_open',
  // Shelf view & layout.
  'shelfLayout',
  'shelfSort',
  'shelfFilter',
  'shelfSource',
  'shelfCategory',
  'shelfHistoryCategory',
  'shelfCollectionCategory',
  'shelfGridDensity',
  'shelf3dEnabled',
  'shelfFeaturedCount',
  'shelfRepeatFill',
  'classic_bookshelf_layout',
  'classic_shelf_header_style',
  // Startup & interaction preferences.
  'startup_default_page',
  'startup_auto_open_last_read',
  'book_open_direct_reader',
  'book_open_direct_reader_shelf',
  'book_open_direct_reader_discover',
  'haptics_enabled',
  'drama_feature_enabled',
  'tablet_layout_mode',
  'search_source_preferences_v1',
  // Audio & TTS (portable only; excludes device-specific `system_tts_engine`).
  'audio_background_playback_enabled',
  'audio_rate_engine',
  'audio_listen_engine',
  'audio_default_listening_voice',
  'audio_default_listening_rate',
  'audio_rate_locked',
  'audio_sleep_at_chapter_end',
  'audio_work_source_choices_v1',
  'system_tts_rate',
  'system_tts_pitch',
  'system_tts_volume',
  // Danmaku & hotkeys (excludes `player_video_decoder`).
  'danmaku_enabled',
  'danmaku_opacity',
  'danmaku_font_size',
  'danmaku_speed',
  'danmaku_display_area',
  'boss_key_enabled',
  'boss_key_shortcut',
};

/// Portable reading time statistics (non-local books/media only).
///
/// Merges commutatively and idempotently by taking `max(local, incoming)` per
/// `(bookId, dayKey)`.
@immutable
class ReadingStatsBackup {
  const ReadingStatsBackup({
    this.days = const <String, Map<String, double>>{},
    this.kinds = const <String, String>{},
  });

  static const maxBooks = 5000;
  static const maxDaysPerBook = 800;
  static const _validKinds = {'book', 'audio', 'manga', 'video', 'manju'};
  static final _dayPattern = RegExp(r'^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$');
  static final _idPattern = RegExp(r'^[a-zA-Z0-9_:/-]{1,160}$');

  final Map<String, Map<String, double>> days;
  final Map<String, String> kinds;

  bool get isEmpty => days.isEmpty;

  int get bookCount => days.length;

  int get dayCount =>
      days.values.fold<int>(0, (sum, perDay) => sum + perDay.length);

  static bool isPortableId(String id) =>
      id.isNotEmpty &&
      !id.startsWith('local_') &&
      !id.contains(':local_') &&
      !id.contains('/local_') &&
      _idPattern.hasMatch(id);

  factory ReadingStatsBackup.capture({
    required Map<String, Map<String, double>> days,
    Map<String, String> kinds = const {},
  }) {
    final cleanDays = <String, Map<String, double>>{};
    final cleanKinds = <String, String>{};
    for (final entry in days.entries) {
      if (!isPortableId(entry.key)) continue;
      if (cleanDays.length >= maxBooks) break;
      final perDay = <String, double>{};
      for (final day in entry.value.entries) {
        if (!_dayPattern.hasMatch(day.key)) continue;
        final seconds = day.value;
        if (!seconds.isFinite || seconds <= 0 || seconds > 86400 * 366) {
          continue;
        }
        perDay[day.key] = _roundSeconds(seconds);
      }
      if (perDay.isEmpty) continue;
      final sortedKeys = perDay.keys.toList()..sort();
      final keptKeys = sortedKeys.length > maxDaysPerBook
          ? sortedKeys.sublist(sortedKeys.length - maxDaysPerBook)
          : sortedKeys;
      cleanDays[entry.key] = Map.unmodifiable({
        for (final k in keptKeys) k: perDay[k]!,
      });
      final kind = kinds[entry.key];
      if (kind != null && _validKinds.contains(kind)) {
        cleanKinds[entry.key] = kind;
      }
    }
    return ReadingStatsBackup(
      days: Map.unmodifiable(cleanDays),
      kinds: Map.unmodifiable(cleanKinds),
    );
  }

  factory ReadingStatsBackup.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('阅读统计备份格式无效');
    }
    final rawDays = raw['days'];
    if (rawDays is! Map || rawDays.length > maxBooks) {
      throw const FormatException('阅读统计记录无效或过多');
    }
    final parsedDays = <String, Map<String, double>>{};
    for (final entry in rawDays.entries) {
      final bookId = entry.key;
      final perDayRaw = entry.value;
      if (bookId is! String ||
          !isPortableId(bookId) ||
          perDayRaw is! Map ||
          perDayRaw.length > maxDaysPerBook) {
        throw const FormatException('阅读统计条目格式无效');
      }
      final perDay = <String, double>{};
      for (final day in perDayRaw.entries) {
        final dayKey = day.key;
        final seconds = day.value;
        if (dayKey is! String ||
            !_dayPattern.hasMatch(dayKey) ||
            seconds is! num ||
            !seconds.isFinite ||
            seconds < 0 ||
            seconds > 86400 * 366) {
          throw const FormatException('阅读统计时长数值无效');
        }
        if (seconds > 0) perDay[dayKey] = _roundSeconds(seconds.toDouble());
      }
      if (perDay.isNotEmpty) {
        final sorted = perDay.keys.toList()..sort();
        parsedDays[bookId] = Map.unmodifiable({
          for (final k in sorted) k: perDay[k]!,
        });
      }
    }
    final parsedKinds = <String, String>{};
    final rawKinds = raw['kinds'];
    if (rawKinds != null) {
      if (rawKinds is! Map || rawKinds.length > maxBooks) {
        throw const FormatException('阅读统计类型字段无效');
      }
      for (final entry in rawKinds.entries) {
        final bookId = entry.key;
        final kind = entry.value;
        if (bookId is! String ||
            !isPortableId(bookId) ||
            kind is! String ||
            !_validKinds.contains(kind)) {
          throw const FormatException('阅读统计类型条目无效');
        }
        parsedKinds[bookId] = kind;
      }
    }
    return ReadingStatsBackup(
      days: Map.unmodifiable(parsedDays),
      kinds: Map.unmodifiable(parsedKinds),
    );
  }

  Map<String, dynamic> toJson() {
    final sortedIds = days.keys.toList()..sort();
    final sortedKindIds = kinds.keys.toList()..sort();
    return {
      'days': {
        for (final id in sortedIds)
          id: {
            for (final dayKey in (days[id]!.keys.toList()..sort()))
              dayKey: days[id]![dayKey],
          },
      },
      if (sortedKindIds.isNotEmpty)
        'kinds': {for (final id in sortedKindIds) id: kinds[id]},
    };
  }

  static ReadingStatsBackup merge(
    ReadingStatsBackup? a,
    ReadingStatsBackup? b,
  ) {
    if (a == null || a.isEmpty) return b ?? const ReadingStatsBackup();
    if (b == null || b.isEmpty) return a;
    final mergedDays = <String, Map<String, double>>{};
    for (final source in [a, b]) {
      for (final entry in source.days.entries) {
        final target = mergedDays.putIfAbsent(entry.key, () => {});
        for (final day in entry.value.entries) {
          final current = target[day.key] ?? 0;
          if (day.value > current) target[day.key] = day.value;
        }
      }
    }
    final mergedKinds = <String, String>{...b.kinds, ...a.kinds};
    return ReadingStatsBackup.capture(days: mergedDays, kinds: mergedKinds);
  }

  static double _roundSeconds(double value) => (value * 100).round() / 100.0;
}

/// Portable text-replacement rules snapshot.
@immutable
class TextReplacementsBackup {
  const TextReplacementsBackup({
    this.enabled = true,
    this.rules = const <TextReplacementRule>[],
  });

  static const maxRules = 5000;

  final bool enabled;
  final List<TextReplacementRule> rules;

  bool get isEmpty => rules.isEmpty;

  factory TextReplacementsBackup.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('替换规则备份格式无效');
    }
    final enabled = raw['enabled'];
    final rawRules = raw['rules'];
    if (enabled is! bool || rawRules is! List || rawRules.length > maxRules) {
      throw const FormatException('替换规则列表无效或数量超限');
    }
    final rules = <TextReplacementRule>[];
    final ids = <String>{};
    for (final entry in rawRules) {
      final rule = TextReplacementRule.fromJson(entry);
      if (!ids.add(rule.id)) {
        throw const FormatException('替换规则备份中存在重复规则 ID');
      }
      rules.add(rule);
    }
    return TextReplacementsBackup(
      enabled: enabled,
      rules: List.unmodifiable(rules),
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'rules': [for (final rule in rules) rule.toJson()],
  };

  static TextReplacementsBackup merge(
    TextReplacementsBackup? base,
    TextReplacementsBackup? incoming,
  ) {
    if (base == null || base.isEmpty) {
      return incoming ?? const TextReplacementsBackup();
    }
    if (incoming == null || incoming.isEmpty) return base;
    final seen = <String>{for (final r in base.rules) r.id};
    final merged = <TextReplacementRule>[
      ...base.rules,
      for (final r in incoming.rules)
        if (seen.add(r.id)) r,
    ];
    return TextReplacementsBackup(
      enabled: base.enabled || incoming.enabled,
      rules: List.unmodifiable(
        merged.length > maxRules ? merged.sublist(0, maxRules) : merged,
      ),
    );
  }
}

/// Portable appearance & custom theme packages backup.
///
/// Stores sanitized theme package JSON maps (all device-local file paths
/// stripped) with zero UI/Flutter imports so it is completely safe in
/// background worker isolates.
@immutable
class ThemeBackup {
  const ThemeBackup({
    this.themeMode,
    this.einkMode,
    this.oledMode,
    this.themeTransitionEnabled,
    this.appThemeStyle,
    this.selectedPackageId,
    this.packages = const <Map<String, dynamic>>[],
  });

  static const maxPackages = 100;
  static const _validModes = {'light', 'dark', 'system'};
  static const _validStyles = {'classic', 'archive', 'minimal', 'study'};
  static const _colorKeys = ['accent', 'background', 'card', 'text', 'muted'];

  final String? themeMode;
  final bool? einkMode;
  final bool? oledMode;
  final bool? themeTransitionEnabled;
  final String? appThemeStyle;
  final String? selectedPackageId;
  final List<Map<String, dynamic>> packages;

  bool get isEmpty =>
      themeMode == null &&
      einkMode == null &&
      oledMode == null &&
      themeTransitionEnabled == null &&
      appThemeStyle == null &&
      selectedPackageId == null &&
      packages.isEmpty;

  static Map<String, dynamic>? validateAndSanitizePackageJson(Object? raw) {
    if (raw is! Map || raw['version'] != 1) return null;
    final id = raw['id'];
    final name = raw['name'];
    final baseStyle = raw['baseStyle'];
    final tokens = raw['tokens'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 80 ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 40 ||
        baseStyle is! String ||
        !_validStyles.contains(baseStyle) ||
        tokens is! Map) {
      return null;
    }
    final radius = tokens['radius'];
    if (radius is! num || !radius.isFinite || radius < 0 || radius > 32) {
      return null;
    }
    for (final side in ['light', 'dark']) {
      final colors = tokens[side];
      if (colors is! Map) return null;
      for (final key in _colorKeys) {
        final v = colors[key];
        if (v is! int || v < 0xff000000 || v > 0xffffffff) return null;
      }
    }
    final copy = _deepCopyMap(raw);
    copy['name'] = name.trim();
    if (copy['extensions'] is Map) {
      copy['extensions'] = sanitizeThemeExtensions(
        copy['extensions'] as Map<String, dynamic>,
      );
    } else {
      copy['extensions'] = const <String, dynamic>{};
    }
    return copy;
  }

  factory ThemeBackup.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('主题备份格式无效');
    }
    final mode = raw['themeMode'];
    if (mode != null && (mode is! String || !_validModes.contains(mode))) {
      throw const FormatException('主题模式字段无效');
    }
    final eink = raw['einkMode'];
    if (eink != null && eink is! bool) {
      throw const FormatException('墨水屏字段无效');
    }
    final oled = raw['oledMode'];
    if (oled != null && oled is! bool) {
      throw const FormatException('OLED 字段无效');
    }
    final transition = raw['themeTransitionEnabled'];
    if (transition != null && transition is! bool) {
      throw const FormatException('主题过渡动画字段无效');
    }
    final style = raw['appThemeStyle'];
    if (style != null && (style is! String || !_validStyles.contains(style))) {
      throw const FormatException('主题风格字段无效');
    }
    final selectedId = raw['selectedPackageId'];
    if (selectedId != null &&
        (selectedId is! String || selectedId.length > 80)) {
      throw const FormatException('已选主题包标识无效');
    }
    final packages = <Map<String, dynamic>>[];
    final ids = <String>{};
    final rawPackages = raw['packages'];
    if (rawPackages != null) {
      if (rawPackages is! List || rawPackages.length > maxPackages) {
        throw const FormatException('自定义主题列表无效或数量超限');
      }
      for (final entry in rawPackages) {
        final pkg = validateAndSanitizePackageJson(entry);
        if (pkg == null) {
          throw const FormatException('自定义主题包数据损坏');
        }
        final id = pkg['id'] as String;
        if (!ids.add(id)) {
          throw const FormatException('自定义主题包 ID 重复');
        }
        packages.add(pkg);
      }
    }
    return ThemeBackup(
      themeMode: mode as String?,
      einkMode: eink as bool?,
      oledMode: oled as bool?,
      themeTransitionEnabled: transition as bool?,
      appThemeStyle: style as String?,
      selectedPackageId: selectedId as String?,
      packages: List.unmodifiable(packages),
    );
  }

  Map<String, dynamic> toJson() => {
    if (themeMode != null) 'themeMode': themeMode,
    if (einkMode != null) 'einkMode': einkMode,
    if (oledMode != null) 'oledMode': oledMode,
    if (themeTransitionEnabled != null)
      'themeTransitionEnabled': themeTransitionEnabled,
    if (appThemeStyle != null) 'appThemeStyle': appThemeStyle,
    if (selectedPackageId != null) 'selectedPackageId': selectedPackageId,
    if (packages.isNotEmpty)
      'packages': [
        for (final pkg in packages) validateAndSanitizePackageJson(pkg) ?? pkg,
      ],
  };

  static ThemeBackup merge(ThemeBackup? base, ThemeBackup? incoming) {
    if (base == null || base.isEmpty) return incoming ?? const ThemeBackup();
    if (incoming == null || incoming.isEmpty) return base;
    final byId = <String, Map<String, dynamic>>{};
    for (final pkg in [...incoming.packages, ...base.packages]) {
      final clean = validateAndSanitizePackageJson(pkg);
      if (clean != null) byId[clean['id'] as String] = clean;
    }
    final mergedPackages = byId.values.toList()
      ..sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));
    return ThemeBackup(
      themeMode: base.themeMode ?? incoming.themeMode,
      einkMode: base.einkMode ?? incoming.einkMode,
      oledMode: base.oledMode ?? incoming.oledMode,
      themeTransitionEnabled:
          base.themeTransitionEnabled ?? incoming.themeTransitionEnabled,
      appThemeStyle: base.appThemeStyle ?? incoming.appThemeStyle,
      selectedPackageId: base.selectedPackageId ?? incoming.selectedPackageId,
      packages: List.unmodifiable(
        mergedPackages.length > maxPackages
            ? mergedPackages.sublist(0, maxPackages)
            : mergedPackages,
      ),
    );
  }
}

/// Strips device-local filesystem paths from a theme package's `extensions` map.
Map<String, dynamic> sanitizeThemeExtensions(Map<dynamic, dynamic> raw) {
  if (raw.isEmpty) return const <String, dynamic>{};
  final ext = _deepCopyMap(raw);

  void stripBackground(dynamic bg) {
    if (bg is! Map) return;
    for (final key in ['day', 'night', 'dayBackground', 'nightBackground']) {
      final sub = bg[key];
      if (sub is Map) {
        sub.remove('path');
        sub.remove('imagePath');
      }
    }
    bg.remove('path');
    bg.remove('imagePath');
  }

  stripBackground(ext['background']);
  stripBackground(ext['backgrounds']);
  stripBackground(ext['dayBackground']);
  stripBackground(ext['nightBackground']);

  final covers = ext['covers'];
  if (covers is Map) {
    covers.remove('defaultCoverPath');
    covers.remove('albumPaths');
  }

  final containers = ext['containers'];
  if (containers is Map) {
    for (final value in containers.values) {
      if (value is Map) {
        value.remove('path');
        value.remove('imagePath');
        stripBackground(value['day']);
        stripBackground(value['night']);
      }
    }
  }

  final navigation = ext['navigation'];
  if (navigation is Map) {
    navigation.remove('customIcons');
  }

  final typography = ext['typography'];
  if (typography is Map) {
    typography.remove('customFontPath');
    typography.remove('customFontFamily');
  }

  return ext;
}

Map<String, dynamic> _deepCopyMap(Map<dynamic, dynamic> raw) {
  final out = <String, dynamic>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString();
    final value = entry.value;
    if (value is Map) {
      out[key] = _deepCopyMap(value);
    } else if (value is List) {
      out[key] = [
        for (final item in value) item is Map ? _deepCopyMap(item) : item,
      ];
    } else {
      out[key] = value;
    }
  }
  return out;
}

/// Strict allowlist of portable app/reader/shelf/audio settings.
@immutable
class PortableSettingsBackup {
  const PortableSettingsBackup({this.values = const <String, Object>{}});

  static const maxEntries = 500;
  static const maxStringLength = 65536;

  final Map<String, Object> values;

  bool get isEmpty => values.isEmpty;

  int get count => values.length;

  factory PortableSettingsBackup.fromJson(
    Object? raw, {
    Set<String>? allowlist,
  }) {
    if (raw is! Map) {
      throw const FormatException('设置备份格式无效');
    }
    if (raw.length > maxEntries) {
      throw const FormatException('设置备份条目过多');
    }
    final clean = <String, Object>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || key.isEmpty || key.length > 128) {
        throw const FormatException('设置键名无效');
      }
      if (allowlist != null && !allowlist.contains(key)) {
        // Ignore unknown or non-portable keys from newer/older builds safely.
        continue;
      }
      if (value is bool || value is int) {
        clean[key] = value;
      } else if (value is double) {
        if (!value.isFinite) throw FormatException('设置字段 $key 数值无效');
        clean[key] = value;
      } else if (value is String) {
        if (value.length > maxStringLength) {
          throw FormatException('设置字段 $key 内容过长');
        }
        clean[key] = value;
      } else if (value is List) {
        final list = <String>[];
        for (final item in value) {
          if (item is! String || item.length > 4096) {
            throw FormatException('设置列表字段 $key 无效');
          }
          list.add(item);
        }
        clean[key] = List<String>.unmodifiable(list);
      } else {
        throw FormatException('设置字段 $key 类型不受支持');
      }
    }
    return PortableSettingsBackup(values: Map.unmodifiable(clean));
  }

  Map<String, dynamic> toJson() {
    final sortedKeys = values.keys.toList()..sort();
    return {for (final k in sortedKeys) k: values[k]};
  }

  static PortableSettingsBackup merge(
    PortableSettingsBackup? base,
    PortableSettingsBackup? incoming,
  ) {
    if (base == null || base.isEmpty) {
      return incoming ?? const PortableSettingsBackup();
    }
    if (incoming == null || incoming.isEmpty) return base;
    return PortableSettingsBackup(
      values: Map.unmodifiable({...incoming.values, ...base.values}),
    );
  }
}
