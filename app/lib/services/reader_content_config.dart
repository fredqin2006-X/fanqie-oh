import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chapter_text_formatter.dart';
import 'reader_config_values.dart';
import 'text_replacement_engine.dart';

class ReaderContentConfig {
  static const preferenceKey = 'reader_content_v1';
  static ReaderConfigValues global = const ReaderConfigValues();
  static Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    final json = sp.getString(preferenceKey);
    global = json == null
        ? const ReaderConfigValues()
        : ReaderConfigValues.fromJson(jsonDecode(json));
    await ReaderChineseConverter.load();
  }

  static Future<void> saveGlobal(Map<String, dynamic> changes) async {
    final next = global.update(changes);
    final sp = await SharedPreferences.getInstance();
    if (!await sp.setString(preferenceKey, jsonEncode(next.toJson()))) {
      throw StateError('内容偏好保存失败');
    }
    global = next;
  }

  static TextReplacementResult transformReplacement(
    TextReplacementResult result,
    ReaderConfigValues book,
  ) {
    final mode = global.integer('chineseConverterType');
    if (mode == 0 && !book.flag('reSegment')) return result;
    final blocks = <ChapterBlock>[];
    final maps = <int, TextOffsetMap>{...result.paragraphMaps};
    for (var i = 0; i < result.content.blocks.length; i++) {
      final block = result.content.blocks[i];
      if (block is! ChapterParagraph) {
        blocks.add(block);
        continue;
      }
      final converted = ReaderChineseConverter.convertMapped(block.text, mode);
      var text = converted.$1;
      var map = converted.$2;
      if (book.flag('reSegment')) {
        final out = StringBuffer();
        final edits =
            <({int start, int end, int outputStart, int outputEnd})>[];
        var cursor = 0;
        for (final match in RegExp(
          r'([。！？!?][”」』]?)\s*(?=[^\n])',
        ).allMatches(text)) {
          out.write(text.substring(cursor, match.start));
          final outputStart = out.length;
          out.write('${match[1]}\n');
          edits.add((
            start: match.start,
            end: match.end,
            outputStart: outputStart,
            outputEnd: out.length,
          ));
          cursor = match.end;
        }
        out.write(text.substring(cursor));
        map = map.followedBy(
          TextOffsetMap.fromSegments(text.length, out.length, edits),
        );
        text = out.toString();
      }
      maps[i] = (maps[i] ?? TextOffsetMap.identity(block.text.length))
          .followedBy(map);
      blocks.add(
        ChapterParagraph(
          text,
          paraIndex: block.paraIndex,
          startMs: block.startMs,
          isImageCaption: block.isImageCaption,
        ),
      );
    }
    String? displayTitle = result.displayTitle;
    TextOffsetMap? titleMap = result.titleMap;
    if (mode != 0 && displayTitle != null) {
      final convertedTitle = ReaderChineseConverter.convertMapped(
        displayTitle,
        mode,
      );
      displayTitle = convertedTitle.$1;
      titleMap =
          (titleMap ?? TextOffsetMap.identity(result.displayTitle!.length))
              .followedBy(convertedTitle.$2);
    }
    return TextReplacementResult(
      source: result.source,
      content: ChapterContent(
        blocks: blocks,
        legacyText: result.content.legacyText,
        illustrationsChecked: result.content.illustrationsChecked,
        paragraphIdsChecked: result.content.paragraphIdsChecked,
        timelineChecked: result.content.timelineChecked,
        blockTypesChecked: result.content.blockTypesChecked,
      ),
      snapshotRevision: result.snapshotRevision,
      paragraphMaps: maps,
      displayTitle: displayTitle,
      titleMap: titleMap,
      error: result.error,
    );
  }
}

class _ConversionNode {
  final children = <int, _ConversionNode>{};
  String? output;
}

class ReaderChineseConverter {
  static final _tries = <int, _ConversionNode>{};
  static Future<void>? _loading;
  static const _excludedT2s =
      '''槃 划槳 列根 雪梨 雪糕 多士 起司 芝士 沙芬 母音 华乐 民乐 晶元 晶片 映像 明覆 明瞭 新力 新喻 零錢 零钱 離線 碟片 模組 桌球 案頭 機車 電漿 鳳梨 魔戒 載入 菲林 整合 變數 解碼 散钱 插水 房屋 房价 快取 德士 建立 常式 席丹 布殊 布希 巴哈 巨集 夜学 向量 半形 加彭 列印 函式 全形 光碟 介面 乳酪 沈船 永珍 演化 牛油 相容 磁碟 規則 酵素 雷根 饭盒 路易斯 非同步 出租车 周杰倫 马铃薯 馬鈴薯 機械人 電單車 電扶梯 音效卡 飆車族 點陣圖 個入球 顆進球 沃尓沃 晶片集 斯瓦巴 斜角巷 战列舰 快速面 希特拉 太空梭 吐瓦魯 吉布堤 吉布地 史太林 南冰洋 区域网 波札那 解析度 酷洛米 金夏沙 魔獸紀元 高空彈跳 铁达尼号 太空战士 埃及妖后 吉里巴斯 附加元件 魔鬼終結者 純文字檔案 奇幻魔法Melody 列支敦斯登''';
  static bool get isLoaded => _tries.containsKey(2);
  static bool isLoadedFor(int mode) => _tries.containsKey(mode);
  static Future<void> load() =>
      _loading ??= _load().catchError((Object error, StackTrace stack) {
        _loading = null;
        Error.throwWithStackTrace(error, stack);
      });

