import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/txt_toc_rule.dart';
import 'txt_toc_splitter.dart';

/// Persists built-in and user-defined TXT TOC chapter splitting rules.
class TxtTocRuleStore extends ChangeNotifier {
  static final instance = TxtTocRuleStore();
  static const preferenceKey = 'local_txt_toc_rules_v1';
  static const maxRules = 120;

  List<TxtTocRule> _rules = List.unmodifiable(TxtTocRule.builtInRules);
  String _defaultRuleId = TxtTocRule.autoRuleId;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void>? _writes;

  List<TxtTocRule> get rules => _rules;
  String get defaultRuleId => _defaultRuleId;
  List<TxtTocRule> get enabledRules => List.unmodifiable([
    for (final r in _rules)
      if (r.enable) r,
  ]);

  TxtTocRule? ruleById(String? id) {
    if (id == null || id.isEmpty || id == TxtTocRule.autoRuleId) return null;
    for (final r in _rules) {
      if (r.id == id) return r;
    }
    return null;
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      await (_loading ??= _load());
      _loaded = true;
    } finally {
      _loading = null;
    }
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final text = prefs.getString(preferenceKey);
      if (text == null) {
        _rules = List.unmodifiable(TxtTocRule.builtInRules);
        _defaultRuleId = TxtTocRule.autoRuleId;
        return;
      }
      final raw = jsonDecode(text);
      if (raw is! Map || raw['schemaVersion'] != 1 || raw['rules'] is! List) {
        return;
      }
      final parsed = <TxtTocRule>[];
      final seen = <String>{};
      for (final item in raw['rules'] as List) {
        try {
          final rule = TxtTocRule.fromJson(item);
          if (parsed.length >= maxRules || !seen.add(rule.id)) continue;
          parsed.add(rule);
        } catch (_) {}
      }
      // Guarantee all built-in rules remain available after upgrades.
      for (final builtIn in TxtTocRule.builtInRules) {
        if (seen.add(builtIn.id)) {
          parsed.add(builtIn);
        }
      }
      _rules = List.unmodifiable(parsed);
      final savedDefault = raw['defaultRuleId'];
      _defaultRuleId = savedDefault is String && savedDefault.isNotEmpty
          ? savedDefault
          : TxtTocRule.autoRuleId;
    } catch (_) {
      _rules = List.unmodifiable(TxtTocRule.builtInRules);
      _defaultRuleId = TxtTocRule.autoRuleId;
    }
  }

  Future<void> save({required List<TxtTocRule> rules, String? defaultRuleId}) {
    final immutable = List<TxtTocRule>.unmodifiable([
      for (var i = 0; i < rules.length; i++) rules[i].copyWith(serialNumber: i),
    ]);
    final nextDefault = defaultRuleId ?? _defaultRuleId;
    final next = (_writes ?? Future<void>.value()).then((_) async {
      await load();
      if (immutable.length > maxRules) {
        throw const FormatException('最多保存 $maxRules 条 TXT 目录规则');
      }
      final ids = <String>{};
      for (final rule in immutable) {
        rule.validateStructure();
        if (!ids.add(rule.id)) throw const FormatException('规则 ID 重复');
        await TxtTocSplitter.validatePattern(rule.rule);
      }
      final prefs = await SharedPreferences.getInstance();
      final ok = await prefs.setString(
        preferenceKey,
        jsonEncode({
          'schemaVersion': 1,
          'defaultRuleId': nextDefault,
          'rules': [for (final r in immutable) r.toJson()],
        }),
      );
      if (!ok) throw StateError('TXT 目录规则保存失败');
      _rules = immutable;
      _defaultRuleId = nextDefault;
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

  Future<void> resetDefaults() => save(
    rules: TxtTocRule.builtInRules,
    defaultRuleId: TxtTocRule.autoRuleId,
  );

  Future<({int imported, int updated, int skipped})> importLegadoJson(
    String rawText,
  ) async {
    await load();
    final decoded = TxtTocRuleCodec.decodeImport(rawText);
    final valid = <TxtTocRule>[];
    var skipped = decoded.skipped;
    for (final rule in decoded.rules) {
      try {
        await TxtTocSplitter.validatePattern(rule.rule);
        valid.add(rule);
      } catch (_) {
        skipped++;
      }
    }
    if (valid.isEmpty) {
      throw const FormatException('没有可导入的有效目录规则');
    }
    final merged = [..._rules];
    final byId = <String, int>{
      for (var i = 0; i < merged.length; i++) merged[i].id: i,
    };
    var imported = 0;
    var updated = 0;
    for (final rule in valid) {
      final existing = byId[rule.id];
      if (existing != null) {
        merged[existing] = rule.copyWith(builtIn: merged[existing].builtIn);
        updated++;
      } else if (merged.length < maxRules) {
        byId[rule.id] = merged.length;
        merged.add(rule);
        imported++;
      } else {
        skipped++;
      }
    }
    await save(rules: merged);
    return (imported: imported, updated: updated, skipped: skipped);
  }

  String exportLegadoJson() => TxtTocRuleCodec.encodeLegadoJson(_rules);
}
