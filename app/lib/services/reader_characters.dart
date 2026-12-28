import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import 'reader_config_values.dart';
import 'reader_highlight_rules.dart';
import 'app_hive.dart';

@immutable
class ReaderCharacterProfile {
  ReaderCharacterProfile(Map<String, dynamic> values)
    : config = ReaderConfigValues.fromJson({...defaults, ...values});
  static const defaults = <String, dynamic>{
    'workKey': '',
    'bookName': '',
    'bookAuthor': '',
    'latestBookUrl': null,
    'characterCount': 0,
    'enabled': true,
    'createdAt': 0,
    'updatedAt': 0,
  };
  final ReaderConfigValues config;
  String get workKey => config.text('workKey');
  String get bookName => config.text('bookName');
  String get bookAuthor => config.text('bookAuthor');
  bool get enabled => config.flag('enabled', true);
  ReaderCharacterProfile copyWith(Map<String, dynamic> changes) =>
      ReaderCharacterProfile({...config.values, ...changes});
  Map<String, dynamic> toJson() => config.toJson();

  static String keyFor(String name, String author) {
    String normalize(String text) =>
        text.trim().replaceAll(RegExp(r'\s+'), ' ');
    return '${normalize(name)}\n${normalize(author).replaceFirst(RegExp(r'^作者[:：]'), '').trim()}';
  }
}

@immutable
class ReaderCharacter {
  ReaderCharacter(Map<String, dynamic> values)
    : config = ReaderConfigValues.fromJson({...defaults, ...values});
  static const defaults = <String, dynamic>{
    'id': 0,
    'workKey': '',
    'name': '',
    'gender': 'unknown',
    'roleTag': 'unknown',
    'identity': null,
    'aliasesJson': null,
    'intro': null,
    'shortIntro': null,
    'avatarUri': null,
    'portraitUri': null,
    'portraitAlbumJson': null,
    'initialPortraitTitle': null,
    'initialPortraitDescription': null,
    'suggestedPortraitStyleId': null,
    'imagePrompt': null,
    'enabled': true,
    'sortOrder': 0,
    'source': 'manual',
    'confidence': 1.0,
    'createdAt': 0,
    'updatedAt': 0,
  };
  final ReaderConfigValues config;
  int get id => config.integer('id');
  String get workKey => config.text('workKey');
  String get name => config.text('name');
  bool get enabled => config.flag('enabled', true);
  List<String> get aliases {
    try {
      final raw = jsonDecode(config.text('aliasesJson', '[]'));
      if (raw is List) {
        return raw
            .whereType<String>()
            .where((s) => s.trim().isNotEmpty)
            .toList();
      }
    } catch (_) {
      /* Legacy malformed aliases do not disable the character. */
    }
    return const [];
  }

  List<Map<String, dynamic>> get portraits {
    try {
      final raw = jsonDecode(config.text('portraitAlbumJson', '[]'));
      final items = raw is Map ? raw['images'] : raw;
      if (items is List) {
        return items
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      }
    } catch (_) {
      /* The original portrait remains available. */
    }
    return const [];
  }

  String get displayIntro => [
    'intro',
    'shortIntro',
    'identity',
  ].map(config.text).firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
  ReaderCharacter copyWith(Map<String, dynamic> changes) =>
      ReaderCharacter({...config.values, ...changes});
  Map<String, dynamic> toJson() => config.toJson();
}

class ReaderCharacterMarks {
  ReaderCharacterMarks([Map<String, dynamic> values = const {}])
    : config = ReaderConfigValues.fromJson({...defaults, ...values});
  static const defaults = <String, dynamic>{
    'mode': 'underline',
    'underlineMode': 1,
    'underlineWidth': 2.0,
    'underlineOffset': 0.0,
    'fontWeight': 700,
    'isItalic': false,
    'nightFollowDay': true,
    'textColor': null,
    'bgColor': null,
    'underlineColor': null,
    'textColorNight': null,
    'bgColorNight': null,
    'underlineColorNight': null,
    'textColorNightMode': null,
    'bgColorNightMode': null,
    'underlineColorNightMode': null,
    'tapToOpenPortrait': true,
  };
  final ReaderConfigValues config;
  String get mode => {'underline', 'bold', 'off'}.contains(config.text('mode'))
      ? config.text('mode')
      : 'underline';
  bool get opensPortrait =>
      mode != 'off' && config.flag('tapToOpenPortrait', true);
  ReaderCharacterMarks copyWith(Map<String, dynamic> changes) =>
      ReaderCharacterMarks({...config.values, ...changes});
}

/// Two entity boxes preserve profile identity, unique names and cascade delete.
/// Named Android preferences remain independent of both boxes and reader style.
class ReaderCharacterStore extends ChangeNotifier {
  static final instance = ReaderCharacterStore();
  static const _channel = MethodChannel('fqapp/reader-characters');
  Box<dynamic>? _profiles;
  Box<dynamic>? _characters;
  Future<void>? _loading;
  Future<void> _writingMarks = Future.value();
  ReaderCharacterMarks marks = ReaderCharacterMarks();
  String? activeWork;
  int revision = 0;

