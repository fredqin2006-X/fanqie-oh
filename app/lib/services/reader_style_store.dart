import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_config_values.dart';
import 'reader_preferences.dart';

class ReaderStylePreset {
  const ReaderStylePreset({
    required this.id,
    required this.name,
    required this.preferences,
  });
  final String id;
  final String name;
  final ReaderPreferences preferences;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'preferences': preferences.toJson(),
  };
}

/// Presets and book sessions have one owner. Device and playback preferences
/// are deliberately not restored when a layout preset is selected.
class ReaderStyleStore extends ChangeNotifier {
  ReaderStyleStore._();
  static final instance = ReaderStyleStore._();
  static const _layoutKeys = {
    'fontSize',
    'fontWeight',
    'lineHeight',
    'paragraphSpacing',
    'horizontalPadding',
    'themePreset',
    'customBackgroundColor',
    'customImagePath',
    'useCustomImage',
    'customImageOverlayMode',
    'customImageOverlayOpacity',
    'customImageLightText',
    'letterSpacing',
    'verticalPadding',
    'titleSize',
    'titleAlignment',
    'fontPath',
    'fontName',
    'builtinSerifFont',
    'firstLineIndent',
    'justifyText',
    'style',
    'pageMode',
    'pageTurnStyle',
    'instantSwipeTurn',
  };
  final List<ReaderStylePreset> _presets = [];
  final Map<String, ReaderConfigValues> _books = {};
  String readStyleSelect = '';
  String? warning;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _pending = Future.value();

  @visibleForTesting
  Future<Directory> Function()? supportDirectoryProviderForTest;

  @visibleForTesting
  Future<SharedPreferences> Function()? preferencesProviderForTest;

  @visibleForTesting
  void resetForTesting({
    Future<Directory> Function()? supportDirectoryProvider,
    Future<SharedPreferences> Function()? preferencesProvider,
  }) {
    _presets.clear();
    _books.clear();
    readStyleSelect = '';
    warning = null;
    _loaded = false;
    _loading = null;
    _file = null;
    _pending = Future.value();
    supportDirectoryProviderForTest = supportDirectoryProvider;
    preferencesProviderForTest = preferencesProvider;
  }

  /// Finish writes before a widget test discards its fake async zone. Rebase
  /// the idle queue in the caller's zone so later tests can keep using this
  /// process-wide store without listening to a Future in an abandoned zone.
  @visibleForTesting
  Future<void> drainWritesForTesting() async {
    Future<void> pending;
    do {
      pending = _pending;
      await pending;
    } while (!identical(pending, _pending));
    _pending = Future.value();
  }

  File? _file;
  List<ReaderStylePreset> get presets => List.unmodifiable(_presets);
  ReaderConfigValues book(String id) =>
      _books[id] ?? const ReaderConfigValues();

  /// Background files may be shared by a saved style or an independent book.
  /// A sheet can release its own choice without deleting another style's file.
  Future<bool> referencesBackgroundImage(String path) async {
    if (path.isEmpty) return false;
    await load();
    await _pending;
    bool references(ReaderPreferences preferences) {
      if (preferences.customImagePath == path) return true;
      for (final suffix in const ['', 'Night', 'EInk']) {
        if (preferences.style.integer('bgType$suffix') == 2 &&
            preferences.style.text('bgStr$suffix') == path) {
          return true;
        }
      }
      return false;
    }

    if (_presets.any((preset) => references(preset.preferences))) return true;
    for (final config in _books.values) {
      for (final key in const [
        'independentReadStyle',
        'savedIndependentReadStyle',
      ]) {
        final style = config.values[key];
        if (style is Map && references(ReaderPreferences.fromJson(style))) {
          return true;
        }
      }
    }
    return false;
  }

  String? chapterContentEdit(String bookId, String chapterId) {
    final edits = book(bookId).values['chapterContentEdits'];
    return edits is Map && edits[chapterId] is String
        ? edits[chapterId] as String
        : null;
  }

  Future<void> load() async {
    if (_loaded) return;
    await (_loading ??= _load().whenComplete(() => _loading = null));
  }

  Future<void> reload() async {
    _loaded = false;
    _loading = null;
    await load();
    notifyListeners();
  }

