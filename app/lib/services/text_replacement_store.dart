import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/backup_extras.dart';
import '../models/text_replacement_rule.dart';
import 'text_replacement_engine.dart';

class TextReplacementStore extends ChangeNotifier {
  static final instance = TextReplacementStore();
  static const preferenceKey = 'reader_text_replacement_v1';
  TextReplacementSnapshot _snapshot = TextReplacementSnapshot();
  TextReplacementSnapshot get snapshot => _snapshot;
  Listenable get changes => this;
  String? warning;
  bool _loadFailed = false;
  bool get loadFailed => _loadFailed;
  Future<void>? _loading;
  bool _loaded = false;
  Future<void>? _writes;

  Future<void> load() async {
    if (_loaded) return;
    try {
      await (_loading ??= _load());
      _loaded = !_loadFailed;
    } finally {
      _loading = null;
    }
  }

  Future<void> _load() async {
    _loadFailed = false;
    warning = null;
    try {
      final preferences = await SharedPreferences.getInstance();
      final text = preferences.getString(preferenceKey);
      if (text == null) return;
      final raw = jsonDecode(text);
      if (raw is! Map ||
          (raw['schemaVersion'] != 1 && raw['schemaVersion'] != 2) ||
          raw['enabled'] is! bool ||
          raw['rules'] is! List) {
        throw const FormatException('替换规则存储格式无效');
      }
      final rules = <TextReplacementRule>[];
      final ids = <String>{};
      for (final record in raw['rules'] as List) {
        try {
          final rule = TextReplacementRule.fromJson(record);
          if (!ids.add(rule.id)) {
            throw const FormatException();
          }
          rules.add(rule);
        } catch (_) {
          warning = '部分替换规则损坏，已跳过';
        }
      }
      _snapshot = TextReplacementSnapshot(
        enabled: raw['enabled'] as bool,
        rules: rules,
      );
    } catch (_) {
      _loadFailed = true;
      warning = '无法读取替换规则，已使用默认设置';
    }
  }

  Future<void> reload() async {
    _loaded = false;
    _loadFailed = false;
    warning = null;
    _loading = null;
    _snapshot = TextReplacementSnapshot(revision: _snapshot.revision + 1);
    await load();
    notifyListeners();
  }

  /// Merges missing replacement rules from [backup] (preserving local rules by id).
  /// Validates all regexes before persisting. Returns number of added rules.
  Future<int> mergeBackup(TextReplacementsBackup backup) async {
    await load();
    final existingIds = {for (final r in _snapshot.rules) r.id};
    final missing = [
      for (final r in backup.rules)
        if (existingIds.add(r.id)) r,
    ];
    if (missing.isEmpty) return 0;
    final combined = [..._snapshot.rules, ...missing];
    await save(enabled: _snapshot.enabled || backup.enabled, rules: combined);
    return missing.length;
  }

  /// Replaces the entire rule store with [backup] (used during snapshot rollback).
  Future<void> replaceForRollback(TextReplacementsBackup backup) async {
    await save(enabled: backup.enabled, rules: backup.rules);
  }

  Future<void> save({
    required bool enabled,
    required List<TextReplacementRule> rules,
  }) {
    final immutable = List<TextReplacementRule>.unmodifiable([
      for (var i = 0; i < rules.length; i++) rules[i].copyWith(order: i),
    ]);
    final next = (_writes ?? Future<void>.value()).then((_) async {
      await load();
      await TextReplacementEngine.instance.validateRules(immutable);
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(
        preferenceKey,
        jsonEncode({
          'schemaVersion': 1,
          'enabled': enabled,
          'rules': immutable.map((r) => r.toJson()).toList(),
        }),
      );
      if (!saved) throw StateError('替换规则保存失败');
      _snapshot = TextReplacementSnapshot(
        enabled: enabled,
        rules: immutable,
        revision: _snapshot.revision + 1,
      );
      _loadFailed = false;
      _loaded = true;
      warning = null;
      notifyListeners();
    });
    late final Future<void> tail;
    void clear() {
      if (identical(_writes, tail)) _writes = null;
    }

    tail = next.then<void>(
      (_) => clear(),
      onError: (Object _, StackTrace _) => clear(),
    );
    _writes = tail;
    return next;
  }

  /// Imports Legado `ReplaceRule` JSON (single object or array) or fqapp JSON.
  /// Individual rules whose regex syntax is unsupported by Dart are skipped and
  /// counted instead of failing the entire import batch.
  Future<({int imported, int updated, int skipped})> importJson(
    String rawText, {
    bool replaceExisting = false,
  }) async {
    await load();
    final decoded = TextReplacementCodec.decodeImport(rawText);
    final valid = <TextReplacementRule>[];
    var skipped = decoded.skipped;
    for (final rule in decoded.rules) {
      try {
        await TextReplacementEngine.instance.validateRule(rule);
        valid.add(rule);
      } catch (_) {
        skipped++;
      }
    }
    if (valid.isEmpty) {
      throw const FormatException('没有可导入的有效替换规则（正则语法不兼容或规则无效）');
    }
    final merged = replaceExisting
        ? <TextReplacementRule>[]
        : [..._snapshot.rules];
    final byId = <String, int>{
      for (var i = 0; i < merged.length; i++) merged[i].id: i,
    };
    var imported = 0;
    var updated = 0;
    for (final rule in valid) {
      final existingIndex = byId[rule.id];
      if (existingIndex != null) {
        merged[existingIndex] = rule;
        updated++;
      } else {
        byId[rule.id] = merged.length;
        merged.add(rule);
        imported++;
      }
    }
    final nextEnabled = decoded.enabled ?? (_snapshot.enabled || imported > 0);
    await save(enabled: nextEnabled, rules: merged);
    return (imported: imported, updated: updated, skipped: skipped);
  }

  String exportLegadoJson({String? groupFilter}) {
    final rules = groupFilter == null
        ? _snapshot.rules
        : [
            for (final rule in _snapshot.rules)
              if (rule.group == groupFilter) rule,
          ];
    return TextReplacementCodec.encodeLegadoJson(rules);
  }
}