  Future<void> load() {
    if ((_profiles != null && !_profiles!.isOpen) ||
        (_characters != null && !_characters!.isOpen)) {
      _profiles = null;
      _characters = null;
      _loading = null;
    }
    return _loading ??= _load();
  }

  Future<File> _marksFile() async {
    final directory = await getApplicationSupportDirectory();
    return File(
      '${directory.path}${Platform.pathSeparator}read-character-marks.json',
    );
  }

  Future<void> _load() async {
    _profiles = await AppHive.openBox<dynamic>(Hive, 'bookCharacterProfiles');
    _characters = await AppHive.openBox<dynamic>(Hive, 'bookCharacters');
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final values = await _channel.invokeMapMethod<String, dynamic>(
        'loadMarks',
      );
      marks = ReaderCharacterMarks(values ?? const {});
    } else {
      final file = await _marksFile();
      if (await file.exists()) {
        marks = ReaderCharacterMarks(
          Map<String, dynamic>.from(
            jsonDecode(await file.readAsString()) as Map,
          ),
        );
      }
    }
    _changed();
  }

  List<ReaderCharacterProfile> get profiles =>
      _profiles?.values
          .whereType<Map>()
          .map((raw) => ReaderCharacterProfile(Map<String, dynamic>.from(raw)))
          .toList() ??
      const [];

  ReaderCharacterProfile? profile(String workKey) {
    final raw = _profiles?.get(workKey);
    return raw is Map
        ? ReaderCharacterProfile(Map<String, dynamic>.from(raw))
        : null;
  }

  List<ReaderCharacter> characters(String workKey) {
    final list =
        _characters?.values
            .whereType<Map>()
            .map((raw) => ReaderCharacter(Map<String, dynamic>.from(raw)))
            .where((character) => character.workKey == workKey)
            .toList() ??
        <ReaderCharacter>[];
    list.sort((a, b) {
      final order = a.config
          .integer('sortOrder')
          .compareTo(b.config.integer('sortOrder'));
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
    return list;
  }

  Future<ReaderCharacterProfile> ensureProfile({
    required String bookName,
    required String bookAuthor,
    String? latestBookUrl,
  }) async {
    await load();
    final workKey = ReaderCharacterProfile.keyFor(bookName, bookAuthor);
    final now = DateTime.now().millisecondsSinceEpoch;
    final old = profile(workKey);
    final result =
        (old ?? ReaderCharacterProfile({'workKey': workKey, 'createdAt': now}))
            .copyWith({
              'bookName': bookName.trim(),
              'bookAuthor': bookAuthor.trim(),
              'latestBookUrl':
                  latestBookUrl ?? old?.config.values['latestBookUrl'],
              'updatedAt': now,
            });
    await _profiles!.put(workKey, result.toJson());
    _changed();
    return result;
  }

  Future<void> upsertProfile(ReaderCharacterProfile value) async {
    await load();
    if (value.workKey.isEmpty) throw const FormatException('作品标识不能为空');
    await _profiles!.put(
      value.workKey,
      value.copyWith({
        'characterCount': characters(value.workKey).length,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }).toJson(),
    );
    _changed();
  }

  void setActiveWork(String? workKey) {
    if (activeWork == workKey) return;
    activeWork = workKey;
    _changed();
  }

  Future<ReaderCharacter> putCharacter(ReaderCharacter value) async {
    await load();
    if (profile(value.workKey) == null) {
      throw const FormatException('请先创建作品人物档案');
    }
    final name = value.name.trim();
    if (name.isEmpty) throw const FormatException('人物姓名不能为空');
    if (characters(
      value.workKey,
    ).any((old) => old.id != value.id && old.name == name)) {
      throw const FormatException('该作品已有同名人物');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    var id = value.id;
    if (id <= 0) {
      id =
          _characters!.values.whereType<Map>().fold<int>(
            0,
            (highest, item) => max(highest, (item['id'] as num?)?.toInt() ?? 0),
          ) +
          1;
    }
    final saved = value.copyWith({
      'id': id,
      'name': name,
      'createdAt': value.config.integer('createdAt') > 0
          ? value.config.integer('createdAt')
          : now,
      'updatedAt': now,
      'confidence': value.config.number('confidence', 1).clamp(0, 1),
      'gender':
          {'male', 'female', 'unknown'}.contains(value.config.text('gender'))
          ? value.config.text('gender')
          : 'unknown',
      'roleTag':
          {
            'male_lead',
            'female_lead',
            'important_support',
            'general_support',
            'unknown',
          }.contains(value.config.text('roleTag'))
          ? value.config.text('roleTag')
          : 'unknown',
    });
    await _characters!.put(id, saved.toJson());
    await _updateCount(value.workKey);
    _changed();
    return saved;
  }

  Future<void> deleteCharacter(ReaderCharacter value) async {
    await load();
    await _characters!.delete(value.id);
    await _updateCount(value.workKey);
    _changed();
  }

  Future<void> deleteProfile(String workKey) async {
    await load();
    await _characters!.deleteAll(
      characters(workKey).map((character) => character.id),
    );
    await _profiles!.delete(workKey);
    if (activeWork == workKey) activeWork = null;
    _changed();
  }

  Future<void> _updateCount(String workKey) async {
    final old = profile(workKey);
    if (old != null) {
      await _profiles!.put(
        workKey,
        old.copyWith({
          'characterCount': characters(workKey).length,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
        }).toJson(),
      );
    }
  }

  Future<int> importCharacters(
    String workKey,
    List<Map<String, dynamic>> candidates, {
    String source = 'ai',
  }) async {
    await load();
    var count = 0;
    for (final candidate in candidates) {
      final name = candidate['name'];
      if (name is! String || name.trim().isEmpty) continue;
      final old = characters(
        workKey,
      ).where((item) => item.name == name.trim()).firstOrNull;
      final aliases = candidate['aliases'];
      await putCharacter(
        ReaderCharacter({
          if (old != null) ...old.toJson(),
          ...candidate,
          'id': old?.id ?? 0,
          'workKey': workKey,
          'name': name.trim(),
          'source': source,
          if (aliases is List) 'aliasesJson': jsonEncode(aliases),
        }),
      );
      count++;
    }
    return count;
  }

  Future<void> saveMarks(ReaderCharacterMarks value) async {
    await load();
    final changes = value.config.toJson();
    marks = value;
    _changed();
    final request = _writingMarks.catchError((Object _) {}).then((_) async {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        await _channel.invokeMethod<void>('saveMarks', changes);
      } else {
        final file = await _marksFile();
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode(changes), flush: true);
      }
    });
    _writingMarks = request;
    await request;
  }

  int? _generatedRulesRevision;
  String? _generatedRulesKey;
  ReaderCharacterMarks? _generatedRulesMarks;
  List<ReaderHighlightRule>? _generatedRulesCache;

  List<ReaderHighlightRule> generatedRules({String? workKey}) {
    final key = workKey ?? activeWork;
    final cached = _generatedRulesCache;
    if (cached != null &&
        _generatedRulesRevision == revision &&
        _generatedRulesKey == key &&
        identical(_generatedRulesMarks, marks)) {
      return cached;
    }
    if (key == null || marks.mode == 'off' || profile(key)?.enabled != true) {
      _generatedRulesRevision = revision;
      _generatedRulesKey = key;
      _generatedRulesMarks = marks;
      return _generatedRulesCache = const [];
    }
    final rules = <ReaderHighlightRule>[];
    for (final character in characters(key).where((value) => value.enabled)) {
      final names =
          {
              character.name,
              ...character.aliases,
            }.where((name) => name.isNotEmpty).toList()
            ..sort((a, b) => b.length.compareTo(a.length));
      if (names.isEmpty) continue;
      rules.add(
        ReaderHighlightRule({
          ...marks.config.values,
          'id': 'character:${character.id}',
          'name': character.name,
          'pattern': names.map(RegExp.escape).join('|'),
          'targetScope': 2,
          '_characterMode': marks.mode,
          'fontWeight': marks.mode == 'bold'
              ? marks.config.integer('fontWeight', 700)
              : 400,
          'isItalic': marks.mode == 'bold' && marks.config.flag('isItalic'),
          'underlineMode': marks.mode == 'underline'
              ? marks.config.integer('underlineMode', 1)
              : 0,
          if (marks.mode == 'underline') 'textColor': null,
          if (marks.mode == 'underline') 'bgColor': null,
          if (marks.mode == 'underline') 'textColorNight': null,
          if (marks.mode == 'underline') 'bgColorNight': null,
        }),
      );
    }
    _generatedRulesRevision = revision;
    _generatedRulesKey = key;
    _generatedRulesMarks = marks;
    return _generatedRulesCache = List.unmodifiable(rules);
  }

  ReaderCharacter? characterAt(String text, int offset, {String? workKey}) {
    if (!marks.opensPortrait || offset < 0 || offset > text.length) return null;
    final key = workKey ?? activeWork;
    if (key == null || profile(key)?.enabled != true) return null;
    final matches = <({int length, ReaderCharacter character})>[];
    for (final character in characters(key).where((item) => item.enabled)) {
      for (final name in {character.name, ...character.aliases}) {
        if (name.isEmpty) continue;
        for (final match in RegExp(RegExp.escape(name)).allMatches(text)) {
          if (offset >= match.start && offset < match.end) {
            matches.add((length: name.length, character: character));
          }
        }
      }
    }
    matches.sort((a, b) => b.length.compareTo(a.length));
    return matches.firstOrNull?.character;
  }

  void _changed() {
    revision++;
    notifyListeners();
  }
}
