import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path_provider/path_provider.dart';

import 'reader_config_values.dart';
import 'reader_device.dart';

/// The persisted rule format also accepts exported Legado highlightRule.json.
@immutable
class ReaderHighlightRule {
  ReaderHighlightRule(Map<String, dynamic> values)
    : config = ReaderConfigValues.fromJson({...defaults, ...values});

  static const defaults = <String, dynamic>{
    'id': '',
    'name': '',
    'pattern': '',
    'sampleText': '',
    'targetScope': 0,
    'matchAcrossParagraphs': false,
    'enabled': true,
    'position': 0,
    'textColor': null,
    'bgColor': null,
    'underlineMode': 0,
    'underlineColor': null,
    'underlineWidth': 1.0,
    'underlineOffset': 2.0,
    'underlineSvgPath': null,
    'bgImage': null,
    'bgImageFit': 0,
    'bgImageScale': 1.0,
    'fontPath': null,
    'fontWeight': 400,
    'isItalic': false,
    'npLeft': 0.1,
    'npRight': 0.1,
    'npTop': 0.1,
    'npBottom': 0.1,
    'textColorNight': null,
    'bgColorNight': null,
    'underlineColorNight': null,
    'nightFollowDay': null,
    'textColorNightMode': null,
    'bgColorNightMode': null,
    'underlineColorNightMode': null,
  };

  final ReaderConfigValues config;
  String get id => config.text('id');
  String get name => config.text('name');
  String get pattern => config.text('pattern');
  bool get enabled => config.flag('enabled', true);
  int get position => config.integer('position');
  late final RegExp _compiledExpression = RegExp(pattern);
  RegExp get expression => _compiledExpression;

  int nightColorMode(String key) {
    final mode = config.values['${key}NightMode'];
    final hasColor = config.values['${key}Night'] is num;
    if (mode == null) return hasColor ? 1 : 0;
    if (mode is! num || mode < 0 || mode > 2) return 0;
    return mode == 1 && !hasColor ? 0 : mode.toInt();
  }

  bool get followsDayAtNight {
    final value = config.values['nightFollowDay'];
    return value is bool
        ? value
        : [
            'textColor',
            'bgColor',
            'underlineColor',
          ].every((key) => nightColorMode(key) == 0);
  }

  String? get validationError {
    if (pattern.isEmpty) return '请输入匹配正则表达式';
    if (pattern.length > 8192) return '正则表达式过长';
    try {
      expression;
    } on FormatException catch (error) {
      return '正则表达式无效：${error.message}';
    }
    return null;
  }

  bool appliesTo(bool title) => switch (config.integer('targetScope')) {
    1 => title,
    2 => !title,
    _ => true,
  };

  int? color(String key, bool night) {
    int? value(String field) {
      final raw = config.values[field];
      return raw is num ? raw.toInt() : null;
    }

    if (!night || followsDayAtNight) return value(key);
    final mode = nightColorMode(key);
    if (mode == 0) return value(key);
    if (mode == 2) return null;
    return value('${key}Night');
  }

  ReaderHighlightRule copyWith(Map<String, dynamic> changes) =>
      ReaderHighlightRule({...config.values, ...changes});

  ReaderHighlightRule normalized() => copyWith({
    'targetScope': config.integer('targetScope').clamp(0, 2),
    'position': max(0, position),
    'underlineMode': config.integer('underlineMode').clamp(0, 5),
    'underlineWidth': config.number('underlineWidth', 1).clamp(.1, 10),
    'underlineOffset': config.number('underlineOffset', 2).clamp(0, 20),
    'bgImageFit': config.integer('bgImageFit').clamp(0, 3),
    'bgImageScale': config.number('bgImageScale', 1).clamp(.1, 5),
    'fontWeight': config.integer('fontWeight', 400).clamp(100, 900),
    for (final key in ['npLeft', 'npRight', 'npTop', 'npBottom'])
      key: config.number(key, .1).clamp(0, .5),
    for (final key in ['textColor', 'bgColor', 'underlineColor'])
      if (config.values['${key}NightMode'] != null)
        '${key}NightMode': nightColorMode(key),
  });

  Map<String, dynamic> toJson() => {
    for (final key in defaults.keys) key: config.values[key],
  };
}