  Future<void> _load() async {
    _presets.clear();
    _books.clear();
    _file = null;
    warning = null;
    try {
      final directory =
          await (supportDirectoryProviderForTest ??
              getApplicationSupportDirectory)();
      _file = File('${directory.path}/readConfig.json');
      if (await _file!.exists()) {
        final data = jsonDecode(await _file!.readAsString());
        if (data is! Map || data['presets'] is! List) {
          throw const FormatException('排版配置格式无效');
        }
        for (final entry in data['presets'] as List) {
          if (entry is Map &&
              entry['id'] is String &&
              entry['name'] is String) {
            _presets.add(
              ReaderStylePreset(
                id: entry['id'],
                name: entry['name'],
                preferences: ReaderPreferences.fromJson(entry['preferences']),
              ),
            );
          }
        }
        if (data['books'] is Map) {
          for (final entry in (data['books'] as Map).entries) {
            _books[entry.key.toString()] = ReaderConfigValues.fromJson(
              entry.value,
            );
          }
        }
      }
    } catch (_) {
      // Corrupt or unreadable optional layout presets must never block reading.
      _presets.clear();
      _books.clear();
      warning = '排版配置无法读取，已临时使用默认样式';
    }
    if (_presets.isEmpty) {
      ReaderPreferences fallbackPreferences;
      try {
        fallbackPreferences = await ReaderPreferences.load();
      } catch (_) {
        fallbackPreferences = const ReaderPreferences();
        warning ??= '排版配置无法读取，已临时使用默认样式';
      }
      _presets.add(
        ReaderStylePreset(
          id: 'default',
          name: '默认',
          preferences: fallbackPreferences,
        ),
      );
    }
    try {
      final sp =
          await (preferencesProviderForTest ?? SharedPreferences.getInstance)();
      readStyleSelect = sp.getString('readStyleSelect') ?? _presets.first.id;
    } catch (_) {
      readStyleSelect = _presets.first.id;
      warning ??= '排版配置无法读取，已临时使用默认样式';
    }
    if (!_presets.any((p) => p.id == readStyleSelect)) {
      readStyleSelect = _presets.first.id;
    }
    _loaded = true;
  }

  ReaderPreferences _apply(ReaderPreferences base, ReaderPreferences style) =>
      ReaderPreferences.fromJson({
        ...base.toJson(),
        for (final entry in style.toJson().entries)
          if (_layoutKeys.contains(entry.key)) entry.key: entry.value,
      });

  Future<ReaderPreferences> resolve(
    String bookId,
    ReaderPreferences fallback,
  ) async {
    await load();
    final independent = book(bookId).values['independentReadStyle'];
    if (independent is Map) {
      return _apply(fallback, ReaderPreferences.fromJson(independent));
    }
    return _apply(
      fallback,
      _presets.firstWhere((p) => p.id == readStyleSelect).preferences,
    );
  }

  Future<ReaderPreferences> resolveActivePreset(
    ReaderPreferences fallback,
  ) async {
    await load();
    return _apply(
      fallback,
      _presets.firstWhere((p) => p.id == readStyleSelect).preferences,
    );
  }

  Future<void> updateActivePreset(ReaderPreferences preferences) async {
    await load();
    final index = _presets.indexWhere((p) => p.id == readStyleSelect);
    if (index < 0) return;
    _presets[index] = ReaderStylePreset(
      id: readStyleSelect,
      name: _presets[index].name,
      preferences: preferences,
    );
    await _save();
  }

  Future<void> saveForBook(String bookId, ReaderPreferences preferences) async {
    await load();
    final config = book(bookId);
    if (config.values['independentReadStyle'] is Map) {
      _books[bookId] = config.update({
        'independentReadStyle': preferences.toJson(),
        'savedIndependentReadStyle': preferences.toJson(),
      });
    } else {
      final index = _presets.indexWhere((p) => p.id == readStyleSelect);
      _presets[index] = ReaderStylePreset(
        id: readStyleSelect,
        name: _presets[index].name,
        preferences: preferences,
      );
    }
    await _save();
  }

  Future<void> updateBook(String id, Map<String, dynamic> changes) async {
    await load();
    _books[id] = book(id).update(changes);
    await _save();
  }

