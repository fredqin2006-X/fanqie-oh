import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'legado_http_tts_rule.dart';

/// Persisted user-defined HTTP speech rules and the currently selected source.
class LegadoHttpTtsStore extends ChangeNotifier {
  LegadoHttpTtsStore._();

  static final instance = LegadoHttpTtsStore._();
  static const _rulesKey = 'legado_http_tts_rules_v1';
  static const _selectedKey = 'legado_http_tts_selected_v1';

  List<LegadoHttpTtsRule> _rules = const [];
  String? _selectedId;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();

  List<LegadoHttpTtsRule> get rules => _rules;
  String? get selectedId => _selectedId;
  bool get hasRules => _rules.isNotEmpty;

  LegadoHttpTtsRule? get selectedRule {
    final id = _selectedId;
    if (id == null) return null;
    for (final rule in _rules) {
      if (rule.id == id) return rule;
    }
    return null;
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_rulesKey);
      final parsed = <LegadoHttpTtsRule>[];
      if (raw != null && raw.isNotEmpty) {
        final values = jsonDecode(raw);
        if (values is List) {
          for (final value in values) {
            if (value is Map) {
              try {
                parsed.add(LegadoHttpTtsRule.fromJson(value));
              } on FormatException {
                // One malformed saved rule must not hide the remaining rules.
              }
            }
          }
        }
      }
      _rules = List.unmodifiable(parsed);
      final selected = preferences.getString(_selectedKey);
      _selectedId = _rules.any((rule) => rule.id == selected)
          ? selected
          : _rules.firstOrNull?.id;
      _loaded = true;
    } catch (_) {
      _rules = const [];
      _selectedId = null;
      _loaded = true;
    } finally {
      _loading = null;
      notifyListeners();
    }
  }

  Future<void> saveRule(LegadoHttpTtsRule rule) async {
    await load();
    rule.validate();
    final next = [
      for (final existing in _rules)
        if (existing.id != rule.id) existing,
      rule,
    ];
    await _persist(next, selectedId: _selectedId ?? rule.id);
  }

  /// Merge imports by ID; existing records keep their order and selection.
  Future<void> importRules(List<LegadoHttpTtsRule> imported) async {
    await load();
    final next = [..._rules];
    for (final rule in imported) {
      rule.validate();
      final index = next.indexWhere((existing) => existing.id == rule.id);
      if (index < 0) {
        next.add(rule);
      } else {
        next[index] = rule;
      }
    }
    await _persist(next, selectedId: _selectedId ?? next.firstOrNull?.id);
  }

  Future<void> select(String id) async {
    await load();
    if (!_rules.any((rule) => rule.id == id)) {
      throw const FormatException('找不到所选 HTTP 朗读规则');
    }
    await _persist(_rules, selectedId: id);
  }

  Future<void> delete(String id) async {
    await load();
    final next = _rules.where((rule) => rule.id != id).toList();
    final nextSelected = _selectedId == id ? next.firstOrNull?.id : _selectedId;
    await _persist(next, selectedId: nextSelected);
  }

  Future<void> _persist(
    List<LegadoHttpTtsRule> next, {
    required String? selectedId,
  }) {
    final write = _writes.then((_) async {
      final preferences = await SharedPreferences.getInstance();
      final encoded = jsonEncode([for (final rule in next) rule.toJson()]);
      if (!await preferences.setString(_rulesKey, encoded)) {
        throw StateError('HTTP 朗读规则保存失败');
      }
      if (selectedId == null) {
        await preferences.remove(_selectedKey);
      } else if (!await preferences.setString(_selectedKey, selectedId)) {
        throw StateError('HTTP 朗读默认规则保存失败');
      }
      _rules = List.unmodifiable(next);
      _selectedId = selectedId;
      _loaded = true;
      notifyListeners();
    });
    _writes = write.catchError((Object _) {});
    return write;
  }

  @visibleForTesting
  void resetForTest() {
    _rules = const [];
    _selectedId = null;
    _loaded = false;
    _loading = null;
    _writes = Future<void>.value();
  }
}