  static _ConversionNode _buildTrie(String raw, {bool excludeT2s = false}) {
    final root = _ConversionNode();
    void insert(String key, String output) {
      var node = root;
      for (final unit in key.codeUnits) {
        node = node.children.putIfAbsent(unit, _ConversionNode.new);
      }
      node.output = output;
    }

    for (final line in const LineSplitter().convert(raw)) {
      final equal = line.indexOf('=');
      if (equal > 0) {
        insert(
          line.substring(0, equal),
          line.substring(equal + 1).split(' ').first,
        );
      }
    }
    if (excludeT2s) {
      for (final word in _excludedT2s.split(' ')) {
        insert(word, word);
      }
    }
    return root;
  }

  static Future<void> _load() async {
    for (final entry in {1: 't2s', 2: 's2t'}.entries) {
      final raw = await rootBundle.loadString(
        'assets/reader/chinese/${entry.value}.txt',
      );
      _tries[entry.key] = _buildTrie(raw, excludeT2s: entry.key == 1);
    }
  }

  @visibleForTesting
  static void loadTableForTest(int mode, String raw) {
    _tries[mode] = _buildTrie(raw, excludeT2s: mode == 1);
  }

  @visibleForTesting
  static void resetForTest() {
    _tries.clear();
    _loading = null;
  }

  static String convert(String text, int mode) {
    return convertMapped(text, mode).$1;
  }

  static (String, TextOffsetMap) convertMapped(String text, int mode) {
    final root = _tries[mode];
    if (root == null) return (text, TextOffsetMap.identity(text.length));
    final output = StringBuffer();
    final edits = <({int start, int end, int outputStart, int outputEnd})>[];
    for (var cursor = 0; cursor < text.length;) {
      var node = root;
      String? match;
      var end = cursor;
      for (var probe = cursor; probe < text.length; probe++) {
        final next = node.children[text.codeUnitAt(probe)];
        if (next == null) break;
        node = next;
        if (node.output != null) {
          match = node.output;
          end = probe + 1;
        }
      }
      if (match == null) {
        output.write(text[cursor++]);
      } else {
        final start = output.length;
        output.write(match);
        if (match != text.substring(cursor, end)) {
          edits.add((
            start: cursor,
            end: end,
            outputStart: start,
            outputEnd: output.length,
          ));
        }
        cursor = end;
      }
    }
    return (
      output.toString(),
      TextOffsetMap.fromSegments(text.length, output.length, edits),
    );
  }
}

class ReaderEpubLayoutPreferences {
  static const flags = [
    'publisher',
    'font',
    'size',
    'color',
    'decoration',
    'paragraph',
    'title',
    'initial',
  ];
  // Saved layout configuration version. Version 1 stored only the eight
  // switches, with every value true as the implicit default. Version 2 marks
  // the new default explicitly so an intentional "keep publisher layout"
  // choice stays distinguishable from the old implicit default.
  static const version = 2;
  static const defaults = ReaderConfigValues({
    'publisher': false,
    'font': true,
    'size': true,
    'color': true,
    'decoration': true,
    'paragraph': true,
    'title': true,
    'initial': true,
  });
  static bool defaultFlag(String flag) => defaults.flag(flag, true);
  static String key(String bookUrl) =>
      'epubLayout.${sha256.convert(utf8.encode(bookUrl))}';
  static Future<ReaderConfigValues> load(String bookUrl) async {
    final sp = await SharedPreferences.getInstance();
    final json = sp.getString(key(bookUrl));
    if (json == null) return defaults;
    final decoded = jsonDecode(json);
    final value = ReaderConfigValues.fromJson(decoded);
    if (decoded is Map && decoded['version'] == version) return value;
    // Legacy preview builds defaulted every switch to true, which silently
    // kept the publisher layout and ignored the app typography settings.
    // Migrate that untouched shape to app typography; any deliberate mix of
    // switches is preserved as-is.
    final untouchedLegacy = flags.every((flag) => value.flag(flag, true));
    return untouchedLegacy ? defaults : value;
  }

  static Future<void> save(String bookUrl, ReaderConfigValues value) async {
    final sp = await SharedPreferences.getInstance();
    if (!await sp.setString(
      key(bookUrl),
      jsonEncode({
        'version': version,
        for (final flag in flags) flag: value.flag(flag, defaultFlag(flag)),
      }),
    )) {
      throw StateError('EPUB设置保存失败');
    }
  }

  static Future<void> reset(String bookUrl) async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(key(bookUrl));
  }
}
