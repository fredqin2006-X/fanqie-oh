import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Which text pipeline is executing text replacement rules.
enum TextReplacementTarget { content, title, tts }

/// Book metadata used to evaluate Legado `scope` and `excludeScope` filters.
@immutable
class TextReplacementContext {
  const TextReplacementContext({
    this.bookId = '',
    this.bookTitle = '',
    this.bookSource = '',
    this.bookAuthor = '',
  });

  static const empty = TextReplacementContext();

  final String bookId;
  final String bookTitle;
  final String bookSource;
  final String bookAuthor;

  bool get isEmpty =>
      bookId.trim().isEmpty &&
      bookTitle.trim().isEmpty &&
      bookSource.trim().isEmpty &&
      bookAuthor.trim().isEmpty;

  String get cacheKey =>
      '$bookId\u0000$bookTitle\u0000$bookSource\u0000$bookAuthor';

  List<String> get _candidates {
    final values = <String>{};
    void add(String raw) {
      final trimmed = raw.trim().toLowerCase();
      if (trimmed.isNotEmpty) values.add(trimmed);
    }

    add(bookId);
    final colon = bookId.indexOf(':');
    if (colon >= 0 && colon + 1 < bookId.length) {
      add(bookId.substring(colon + 1));
    }
    add(bookTitle);
    add(bookSource);
    add(bookAuthor);
    final src = bookSource.trim().toLowerCase();
    if (src == 'fanqie') {
      values.add('fanqienovel.com');
      if (bookId.trim().isNotEmpty) {
        values.add(
          'https://fanqienovel.com/page/${bookId.trim().toLowerCase()}',
        );
      }
    } else if (src == 'shuqi') {
      values.add('shuqi.com');
    }
    return values.toList(growable: false);
  }

  @override
  bool operator ==(Object other) =>
      other is TextReplacementContext &&
      other.bookId == bookId &&
      other.bookTitle == bookTitle &&
      other.bookSource == bookSource &&
      other.bookAuthor == bookAuthor;

  @override
  int get hashCode => Object.hash(bookId, bookTitle, bookSource, bookAuthor);
}

@immutable
class TextReplacementRule {
  const TextReplacementRule({
    required this.id,
    this.name = '',
    this.group = '',
    required this.pattern,
    required this.replacement,
    this.scope = '',
    this.excludeScope = '',
    this.scopeTitle = false,
    this.scopeContent = true,
    this.scopeTts = true,
    this.crossParagraph = false,
    this.isRegex = false,
    this.enabled = true,
    this.timeoutMillisecond = defaultTimeoutMillisecond,
    this.order = 0,
  });

  static const defaultTimeoutMillisecond = 3000;
  static const minTimeoutMillisecond = 100;
  static const maxTimeoutMillisecond = 30000;

  final String id;
  final String name;
  final String group;
  final String pattern;
  final String replacement;
  final String scope;
  final String excludeScope;
  final bool scopeTitle;
  final bool scopeContent;
  final bool scopeTts;
  final bool crossParagraph;
  final bool isRegex;
  final bool enabled;
  final int timeoutMillisecond;
  final int order;

  String get displayName => name.trim().isNotEmpty ? name.trim() : pattern;

  TextReplacementRule copyWith({
    String? id,
    String? name,
    String? group,
    String? pattern,
    String? replacement,
    String? scope,
    String? excludeScope,
    bool? scopeTitle,
    bool? scopeContent,
    bool? scopeTts,
    bool? crossParagraph,
    bool? isRegex,
    bool? enabled,
    int? timeoutMillisecond,
    int? order,
  }) => TextReplacementRule(
    id: id ?? this.id,
    name: name ?? this.name,
    group: group ?? this.group,
    pattern: pattern ?? this.pattern,
    replacement: replacement ?? this.replacement,
    scope: scope ?? this.scope,
    excludeScope: excludeScope ?? this.excludeScope,
    scopeTitle: scopeTitle ?? this.scopeTitle,
    scopeContent: scopeContent ?? this.scopeContent,
    scopeTts: scopeTts ?? this.scopeTts,
    crossParagraph: crossParagraph ?? this.crossParagraph,
    isRegex: isRegex ?? this.isRegex,
    enabled: enabled ?? this.enabled,
    timeoutMillisecond: timeoutMillisecond ?? this.timeoutMillisecond,
    order: order ?? this.order,
  );