  Future<ReaderPreferences> setIndependent(
    String id,
    bool enabled,
    ReaderPreferences current,
  ) async {
    await load();
    final config = book(id);
    if (enabled) {
      final saved = config.values['savedIndependentReadStyle'];
      await updateBook(id, {
        'independentReadStyle': saved is Map ? saved : current.toJson(),
      });
    } else {
      await updateBook(id, {
        'savedIndependentReadStyle': config.values['independentReadStyle'],
        'independentReadStyle': null,
      });
    }
    return resolve(id, current);
  }

  Future<ReaderPreferences> select(
    String id, {
    required String bookId,
    required ReaderPreferences current,
  }) async {
    await load();
    if (!_presets.any((p) => p.id == id)) throw ArgumentError('预设不存在');
    readStyleSelect = id;
    await _save();
    return resolve(bookId, current);
  }

  Future<void> create(String name, ReaderPreferences preferences) async {
    await load();
    final label = name.trim();
    if (label.isEmpty) throw ArgumentError('名称不能为空');
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    _presets.add(
      ReaderStylePreset(id: id, name: label, preferences: preferences),
    );
    readStyleSelect = id;
    await _save();
  }

  Future<void> rename(String id, String name) async {
    final index = _presets.indexWhere((p) => p.id == id);
    if (index < 0 || name.trim().isEmpty) throw ArgumentError('名称无效');
    _presets[index] = ReaderStylePreset(
      id: id,
      name: name.trim(),
      preferences: _presets[index].preferences,
    );
    await _save();
  }

  Future<void> duplicate(String id, String name) =>
      create(name, _presets.firstWhere((p) => p.id == id).preferences);
  Future<void> delete(String id) async {
    if (_presets.length <= 1) throw StateError('至少保留一个预设');
    _presets.removeWhere((p) => p.id == id);
    if (readStyleSelect == id) readStyleSelect = _presets.first.id;
    await _save();
  }

  String exportJson({String? id}) =>
      const JsonEncoder.withIndent('  ').convert({
        'schemaVersion': 1,
        'unitSystem': 'reader-em-ticks-v1',
        'presets': _presets
            .where((p) => id == null || p.id == id)
            .map((p) => p.toJson())
            .toList(),
      });

  Future<void> importJson(String value) async {
    await load();
    final decoded = jsonDecode(value);
    final entries = decoded is List
        ? decoded
        : decoded is Map
        ? decoded['presets'] ?? [decoded]
        : null;
    if (entries is! List || entries.isEmpty) {
      throw const FormatException('没有可导入的预设');
    }
    final imported = <ReaderStylePreset>[];
    for (final raw in entries) {
      if (raw is! Map) throw const FormatException('预设必须为对象');
      final ours = raw['preferences'];
      final prefs = ours is Map
          ? ReaderPreferences.fromJson(ours)
          : _fromLegado(raw);
      imported.add(
        ReaderStylePreset(
          id: '${DateTime.now().microsecondsSinceEpoch}-${imported.length}',
          name: (raw['name'] ?? '导入预设').toString(),
          preferences: prefs,
        ),
      );
    }
    _presets.addAll(imported);
    await _save();
  }

