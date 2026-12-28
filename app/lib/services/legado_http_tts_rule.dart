import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A deliberately constrained Legado online read-aloud URL rule.
///
/// The accepted wire format is Legado's `name` + `url` JSON shape. The URL may
/// append a JSON request descriptor (`...,{"method":"POST","body":"..."}`).
/// Only the two documented speech variables and the URL-encoded text helper
/// are evaluated; arbitrary JavaScript is never executed.
@immutable
class LegadoHttpTtsRule {
  const LegadoHttpTtsRule({
    required this.id,
    required this.name,
    required this.urlRule,
    this.allowLocalTarget = false,
    this.timeoutMs = 15000,
    this.header = const {},
    this.contentType,
  });

  final String id;
  final String name;
  final String urlRule;

  /// Explicit opt-in for loopback, private or link-local service addresses.
  /// Metadata and unspecified/multicast addresses remain forbidden.
  final bool allowLocalTarget;

  final int timeoutMs;
  final Map<String, String> header;
  final String? contentType;

  static const int maxTimeoutMs = 60000;
  static const int minTimeoutMs = 1000;

  factory LegadoHttpTtsRule.fromJson(Map<dynamic, dynamic> raw) {
    final name = raw['name'] is String ? (raw['name'] as String).trim() : '';
    final url = raw['url'] is String ? (raw['url'] as String).trim() : '';
    if (name.isEmpty || name.length > 128) {
      throw const FormatException('朗读规则名称不能为空且不能超过 128 个字符');
    }
    if (url.isEmpty || url.length > 8192) {
      throw const FormatException('朗读规则 URL 不能为空且不能超过 8192 个字符');
    }
    final idValue = raw['id'];
    final id = idValue is String && idValue.trim().isNotEmpty
        ? idValue.trim()
        : _stableId(name, url);
    final localValue = raw['allowLocalTarget'];
    if (localValue != null && localValue is! bool) {
      throw const FormatException('allowLocalTarget 必须是布尔值');
    }
    final timeoutValue = raw['timeoutMs'];
    final timeout = timeoutValue is num && timeoutValue.isFinite
        ? timeoutValue.toInt()
        : 15000;
    final header = _readLegacyHeaders(raw['header'] ?? raw['headers']);
    final contentTypeValue = raw['contentType'];
    if (contentTypeValue != null && contentTypeValue is! String) {
      throw const FormatException('contentType 必须是字符串');
    }
    final rule = LegadoHttpTtsRule(
      id: id,
      name: name,
      urlRule: url,
      allowLocalTarget: localValue == true,
      timeoutMs: timeout.clamp(minTimeoutMs, maxTimeoutMs),
      header: Map.unmodifiable(header),
      contentType: contentTypeValue as String?,
    );
    rule.validate();
    return rule;
  }

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'url': urlRule,
    'allowLocalTarget': allowLocalTarget,
    'timeoutMs': timeoutMs.clamp(minTimeoutMs, maxTimeoutMs),
    if (header.isNotEmpty) 'header': header,
    'contentType': ?contentType,
  };

  LegadoHttpTtsRule copyWith({
    String? name,
    String? urlRule,
    bool? allowLocalTarget,
    int? timeoutMs,
    Map<String, String>? header,
    Object? contentType = _unset,
  }) => LegadoHttpTtsRule(
    id: id,
    name: name ?? this.name,
    urlRule: urlRule ?? this.urlRule,
    allowLocalTarget: allowLocalTarget ?? this.allowLocalTarget,
    timeoutMs: (timeoutMs ?? this.timeoutMs).clamp(minTimeoutMs, maxTimeoutMs),
    header: header ?? this.header,
    contentType: identical(contentType, _unset)
        ? this.contentType
        : contentType as String?,
  );

  /// Parses one rule or an array exported by Legado.
  static List<LegadoHttpTtsRule> importJson(String source) {
    if (source.length > 256 * 1024) {
      throw const FormatException('规则文件不能超过 256 KB');
    }
    final decoded = jsonDecode(source);
    final values = decoded is List
        ? decoded
        : decoded is Map && decoded['rules'] is List
        ? decoded['rules'] as List
        : decoded is Map
        ? [decoded]
        : null;
    if (values == null || values.length > 100) {
      throw const FormatException('JSON 必须是规则对象、rules 数组或规则数组（最多 100 条）');
    }
    final rules = <LegadoHttpTtsRule>[];
    final seen = <String>{};
    for (final value in values) {
      if (value is! Map) throw const FormatException('每条朗读规则必须是 JSON 对象');
      final rule = LegadoHttpTtsRule.fromJson(value);
      if (!seen.add(rule.id)) throw FormatException('规则 ID 重复：${rule.id}');
      rules.add(rule);
    }
    if (rules.isEmpty) throw const FormatException('没有可导入的朗读规则');
    return List.unmodifiable(rules);
  }

  /// Validates the Legado URL/request descriptor before persistence or use.
  HttpTtsRequestTemplate validate() {
    if (id.isEmpty || id.length > 160) {
      throw const FormatException('规则 ID 无效');
    }
    if (name.trim().isEmpty || name.length > 128) {
      throw const FormatException('朗读规则名称不能为空且不能超过 128 个字符');
    }
    if (timeoutMs < minTimeoutMs || timeoutMs > maxTimeoutMs) {
      throw const FormatException('请求超时必须在 1 到 60 秒之间');
    }

    final split = _splitUrlRule(urlRule.trim());
    final descriptor = split.options == null
        ? const <String, dynamic>{}
        : _decodeOptions(split.options!);
    final method = (descriptor['method'] as String? ?? 'GET').toUpperCase();
    if (method != 'GET' && method != 'POST') {
      throw const FormatException('目前只支持 GET 和 POST 请求');
    }
    final headers = <String, String>{
      ...header,
      ..._stringMap(descriptor['headers']),
    };
    final body = descriptor['body'];
    if (body != null && body is! String) {
      throw const FormatException('请求 body 必须是字符串模板');
    }
    final contentType = descriptor['contentType'] ?? this.contentType;
    if (contentType != null && contentType is! String) {
      throw const FormatException('contentType 必须是字符串');
    }
    for (final header in headers.entries) {
      if (!_headerName.hasMatch(header.key) ||
          header.value.contains('\r') ||
          header.value.contains('\n')) {
        throw FormatException('请求头无效：${header.key}');
      }
      if (_forbiddenHeaders.contains(header.key.toLowerCase())) {
        throw FormatException('不允许自定义 ${header.key} 请求头');
      }
      _validateTemplate(header.value);
    }
    if (body is String) _validateTemplate(body);
    final url = _validateUrlTemplate(split.url);
    if (url.host.isEmpty || url.userInfo.isNotEmpty || url.hasFragment) {
      throw const FormatException('规则地址不能包含用户名、密码或片段');
    }
    if (!const {'http', 'https'}.contains(url.scheme.toLowerCase())) {
      throw const FormatException('朗读规则只允许 HTTP 或 HTTPS 地址');
    }
    if (url.port < 1 || url.port > 65535) {
      throw const FormatException('规则地址端口无效');
    }
    return HttpTtsRequestTemplate(
      url: url,
      method: method,
      headers: Map.unmodifiable(headers),
      body: body as String?,
      contentType: contentType as String?,
    );
  }

  static ({String url, String? options}) _splitUrlRule(String value) {
    // Legado stores the request descriptor after the URL, separated by `,{`.
    final match = RegExp(r',\s*(?=\{)').firstMatch(value);
    if (match == null) return (url: value, options: null);
    return (
      url: value.substring(0, match.start).trim(),
      options: value.substring(match.end).trim(),
    );
  }

  static Map<String, dynamic> _decodeOptions(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('URL 请求选项必须是 JSON 对象');
    const allowed = {'method', 'body', 'headers', 'contentType'};
    for (final key in decoded.keys) {
      if (key is! String || !allowed.contains(key)) {
        throw FormatException('不支持 URL 请求选项：$key');
      }
    }
    final method = decoded['method'];
    if (method != null && method is! String) {
      throw const FormatException('method 必须是字符串');
    }
    return Map<String, dynamic>.from(decoded);
  }

  static Map<String, String> _stringMap(Object? value) {
    if (value == null) return const {};
    if (value is! Map) throw const FormatException('headers 必须是字符串键值 JSON 对象');
    final result = <String, String>{};
    for (final entry in value.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException('请求头名称和值都必须是字符串');
      }
      result[entry.key as String] = entry.value as String;
    }
    return result;
  }

  static Map<String, String> _readLegacyHeaders(Object? value) {
    if (value == null || value == '') return const {};
    Object? decoded = value;
    if (value is String) {
      try {
        decoded = jsonDecode(value);
      } on FormatException {
        throw const FormatException('header 必须是 JSON 字符串或 JSON 对象');
      }
    }
    return _stringMap(decoded);
  }

  static Uri _validateUrlTemplate(String template) {
    _validateTemplate(template);
    // The dynamic text must never be able to change the authority/host.
    final authorityStart = template.indexOf('://');
    if (authorityStart < 0) {
      throw const FormatException('规则地址必须是完整 HTTP(S) URL');
    }
    final authorityEnd = template.indexOf(
      RegExp(r'[/\\?#]'),
      authorityStart + 3,
    );
    final authority = template.substring(
      authorityStart + 3,
      authorityEnd < 0 ? template.length : authorityEnd,
    );
    if (authority.contains('{{') || authority.contains('}}')) {
      throw const FormatException('朗读文本不能用于拼接服务器地址');
    }
    final sample = _expandTemplate(template, text: 'test text', speed: 20);
    final uri = Uri.tryParse(sample);
    if (uri == null || !uri.hasAuthority) {
      throw const FormatException('规则地址必须是完整 HTTP(S) URL');
    }
    return uri;
  }

  static void _validateTemplate(String template) {
    final stripped = template.replaceAll(_placeholder, '');
    if (stripped.contains('{{') || stripped.contains('}}')) {
      throw const FormatException('规则包含不支持的模板变量；仅支持 speakText 与 speakSpeed');
    }
    final matches = _placeholder.allMatches(template).map((m) => m.group(1)!);
    const supported = {
      'speakText',
      'speakTextEncoded',
      'java.encodeURI(speakText)',
      'speakSpeed',
    };
    for (final expression in matches) {
      if (!supported.contains(expression.trim())) {
        throw FormatException('不执行此模板表达式：{{${expression.trim()}}}');
      }
    }
  }

  static String expandTemplate(
    String template, {
    required String text,
    required double rate,
  }) => _expandTemplate(
    template,
    text: text,
    speed: ((rate.clamp(0.5, 3.0) - 0.5) / 2.5 * 45 + 5).round(),
  );

  static String _expandTemplate(
    String template, {
    required String text,
    required int speed,
  }) => template.replaceAllMapped(_placeholder, (match) {
    final expression = match.group(1)!.trim();
    return switch (expression) {
      'speakText' => text,
      'speakTextEncoded' ||
      'java.encodeURI(speakText)' => Uri.encodeComponent(text),
      'speakSpeed' => '$speed',
      _ => match.group(0)!,
    };
  });

  static String _stableId(String name, String url) {
    final seed = '$name|$url'.codeUnits;
    var hash = 0x811c9dc5;
    for (final unit in seed) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return 'legado-http-tts-${hash.toRadixString(16).padLeft(8, '0')}';
  }
}

@immutable
class HttpTtsRequestTemplate {
  const HttpTtsRequestTemplate({
    required this.url,
    required this.method,
    required this.headers,
    required this.body,
    required this.contentType,
  });

  final Uri url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final String? contentType;
}

final _placeholder = RegExp(r'\{\{\s*([^{}]+?)\s*\}\}');
final _headerName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]{1,128}$");
const Object _unset = Object();
const _forbiddenHeaders = {
  'host',
  'connection',
  'content-length',
  'transfer-encoding',
  'proxy-authorization',
};