  bool appliesToTarget(TextReplacementTarget target) => switch (target) {
    TextReplacementTarget.content => scopeContent,
    TextReplacementTarget.title => scopeTitle,
    TextReplacementTarget.tts => scopeTts,
  };

  bool matchesContext(TextReplacementContext? context) {
    final includeTokens = _splitScope(scope);
    final excludeTokens = _splitScope(excludeScope);
    if (context == null || context.isEmpty) {
      return includeTokens.isEmpty;
    }
    final candidates = context._candidates;
    if (excludeTokens.isNotEmpty &&
        _anyScopeMatches(excludeTokens, candidates)) {
      return false;
    }
    if (includeTokens.isEmpty) return true;
    return _anyScopeMatches(includeTokens, candidates);
  }

  static List<String> _splitScope(String raw) => raw
      .split(RegExp(r'[,，;；\r\n]+'))
      .map((item) => item.trim().toLowerCase())
      .where((item) => item.isNotEmpty)
      .toList(growable: false);

  static bool _anyScopeMatches(List<String> tokens, List<String> candidates) {
    for (final token in tokens) {
      final urlLike = token.contains('.') || token.contains('/');
      for (final candidate in candidates) {
        if (candidate == token) return true;
        if (urlLike &&
            (candidate.contains(token) || token.contains(candidate))) {
          return true;
        }
      }
    }
    return false;
  }

  Map<String, Object> toJson() => {
    'id': id,
    if (name.isNotEmpty) 'name': name,
    if (group.isNotEmpty) 'group': group,
    'pattern': pattern,
    'replacement': replacement,
    if (scope.isNotEmpty) 'scope': scope,
    if (excludeScope.isNotEmpty) 'excludeScope': excludeScope,
    if (scopeTitle) 'scopeTitle': scopeTitle,
    if (!scopeContent) 'scopeContent': scopeContent,
    if (scopeTts != scopeContent) 'scopeTts': scopeTts,
    if (crossParagraph) 'crossParagraph': crossParagraph,
    'isRegex': isRegex,
    'enabled': enabled,
    if (timeoutMillisecond != defaultTimeoutMillisecond)
      'timeoutMillisecond': timeoutMillisecond,
    if (order != 0) 'order': order,
  };

  /// Exports a standard Legado `ReplaceRule` JSON object. Uses numeric int64
  /// `id` and `isEnabled` for direct Legado compatibility while carrying fqapp
  /// extension keys (`scopeTts`, `crossParagraph`, optional `fqId`).
  Map<String, Object> toLegadoJson({int? orderIndex}) {
    final numericId = int.tryParse(id);
    return {
      'id': numericId ?? _stableLegadoId(id),
      if (numericId == null) 'fqId': id,
      'name': displayName,
      'group': group,
      'pattern': pattern,
      'replacement': replacement,
      'scope': scope,
      'scopeTitle': scopeTitle,
      'scopeContent': scopeContent,
      'excludeScope': excludeScope,
      'isEnabled': enabled,
      'isRegex': isRegex,
      'timeoutMillisecond': timeoutMillisecond,
      'order': orderIndex ?? order,
      'scopeTts': scopeTts,
      'crossParagraph': crossParagraph,
    };
  }

