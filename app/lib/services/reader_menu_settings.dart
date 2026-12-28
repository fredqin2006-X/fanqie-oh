import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_config_values.dart';

enum ReaderBottomTool {
  catalog('catalog', '目录'),
  readAloud('read_aloud', '朗读'),
  interfaceSettings('interface', '界面'),
  more('more', '设置'),
  pageTurning('page_turning', '翻页'),
  content('content', '内容'),
  floating('floating', '悬浮'),
  characters('characters', '人物'),
  scroll('scroll', '滚动'),
  ai('ai', 'AI');

  const ReaderBottomTool(this.key, this.label);
  final String key;
  final String label;
}

enum ReaderFloatingTool {
  brightness('brightness', '亮度'),
  search('search', '搜索'),
  replace('replace', '替换'),
  theme('theme', '主题'),
  ai('ai', 'AI'),
  readAloud('read_aloud', '朗读', enabledByDefault: false),
  autoScroll('auto_scroll', '自动阅读', enabledByDefault: false),
  pageAnim('page_anim', '翻页动画', enabledByDefault: false),
  chinese('chinese', '简繁转换', enabledByDefault: false);

  const ReaderFloatingTool(
    this.key,
    this.label, {
    this.enabledByDefault = true,
  });
  final String key;
  final String label;
  final bool enabledByDefault;
}

@immutable
class ReaderMenuSettings {
  const ReaderMenuSettings({this.config = const ReaderConfigValues()});

  static const preferenceKey = 'reader_menu_settings_v1';
  static const capacity = 8;
  static Future<void>? _writes;
  static ReaderMenuSettings? _pending;

  static const defaults = <String, dynamic>{
    'readBottomToolbarHidden': [
      'page_turning',
      'content',
      'floating',
      'characters',
      'scroll',
      'ai',
    ],
    'readBottomToolbarOrder': [
      'catalog',
      'read_aloud',
      'interface',
      'more',
      'page_turning',
      'content',
      'floating',
      'characters',
      'scroll',
      'ai',
    ],
    'readBottomToolbarAiEnabled': false,
    'readFloatingFollowAppGlobally.v1': false,
    'readFloatingGlobalColorStyle.v1': 'vibrant',
    'readFloatingLiquidGlass.v1': true,
    'readCatalogStyle': 'card',
    'showBrightnessView': false,
    'readFloatingRailOptIn.v2': false,
    'readMenuShowChapterProgress': true,
    'progressBarBehavior': 'page',
    'readFloatingToolOrder': [
      'brightness',
      'search',
      'replace',
      'theme',
      'ai',
      'read_aloud',
      'auto_scroll',
      'page_anim',
      'chinese',
    ],
    'readFloatingToolDisabled': <String>[],
    'readFloatingToolOptIn': <String>[],
    'textSelectionActionOrder': [
      'replace',
      'copy',
      'highlight',
      'read_aloud',
      'search',
      'ai_purify',
      'scene_illustration',
      'character_card',
      'browser',
      'share',
      'edit',
    ],
    'textSelectionDisabledActions': <String>[],
    'textSelectionShowText': true,
    'textSelectionFollowFloatingPalette': false,
    'screenOrientation': '0',
    'readBodyToLh': true,
    'paddingDisplayCutouts': false,
    'keyPageOnLongPress': false,
    'prevKeyCodes': <String>[],
    'nextKeyCodes': <String>[],
    'pageTouchSlop': 0,
    'pageTouchClick': 0,
    'clickImgWay': '0',
    'readThemeMode.v1': 'day',
    'keep_light': '0',
    'doubleHorizontalPage': '0',
  };

  final ReaderConfigValues config;