  ReaderPreferences _fromLegado(Map raw) {
    final values = Map<String, dynamic>.from(raw);
    const backgrounds = {
      '暖色渐变.png': '暖色渐变.webp',
      '竹影之韵.png': '竹影之韵.webp',
      '灰色雾霭.png': '灰色雾霭.webp',
      '秋山书意-日间.png': '秋山书意-日间.webp',
      '秋山书意-夜间.png': '秋山书意-夜间.webp',
    };
    for (final suffix in ['', 'Night', 'EInk']) {
      final key = 'bgStr$suffix';
      final background = values[key];
      if (background is String && backgrounds.containsKey(background)) {
        values[key] = backgrounds[background];
      }
      if (values['bgType$suffix'] == 0 && background is num) {
        values[key] =
            '#${background.toInt().toUnsigned(32).toRadixString(16).padLeft(8, '0')}';
      }
    }
    final config = ReaderConfigValues(values);
    final size = config.number('textSize', 18).clamp(5, 50).toDouble();
    final weight = switch (config.integer('textBold')) {
      0 => 400,
      1 => 700,
      2 => 300,
      final value => value,
    };
    final animation = config.integer('pageAnim');
    final font = config.text('textFont');
    final reusable = Map<String, dynamic>.of(values);
    // These fields have a strong typed owner; retaining a second copy would
    // export stale values after the Flutter controls changed them.
    for (final key in [
      'name',
      'textSize',
      'textBold',
      'lineSpacingExtra',
      'letterSpacing',
      'paragraphSpacing',
      'titleSize',
      'titleMode',
      'textFont',
      'pageAnim',
      'shareLayout',
      'underlineMode',
      'darkStatusIcon',
      'darkStatusIconNight',
      'darkStatusIconEInk',
      'readFloatingFollowAppNight',
      'highlightRules',
    ]) {
      reusable.remove(key);
    }
    return ReaderPreferences(
      fontSize: size,
      fontWeight: weight,
      lineHeight: config.number('lineSpacingExtra', 12) / 10,
      letterSpacing: config.number('letterSpacing', .1),
      paragraphSpacing: config.number('paragraphSpacing', 2),
      titleSize: size + config.number('titleSize', 4),
      titleAlignment:
          ReaderTitleAlignment.values[config.integer('titleMode').clamp(0, 2)],
      horizontalPadding: config.number('paddingLeft', 16),
      verticalPadding: config.number('paddingTop', 6),
      fontPath: font,
      fontName: font.split(RegExp(r'[/\\]')).last,
      pageMode: animation == 3 ? ReaderPageMode.scroll : ReaderPageMode.paged,
      pageTurnStyle: switch (animation) {
        1 => ReaderPageTurnStyle.cover,
        2 => ReaderPageTurnStyle.slide,
        4 => ReaderPageTurnStyle.none,
        _ => ReaderPageTurnStyle.curl,
      },
      style: ReaderConfigValues({
        'paddingLeft': 16,
        'paddingRight': 16,
        'paddingTop': 6,
        'paddingBottom': 6,
        'bgType': 1,
        'bgStr': '山水画.jpg',
        'bgTypeNight': 0,
        'bgStrNight': '#000000',
        'bgTypeEInk': 0,
        'bgStrEInk': '#FFFFFF',
        'bgAlpha': 100,
        'textColor': '#3E3D3B',
        'textColorNight': '#ADADAD',
        'textColorEInk': '#000000',
        'textAccentColor': '#E53935',
        'textAccentColorNight': '#FE4D55',
        'textAccentColorEInk': '#000000',
        'paragraphIndent': '　　',
        ...reusable,
        '_unitsV1': true,
      }),
    ).normalized();
  }

  Future<void> restoreCurrent(String id) async {
    final index = _presets.indexWhere((p) => p.id == id);
    _presets[index] = ReaderStylePreset(
      id: id,
      name: _presets[index].name,
      preferences: _fromLegado(const {}),
    );
    await _save();
  }

  Future<void> restoreAll() async {
    _presets
      ..clear()
      ..add(
        ReaderStylePreset(
          id: 'default',
          name: '默认',
          preferences: _fromLegado(const {}),
        ),
      );
    readStyleSelect = 'default';
    await _save();
  }

  Future<void> _save() {
    final payload = jsonEncode({
      'schemaVersion': 1,
      'presets': _presets.map((p) => p.toJson()).toList(),
      'books': {for (final e in _books.entries) e.key: e.value.toJson()},
    });
    final select = readStyleSelect;
    final write = _pending.catchError((Object _) {}).then((_) async {
      var file = _file;
      if (file == null) {
        final directory =
            await (supportDirectoryProviderForTest ??
                getApplicationSupportDirectory)();
        file = File('${directory.path}/readConfig.json');
        _file = file;
      }
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(payload, flush: true);
      await temporary.rename(file.path);
      final sp =
          await (preferencesProviderForTest ?? SharedPreferences.getInstance)();
      if (!await sp.setString('readStyleSelect', select)) {
        throw const FileSystemException('预设选择保存失败');
      }
      warning = null;
      _loaded = true;
    });
    _pending = write;
    notifyListeners();
    return write;
  }
}