/// Owns the rule document and decoded assets; preferences only own rule links.
class ReaderHighlightRuleStore extends ChangeNotifier {
  static final instance = ReaderHighlightRuleStore();
  final List<ReaderHighlightRule> _rules = [];
  final Map<String, ui.Image> _images = {};
  final Map<String, PictureInfo> _pictures = {};
  final Map<String, String> _fonts = {};
  final Map<String, String> _assetErrors = {};
  final Set<String> _pendingAssets = {};
  Future<void>? _loading;
  Future<void> _writing = Future.value();
  int revision = 0;

  List<ReaderHighlightRule> get rules => List.unmodifiable(_rules);
  Map<String, String> get assetErrors => Map.unmodifiable(_assetErrors);
  ui.Image? image(String path) => _images[path];
  PictureInfo? svgPicture(String path, {double width = 1}) =>
      _pictures[_svgKey(path, width)];
  String? fontFamily(String path) => _fonts[path];

  static String _svgKey(String path, double width) => '$width:$path';

  Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}${Platform.pathSeparator}highlightRule.json');
  }

  Future<void> load() =>
      _loading ??= _load().catchError((Object error, StackTrace stack) {
        _loading = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> _load() async {
    final file = await _file();
    if (await file.exists()) {
      final decoded = _decode(await file.readAsString());
      _rules
        ..clear()
        ..addAll(decoded);
    }
    await _prepareAssets();
    _changed();
  }

  List<ReaderHighlightRule> effective(ReaderConfigValues style) {
    final linked = style.strings('linkedHighlightRuleIds').toSet();
    return _rules
        .where(
          (rule) =>
              rule.enabled &&
              (!style.flag('useLinkedHighlightRules') ||
                  linked.contains(rule.id)),
        )
        .toList();
  }

  Future<void> upsert(ReaderHighlightRule rule) async {
    await load();
    final error = rule.validationError;
    if (error != null) throw FormatException(error);
    final normalized = rule.normalized();
    final index = _rules.indexWhere((item) => item.id == normalized.id);
    if (index < 0) {
      _rules.add(
        normalized.copyWith({
          'id': normalized.id.isEmpty ? newId() : normalized.id,
          'position': _rules.length,
        }),
      );
    } else {
      _rules[index] = normalized;
    }
    await _persist();
  }

  Future<void> delete(String id) async {
    await load();
    _rules.removeWhere((rule) => rule.id == id);
    await _persist();
  }

  Future<void> move(String id, int direction) async {
    await load();
    final from = _rules.indexWhere((rule) => rule.id == id);
    if (from < 0) return;
    final to = (from + direction).clamp(0, _rules.length - 1);
    if (to == from) return;
    _rules.insert(to, _rules.removeAt(from));
    await _persist();
  }

  static String newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';

  List<ReaderHighlightRule> _decode(String source) {
    final raw = jsonDecode(source);
    final list = raw is List
        ? raw
        : raw is Map
        ? raw['highlightRules']
        : null;
    if (list is! List) throw const FormatException('需要高亮规则 JSON 数组');
    if (list.length > 500) throw const FormatException('最多导入500条规则');
    final result = <ReaderHighlightRule>[];
    final ids = <String>{};
    for (final value in list) {
      if (value is! Map) throw const FormatException('规则必须是JSON对象');
      var rule = ReaderHighlightRule(
        Map<String, dynamic>.from(value),
      ).normalized();
      final error = rule.validationError;
      if (error != null) throw FormatException('${rule.name}：$error');
      if (rule.id.isEmpty || !ids.add(rule.id)) {
        rule = rule.copyWith({'id': newId()});
        ids.add(rule.id);
      }
      result.add(rule);
    }
    result.sort((a, b) => a.position.compareTo(b.position));
    return result;
  }

  Future<int> importJson(String source) async {
    await load();
    final imported = _decode(source);
    for (final rule in imported) {
      final index = _rules.indexWhere((old) => old.id == rule.id);
      if (index < 0) {
        _rules.add(rule);
      } else {
        _rules[index] = rule;
      }
    }
    await _persist();
    return imported.length;
  }

  String exportJson() => const JsonEncoder.withIndent(
    '  ',
  ).convert(_rules.map((rule) => rule.toJson()).toList());

  Future<void> _persist() async {
    for (var i = 0; i < _rules.length; i++) {
      _rules[i] = _rules[i].copyWith({'position': i});
    }
    final source = exportJson();
    final request = _writing.catchError((Object _) {}).then((_) async {
      final file = await _file();
      await file.parent.create(recursive: true);
      final staging = File('${file.path}.tmp');
      await staging.writeAsString(source, flush: true);
      await staging.rename(file.path);
    });
    _writing = request;
    await request;
    await _prepareAssets();
    _changed();
  }

  Future<void>? _preparing;

  Future<void> _prepareAssets() {
    // A layout can first access the singleton in a different zone from the
    // one that loads assets. Chain only overlapping work, never an idle Future.
    Future<void> prepare() => _prepareSnapshot(List.of(_rules));
    final previous = _preparing;
    final next = previous == null
        ? prepare()
        : previous.catchError((Object _) {}).then((_) => prepare());
    _preparing = next;
    return next.whenComplete(() {
      if (identical(_preparing, next)) _preparing = null;
    });
  }

  Future<void> _prepareSnapshot(List<ReaderHighlightRule> rules) async {
    final activeAssets = <String>{};
    for (final rule in rules) {
      if (!rule.enabled) continue;
      final font = rule.config.text('fontPath');
      if (font.isNotEmpty) activeAssets.add('font:$font');
      if (font.isNotEmpty &&
          !_fonts.containsKey(font) &&
          _pendingAssets.add('font:$font')) {
        try {
          final family = await ReaderFonts.load(font);
          if (family == null) throw const FormatException('字体文件不可读取');
          _fonts[font] = family;
          _assetErrors.remove('font:$font');
        } catch (error) {
          _assetErrors['font:$font'] = '字体 $font：$error';
        } finally {
          _pendingAssets.remove('font:$font');
        }
      }
      final imagePath = rule.config.text('bgImage');
      if (imagePath.isNotEmpty) activeAssets.add('image:$imagePath');
      if (imagePath.isNotEmpty &&
          !_images.containsKey(imagePath) &&
          _pendingAssets.add('image:$imagePath')) {
        try {
          final bytes = await File(imagePath).readAsBytes();
          final codec = await ui.instantiateImageCodecWithSize(
            await ui.ImmutableBuffer.fromUint8List(bytes),
            getTargetSize: (width, height) {
              if (max(width, height) <= 2048) return ui.TargetImageSize();
              return width >= height
                  ? ui.TargetImageSize(width: 2048)
                  : ui.TargetImageSize(height: 2048);
            },
          );
          try {
            _images[imagePath] = (await codec.getNextFrame()).image;
          } finally {
            codec.dispose();
          }
          _assetErrors.remove('image:$imagePath');
        } catch (error) {
          _assetErrors['image:$imagePath'] = '背景图片 $imagePath：$error';
        } finally {
          _pendingAssets.remove('image:$imagePath');
        }
      }
      final path = rule.config.text('underlineSvgPath');
      final width = rule.config.number('underlineWidth', 1).clamp(.1, 10.0);
      final svgKey = _svgKey(path, width);
      if (path.isNotEmpty) activeAssets.add('svg:$svgKey');
      if (path.isNotEmpty &&
          !_pictures.containsKey(svgKey) &&
          _pendingAssets.add('svg:$svgKey')) {
        try {
          final escaped = const HtmlEscape(
            HtmlEscapeMode.attribute,
          ).convert(path);
          final picture = await vg.loadPicture(
            SvgStringLoader(
              '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">'
              '<path d="$escaped" fill="none" stroke="black" stroke-width="$width"/></svg>',
            ),
            null,
          );
          _pictures[svgKey] = picture;
          _assetErrors.remove('svg:$svgKey');
        } catch (error) {
          _assetErrors['svg:$svgKey'] = 'SVG路径 $path：$error';
        } finally {
          _pendingAssets.remove('svg:$svgKey');
        }
      }
    }
    _images.removeWhere((path, image) {
      if (activeAssets.contains('image:$path')) return false;
      image.dispose();
      return true;
    });
    _pictures.removeWhere((key, picture) {
      if (activeAssets.contains('svg:$key')) return false;
      picture.picture.dispose();
      return true;
    });
    _assetErrors.removeWhere((key, _) => !activeAssets.contains(key));
  }

  Future<void> retryAssets() async {
    await load();
    await _prepareAssets();
    _changed();
  }

  void _changed() {
    revision++;
    notifyListeners();
  }
}