  ReaderConfigValues get effective =>
      ReaderConfigValues(defaults).update(config.values);
  bool flag(String key, [bool fallback = false]) =>
      effective.flag(key, fallback);
  String text(String key, [String fallback = '']) =>
      effective.text(key, fallback);
  int integer(String key, [int fallback = 0]) {
    final value = effective.values[key];
    return value is String
        ? int.tryParse(value) ?? fallback
        : effective.integer(key, fallback);
  }

  List<String> strings(String key, [List<String> fallback = const []]) =>
      effective.strings(key, fallback);

  ReaderMenuSettings copyWith({ReaderConfigValues? config}) =>
      ReaderMenuSettings(config: config ?? this.config);

  ReaderMenuSettings update(Map<String, dynamic> changes) =>
      copyWith(config: effective.update(changes));

  int get screenOrientation => integer('screenOrientation');

  bool get autoRotate => switch (screenOrientation) {
    1 || 2 || 4 || 5 => false,
    _ => true,
  };

  ReaderMenuSettings withAutoRotate(bool enabled) =>
      update({'screenOrientation': enabled ? '0' : '1'});

  // v1 saved the effective defaults on every settings change, so a persisted
  // `showBrightnessView: true` cannot establish that the reader enabled it.
  // Retain its tools/style, but require the side-toolbar switch to opt in once.
  bool get floatingRailVisible =>
      flag('readFloatingRailOptIn.v2') && flag('showBrightnessView');

  List<ReaderBottomTool> get bottomOrder => _ordered(
    strings('readBottomToolbarOrder'),
    ReaderBottomTool.values,
    (tool) => tool.key,
  );

  Set<ReaderBottomTool> get hiddenBottomTools {
    final keys = strings('readBottomToolbarHidden');
    final hidden =
        ReaderBottomTool.values.where((tool) => keys.contains(tool.key)).toSet()
          ..remove(ReaderBottomTool.more);
    if (!flag('readBottomToolbarAiEnabled')) hidden.add(ReaderBottomTool.ai);
    if (!hidden.contains(ReaderBottomTool.characters) &&
        !hidden.contains(ReaderBottomTool.scroll)) {
      hidden.add(ReaderBottomTool.scroll);
    }
    return hidden;
  }

  List<ReaderBottomTool> get bottomTools {
    final visible = bottomOrder
        .where((tool) => !hiddenBottomTools.contains(tool))
        .toList();
    if (visible.length <= capacity) return visible;
    final overflow = visible
        .where((tool) => tool != ReaderBottomTool.more)
        .skip(capacity - 1)
        .toSet();
    return visible.where((tool) => !overflow.contains(tool)).toList();
  }

  List<ReaderBottomTool> get hiddenShortcuts => ReaderBottomTool.values
      .where(
        (tool) => tool != ReaderBottomTool.more && !bottomTools.contains(tool),
      )
      .toList();

  bool needsReplacement(ReaderBottomTool tool) =>
      !bottomTools.contains(tool) &&
      bottomTools.length >= capacity &&
      !(tool == ReaderBottomTool.characters &&
          bottomTools.contains(ReaderBottomTool.scroll)) &&
      !(tool == ReaderBottomTool.scroll &&
          bottomTools.contains(ReaderBottomTool.characters));

  ReaderMenuSettings setBottomToolVisible(ReaderBottomTool tool, bool visible) {
    if (tool == ReaderBottomTool.more) return this;
    final hidden = hiddenBottomTools;
    if (visible) {
      hidden.remove(tool);
      if (tool == ReaderBottomTool.characters) {
        hidden.add(ReaderBottomTool.scroll);
      }
      if (tool == ReaderBottomTool.scroll) {
        hidden.add(ReaderBottomTool.characters);
      }
    } else {
      hidden.add(tool);
    }
    return update({
      'readBottomToolbarHidden': hidden.map((tool) => tool.key).toList(),
      'readBottomToolbarAiEnabled': !hidden.contains(ReaderBottomTool.ai),
    });
  }