  static int _stableLegadoId(String raw) {
    var hash = 0x811c9dc5;
    for (final unit in raw.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash == 0 ? 1 : hash;
  }

  /// Parses either fqapp v1/v2 storage format or Legado `ReplaceRule` JSON.
  factory TextReplacementRule.fromJson(Object? value, {String? fallbackId}) {
    if (value is! Map) {
      throw const FormatException('替换规则格式无效');
    }
    final isLegadoShape =
        value.containsKey('isEnabled') ||
        value.containsKey('scopeTitle') ||
        value.containsKey('scopeContent') ||
        value.containsKey('timeoutMillisecond') ||
        value.containsKey('order') ||
        value['id'] is int;

    final rawFqId = value['fqId'];
    final rawId = value['id'];
    final String id;
    if (rawFqId is String && rawFqId.trim().isNotEmpty) {
      id = rawFqId.trim();
    } else if (rawId is String) {
      id = rawId;
    } else if (rawId is int) {
      id = rawId.toString();
    } else if (rawId == null && fallbackId != null && fallbackId.isNotEmpty) {
      id = fallbackId;
    } else {
      throw const FormatException('替换规则格式无效');
    }

    final rawPattern = value['pattern'];
    if (rawPattern is! String) {
      throw const FormatException('替换规则格式无效');
    }

    final rawReplacement = value['replacement'];
    final String replacement;
    if (rawReplacement is String) {
      replacement = rawReplacement;
    } else if (rawReplacement == null && isLegadoShape) {
      replacement = '';
    } else {
      throw const FormatException('替换规则格式无效');
    }

    final rawRegex = value['isRegex'];
    final bool isRegex;
    if (rawRegex is bool) {
      isRegex = rawRegex;
    } else if (rawRegex == null && isLegadoShape) {
      isRegex = true;
    } else {
      throw const FormatException('替换规则格式无效');
    }

    final rawEnabled = value.containsKey('isEnabled')
        ? value['isEnabled']
        : value['enabled'];
    final bool enabled;
    if (rawEnabled is bool) {
      enabled = rawEnabled;
    } else if (rawEnabled == null && isLegadoShape) {
      enabled = true;
    } else {
      throw const FormatException('替换规则格式无效');
    }

    String readOptionalString(String key) {
      final item = value[key];
      if (item == null) return '';
      if (item is! String) throw const FormatException('替换规则格式无效');
      return item.trim();
    }

    bool readOptionalBool(String key, bool fallback) {
      final item = value[key];
      if (item == null) return fallback;
      if (item is! bool) throw const FormatException('替换规则格式无效');
      return item;
    }

    int readOptionalInt(String key, int fallback) {
      final item = value[key];
      if (item == null) return fallback;
      if (item is int) return item;
      if (item is num && item.isFinite) return item.toInt();
      if (item is String) {
        final parsed = int.tryParse(item.trim());
        if (parsed != null) return parsed;
      }
      throw const FormatException('替换规则格式无效');
    }

    var scope = readOptionalString('scope');
    if (scope.isEmpty) {
      final legacyBookId = readOptionalString('bookId');
      if (legacyBookId.isNotEmpty) scope = legacyBookId;
    }
    final scopeTitle = readOptionalBool('scopeTitle', false);
    final scopeContent = readOptionalBool('scopeContent', true);
    final scopeTts = readOptionalBool('scopeTts', scopeContent);
    final crossParagraph = readOptionalBool('crossParagraph', false);
    final rawTimeout = readOptionalInt(
      'timeoutMillisecond',
      defaultTimeoutMillisecond,
    );
    final timeout = rawTimeout <= 0
        ? defaultTimeoutMillisecond
        : rawTimeout.clamp(minTimeoutMillisecond, maxTimeoutMillisecond);

    final rule = TextReplacementRule(
      id: id,
      name: readOptionalString('name'),
      group: readOptionalString('group'),
      pattern: rawPattern,
      replacement: replacement,
      scope: scope,
      excludeScope: readOptionalString('excludeScope'),
      scopeTitle: scopeTitle,
      scopeContent: scopeContent,
      scopeTts: scopeTts,
      crossParagraph: crossParagraph,
      isRegex: isRegex,
      enabled: enabled,
      timeoutMillisecond: timeout,
      order: readOptionalInt('order', 0),
    );
    rule.validateStructure();
    return rule;
  }

  void validateStructure() {
    if (id.isEmpty || pattern.isEmpty) {
      throw const FormatException('匹配内容不能为空');
    }
    if (pattern.length > 2048 || replacement.length > 2048) {
      throw const FormatException('匹配内容和替换内容各不能超过 2048 个字符');
    }
    if (name.length > 200 ||
        group.length > 200 ||
        scope.length > 4096 ||
        excludeScope.length > 4096) {
      throw const FormatException('规则名称、分组或作用域超过长度限制');
    }
    if (!crossParagraph &&
        RegExp(r'[\r\n\u0085\u2028\u2029]').hasMatch(replacement)) {
      throw const FormatException('替换内容不能包含换行');
    }
  }
}

/// Legado `ReplaceRule` & fqapp JSON batch codec.
class TextReplacementCodec {
  const TextReplacementCodec._();

  static const maxImportBytes = 8 * 1024 * 1024;