  ReaderMenuSettings replaceBottomTool(
    ReaderBottomTool removed,
    ReaderBottomTool added,
  ) {
    if (removed == ReaderBottomTool.more) return this;
    final order = <ReaderBottomTool>[];
    for (final tool in bottomOrder) {
      if (tool == removed) order.add(added);
      if (tool != added) order.add(tool);
    }
    return setBottomToolVisible(
      removed,
      false,
    ).setBottomToolVisible(added, true).update({
      'readBottomToolbarOrder': order.map((tool) => tool.key).toList(),
    });
  }

  List<ReaderFloatingTool> get floatingOrder => _ordered(
    strings('readFloatingToolOrder'),
    ReaderFloatingTool.values,
    (tool) => tool.key,
  );

  List<ReaderFloatingTool> get floatingTools {
    final disabled = strings('readFloatingToolDisabled');
    final optedIn = strings('readFloatingToolOptIn');
    return floatingOrder
        .where(
          (tool) =>
              !disabled.contains(tool.key) &&
              (tool.enabledByDefault || optedIn.contains(tool.key)),
        )
        .toList();
  }

  ReaderMenuSettings setFloatingToolVisible(
    ReaderFloatingTool tool,
    bool visible,
  ) {
    final disabled = strings('readFloatingToolDisabled').toSet();
    final optedIn = strings('readFloatingToolOptIn').toSet();
    if (tool.enabledByDefault) {
      visible ? disabled.remove(tool.key) : disabled.add(tool.key);
    } else {
      disabled.remove(tool.key);
      visible ? optedIn.add(tool.key) : optedIn.remove(tool.key);
    }
    return update({
      'readFloatingToolDisabled': disabled.toList(),
      'readFloatingToolOptIn': optedIn.toList(),
    });
  }

  Map<String, dynamic> toJson() => effective.toJson();

  factory ReaderMenuSettings.fromJson(Object? raw) => ReaderMenuSettings(
    config: ReaderConfigValues(
      defaults,
    ).update(_sanitizeLegacy(ReaderConfigValues.fromJson(raw).values)),
  );

  static Map<String, dynamic> _sanitizeLegacy(Map<String, dynamic> raw) {
    if (raw.isEmpty) return raw;
    final cleaned = Map<String, dynamic>.from(raw)..remove('autoChangeSource');
    for (final listKey in const [
      'textSelectionActionOrder',
      'textSelectionDisabledActions',
    ]) {
      final value = cleaned[listKey];
      if (value is List) {
        cleaned[listKey] = value
            .where((item) => item is String && item != 'dictionary')
            .toList();
      }
    }
    return cleaned;
  }

  static Future<ReaderMenuSettings> load() async =>
      fromPreferences(await SharedPreferences.getInstance());

  static ReaderMenuSettings fromPreferences(SharedPreferences preferences) {
    final pending = _pending;
    if (pending != null) return pending;
    final encoded = preferences.getString(preferenceKey);
    if (encoded == null) return ReaderMenuSettings.fromJson(defaults);
    try {
      return ReaderMenuSettings.fromJson(jsonDecode(encoded));
    } on FormatException {
      return ReaderMenuSettings.fromJson(defaults);
    }
  }

  Future<void> save() {
    final encoded = jsonEncode(toJson());
    _pending = this;
    final write = (_writes ?? Future<void>.value()).then((_) async {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setString(preferenceKey, encoded)) {
        throw StateError('阅读菜单设置保存失败');
      }
    });
    final queued = write.catchError((Object _) {});
    _writes = queued;
    queued.then((_) {
      if (_writes == queued) {
        _writes = null;
        _pending = null;
      }
    });
    return write;
  }

  static List<T> _ordered<T>(
    List<String> keys,
    List<T> tools,
    String Function(T) keyOf,
  ) {
    final byKey = {for (final tool in tools) keyOf(tool): tool};
    return {...keys.map((key) => byKey[key]).whereType<T>(), ...tools}.toList();
  }
}