  static ({List<TextReplacementRule> rules, int skipped, bool? enabled})
  decodeImport(String rawText) {
    final cleaned = rawText.startsWith('\uFEFF')
        ? rawText.substring(1).trim()
        : rawText.trim();
    if (cleaned.isEmpty) {
      throw const FormatException('导入内容为空');
    }
    if (utf8.encode(cleaned).length > maxImportBytes) {
      throw const FormatException('导入文件超过 8 MB 限制');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(cleaned);
    } on FormatException {
      throw const FormatException('不是有效的 JSON 替换规则格式');
    }

    List<Object?> rawItems;
    bool? wrapperEnabled;
    var isLegadoBatch = false;
    if (decoded is List) {
      rawItems = decoded;
      isLegadoBatch = true;
    } else if (decoded is Map) {
      if (decoded['rules'] is List) {
        rawItems = decoded['rules'] as List;
        if (decoded['enabled'] is bool) {
          wrapperEnabled = decoded['enabled'] as bool;
        }
      } else if (decoded.containsKey('pattern')) {
        rawItems = [decoded];
        isLegadoBatch = true;
      } else {
        throw const FormatException('未识别的替换规则 JSON 结构');
      }
    } else {
      throw const FormatException('未识别的替换规则 JSON 结构');
    }

    final parsed = <TextReplacementRule>[];
    final usedIds = <String>{};
    var skipped = 0;
    final baseStamp = DateTime.now().microsecondsSinceEpoch;
    for (var i = 0; i < rawItems.length; i++) {
      try {
        var rule = TextReplacementRule.fromJson(
          rawItems[i],
          fallbackId: 'import-${baseStamp + i}',
        );
        if (!usedIds.add(rule.id)) {
          final uniqueId = '${rule.id}-${baseStamp + i}';
          usedIds.add(uniqueId);
          rule = rule.copyWith(id: uniqueId);
        }
        parsed.add(rule);
      } catch (_) {
        skipped++;
      }
    }
    if (parsed.isEmpty) {
      throw const FormatException('未找到有效的替换规则');
    }
    if (isLegadoBatch && parsed.any((r) => r.order != 0)) {
      final indexed =
          [for (var i = 0; i < parsed.length; i++) (index: i, rule: parsed[i])]
            ..sort((a, b) {
              final byOrder = a.rule.order.compareTo(b.rule.order);
              return byOrder != 0 ? byOrder : a.index.compareTo(b.index);
            });
      return (
        rules: [for (final item in indexed) item.rule],
        skipped: skipped,
        enabled: wrapperEnabled,
      );
    }
    return (rules: parsed, skipped: skipped, enabled: wrapperEnabled);
  }

  static String encodeLegadoJson(List<TextReplacementRule> rules) {
    final list = [
      for (var i = 0; i < rules.length; i++)
        rules[i].toLegadoJson(orderIndex: i),
    ];
    return const JsonEncoder.withIndent('  ').convert(list);
  }
}

@immutable
class TextReplacementSnapshot {
  TextReplacementSnapshot({
    this.enabled = false,
    List<TextReplacementRule> rules = const [],
    this.revision = 0,
  }) : rules = List.unmodifiable(rules),
       fingerprint = _computeFingerprint(enabled, rules);

  final bool enabled;
  final List<TextReplacementRule> rules;
  final int revision;
  final int fingerprint;

  bool get active => enabled && rules.any((rule) => rule.enabled);

  List<TextReplacementRule> matchingRules({
    required TextReplacementTarget target,
    TextReplacementContext? context,
  }) {
    if (!enabled) return const [];
    return [
      for (final rule in rules)
        if (rule.enabled &&
            rule.appliesToTarget(target) &&
            rule.matchesContext(context))
          rule,
    ];
  }

  static int _computeFingerprint(
    bool enabled,
    List<TextReplacementRule> rules,
  ) {
    var hash = enabled ? 0x811c9dc5 : 0x421a73b1;
    void mix(Object? value) {
      hash = Object.hash(hash, value);
    }

    mix(rules.length);
    for (final r in rules) {
      mix(r.id);
      mix(r.pattern);
      mix(r.replacement);
      mix(r.scope);
      mix(r.excludeScope);
      mix(r.scopeTitle);
      mix(r.scopeContent);
      mix(r.scopeTts);
      mix(r.crossParagraph);
      mix(r.isRegex);
      mix(r.enabled);
      mix(r.timeoutMillisecond);
    }
    return hash;
  }
}
