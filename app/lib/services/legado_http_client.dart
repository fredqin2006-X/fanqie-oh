import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:http/http.dart' as http;

import '../models/legado_book_source.dart';
import 'legado_source_store.dart';
import 'legado_webview_client.dart';

/// Parsed Legado URL specification: `url,{"method":"POST","body":"...","headers":{...},"charset":"gbk","webView":true}`.
class LegadoRequestSpec {
  const LegadoRequestSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const {},
    this.charsetName = '',
    this.useWebView = false,
    this.webJs = '',
    this.sourceRegex = '',
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String charsetName;
  final bool useWebView;
  final String webJs;
  final String sourceRegex;
}

/// Decoded HTTP response returned by [LegadoHttpClient].
class LegadoHttpResponse {
  const LegadoHttpResponse({
    required this.url,
    required this.statusCode,
    required this.body,
    required this.bodyBytes,
    required this.headers,
  });

  final String url;
  final int statusCode;
  final String body;
  final Uint8List bodyBytes;
  final Map<String, String> headers;
}

/// HTTP client implementing Legado URL templates, charset encoding/decoding
/// (UTF-8/GBK/GB18030/Big5), custom headers, and per-source isolated cookies.
class LegadoHttpClient {
  LegadoHttpClient({http.Client? client, LegadoSourceStore? store})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      _store = store ?? LegadoSourceStore.instance;

  static const defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  final http.Client _client;
  final bool _ownsClient;
  final LegadoSourceStore _store;

  void close() {
    if (_ownsClient) _client.close();
  }

  /// Resolve [rawUrl] against [baseUrl] according to RFC 3986.
  static String resolveUrl(String baseUrl, String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) {
      final scheme = Uri.tryParse(baseUrl)?.scheme ?? 'https';
      return '$scheme:$trimmed';
    }
    final base = Uri.tryParse(baseUrl.trim());
    if (base == null) return trimmed;
    try {
      return base.resolve(trimmed).toString();
    } catch (_) {
      return trimmed;
    }
  }

  /// Encode [value] using the requested charset (`gbk`/`gb2312`/`gb18030`/UTF-8)
  /// as percent-encoded URI bytes, matching Legado's `charset` URL option.
  static String encodeQueryComponent(String value, {String charsetName = ''}) {
    final cs = charsetName.trim().toLowerCase();
    if (cs == 'gbk' || cs == 'gb2312' || cs == 'gb18030') {
      final bytes = gbk.encode(value);
      final sb = StringBuffer();
      for (final b in bytes) {
        final isUnreserved =
            (b >= 0x41 && b <= 0x5A) ||
            (b >= 0x61 && b <= 0x7A) ||
            (b >= 0x30 && b <= 0x39) ||
            b == 0x2D ||
            b == 0x5F ||
            b == 0x2E ||
            b == 0x7E;
        if (isUnreserved) {
          sb.writeCharCode(b);
        } else {
          sb.write('%${b.toRadixString(16).toUpperCase().padLeft(2, '0')}');
        }
      }
      return sb.toString();
    }
    return Uri.encodeComponent(value);
  }

  /// Split a Legado URL expression into URL part and optional trailing JSON
  /// option object (`url,{...}`).
  static (String urlPart, Map<String, dynamic> options) splitUrlAndOptions(
    String rawExpr,
  ) {
    final trimmed = rawExpr.trim();
    final commaBrace = trimmed.indexOf(',{');
    if (commaBrace > 0) {
      final urlPart = trimmed.substring(0, commaBrace).trim();
      final optStr = trimmed.substring(commaBrace + 1).trim();
      final parsed = _tryDecodeLooseJsonObject(optStr);
      if (parsed != null) {
        return (urlPart, parsed);
      }
    }
    // Also support `, {` with whitespace between comma and brace.
    final m = RegExp(r',\s*(\{[\s\S]*\})$').firstMatch(trimmed);
    if (m != null) {
      final urlPart = trimmed.substring(0, m.start).trim();
      final parsed = _tryDecodeLooseJsonObject(m.group(1)!);
      if (parsed != null) {
        return (urlPart, parsed);
      }
    }
    return (trimmed, const {});
  }

  static Map<String, dynamic>? _tryDecodeLooseJsonObject(String raw) {
    try {
      final v = jsonDecode(raw);
      if (v is Map) return v.cast<String, dynamic>();
    } catch (_) {
      // Community Legado sources occasionally use single quotes or unquoted keys.
      try {
        var fixed = raw.replaceAll("'", '"');
        fixed = fixed.replaceAllMapped(
          RegExp(r'([{,]\s*)([a-zA-Z_][a-zA-Z0-9_]*)(\s*:)'),
          (m) => '${m[1]}"${m[2]}"${m[3]}',
        );
        final v = jsonDecode(fixed);
        if (v is Map) return v.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  /// Parse a Legado `header` JSON string (or loginHeader JSON) into a flat map.
  static Map<String, String> parseHeaderString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const {};
    final map = _tryDecodeLooseJsonObject(trimmed);
    if (map == null) return const {};
    return {
      for (final e in map.entries)
        if (e.key.trim().isNotEmpty) e.key.trim(): e.value.toString(),
    };
  }

  /// Build a [LegadoRequestSpec] from a Legado URL template string, replacing
  /// `{{key}}`, `{{page}}`, `{{baseUrl}}`, and optional custom [variables].
  static LegadoRequestSpec buildRequestSpec(
    String rawTemplate, {
    required String baseUrl,
    String key = '',
    int page = 1,
    Map<String, String> variables = const {},
    Map<String, String> sourceHeaders = const {},
  }) {
    final (rawUrlPart, opts) = splitUrlAndOptions(rawTemplate);
    final charsetName = (opts['charset'] ?? '').toString().trim();
    final encodedKey = encodeQueryComponent(key, charsetName: charsetName);

    String interpolate(String input, {required bool encodeKey}) {
      var out = input;
      out = out.replaceAll('{{key}}', encodeKey ? encodedKey : key);
      out = out.replaceAll('{{page}}', '$page');
      out = out.replaceAll('{{baseUrl}}', baseUrl);
      out = out.replaceAll('searchKey', encodeKey ? encodedKey : key);
      out = out.replaceAll('searchPage', '$page');
      // Handle conditional page syntax `<,page_{{page}}>` -> empty on page 1,
      // second branch on page > 1.
      out = out.replaceAllMapped(RegExp(r'<([^<>]*),([^<>]*)>'), (m) {
        return page <= 1 ? (m.group(1) ?? '') : (m.group(2) ?? '');
      });
      // Replace `{{@get:{k}}}` and `{{k}}` from variables.
      out = out.replaceAllMapped(
        RegExp(r'\{\{@get:\{?([^}\s]+)\}?\}\}'),
        (m) => variables[m.group(1)] ?? '',
      );
      for (final entry in variables.entries) {
        out = out.replaceAll('{{${entry.key}}}', entry.value);
      }
      return out;
    }

    final resolvedUrl = resolveUrl(
      baseUrl,
      interpolate(rawUrlPart, encodeKey: true),
    );
    final method = (opts['method'] ?? 'GET').toString().trim().toUpperCase();
    final rawBody = opts['body']?.toString();
    final body = rawBody == null
        ? null
        : interpolate(rawBody, encodeKey: !rawBody.trimLeft().startsWith('{'));

    final headers = <String, String>{
      'User-Agent': defaultUserAgent,
      ...sourceHeaders,
    };
    final optHeaders = opts['headers'];
    if (optHeaders is Map) {
      optHeaders.forEach((k, v) {
        headers[k.toString()] = interpolate(v.toString(), encodeKey: false);
      });
    } else if (optHeaders is String && optHeaders.trim().isNotEmpty) {
      headers.addAll(parseHeaderString(optHeaders));
    }

    final rawWebView = opts['webView'];
    final useWebView =
        rawWebView == true ||
        rawWebView?.toString().trim().toLowerCase() == 'true' ||
        rawWebView?.toString().trim() == '1';
    final webJs = (opts['webJs'] ?? '').toString().trim();
    final sourceRegex = (opts['sourceRegex'] ?? '').toString().trim();

    return LegadoRequestSpec(
      url: resolvedUrl,
      method: method.isEmpty ? 'GET' : method,
      body: body,
      headers: headers,
      charsetName: charsetName,
      useWebView: useWebView,
      webJs: webJs,
      sourceRegex: sourceRegex,
    );
  }

  /// Decode HTTP response bytes respecting explicit [charsetHint], response
  /// `Content-Type` header, and HTML `<meta charset=...>` declaration.
  static String decodeResponseBytes(
    Uint8List bytes, {
    String charsetHint = '',
    String contentType = '',
  }) {
    String detected = charsetHint.trim().toLowerCase();
    if (detected.isEmpty) {
      final ctMatch = RegExp(
        r'charset=([a-zA-Z0-9_-]+)',
        caseSensitive: false,
      ).firstMatch(contentType);
      if (ctMatch != null) {
        detected = ctMatch.group(1)!.toLowerCase();
      }
    }
    if (detected.isEmpty && bytes.isNotEmpty) {
      final headLen = bytes.length < 2048 ? bytes.length : 2048;
      final headAscii = latin1.decode(bytes.sublist(0, headLen));
      final metaMatch = RegExp(
        r'<meta[^>]+charset=["\x27]?\s*([a-zA-Z0-9_-]+)',
        caseSensitive: false,
      ).firstMatch(headAscii);
      if (metaMatch != null) {
        detected = metaMatch.group(1)!.toLowerCase();
      }
    }

    if (detected == 'gbk' ||
        detected == 'gb2312' ||
        detected == 'gb18030' ||
        detected == 'gb_2312-80') {
      try {
        return gbk.decode(bytes);
      } catch (_) {}
    }
    if (detected == 'big5') {
      try {
        final enc = Charset.getByName('big5');
        if (enc != null) return enc.decode(bytes);
      } catch (_) {}
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
  }

  /// Execute an HTTP request scoped to [source] with isolated cookies and
  /// login headers. Never touches host Fanqie cookies or account state.
  Future<LegadoHttpResponse> send(
    LegadoRequestSpec spec, {
    LegadoBookSource? source,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.parse(spec.url);
    final headers = <String, String>{...spec.headers};

    if (source != null) {
      try {
        final loginHdr = await _store.getLoginHeader(source.sourceKey);
        if (loginHdr.isNotEmpty) {
          headers.addAll(parseHeaderString(loginHdr));
        }
      } catch (_) {
        // Optional per-source login header storage failure must not fail requests.
      }
      if (source.enabledCookieJar) {
        try {
          final cookie = await _store.getCookieHeader(source.sourceKey);
          if (cookie.isNotEmpty &&
              !headers.keys.any((k) => k.toLowerCase() == 'cookie')) {
            headers['Cookie'] = cookie;
          }
        } catch (_) {
          // Optional cookie jar failure degrades to cookieless request.
        }
      }
    }

    if (spec.useWebView && source != null) {
      final wv = await LegadoWebViewClient.fetch(
        source: source,
        url: spec.url,
        method: spec.method,
        body: spec.body,
        js: spec.webJs.isEmpty ? null : spec.webJs,
        sourceRegex: spec.sourceRegex.isEmpty ? null : spec.sourceRegex,
        headers: headers,
        store: _store,
      );
      final bodyText = wv.jsResult.isNotEmpty ? wv.jsResult : wv.html;
      return LegadoHttpResponse(
        url: wv.url.isNotEmpty ? wv.url : spec.url,
        statusCode: wv.statusCode,
        body: bodyText,
        bodyBytes: Uint8List.fromList(utf8.encode(bodyText)),
        headers: wv.cookieHeader.isEmpty
            ? const {}
            : {'set-cookie': wv.cookieHeader},
      );
    }

    final req = http.Request(spec.method, uri)..headers.addAll(headers);
    if (spec.body != null && spec.method != 'GET' && spec.method != 'HEAD') {
      final cs = spec.charsetName.toLowerCase();
      if (cs == 'gbk' || cs == 'gb2312' || cs == 'gb18030') {
        req.bodyBytes = gbk.encode(spec.body!);
      } else {
        req.bodyBytes = utf8.encode(spec.body!);
      }
      if (!req.headers.keys.any((k) => k.toLowerCase() == 'content-type')) {
        req.headers['Content-Type'] = spec.body!.trimLeft().startsWith('{')
            ? 'application/json; charset=utf-8'
            : 'application/x-www-form-urlencoded';
      }
    }

    final streamed = await _client.send(req).timeout(timeout);
    final bytes = await streamed.stream.toBytes().timeout(timeout);
    final respHeaders = <String, String>{...streamed.headers};

    if (source != null && source.enabledCookieJar) {
      final setCookie = respHeaders['set-cookie'];
      if (setCookie != null && setCookie.isNotEmpty) {
        try {
          await _store.mergeCookiesFromHeader(source.sourceKey, setCookie);
        } catch (_) {
          // Cookie persistence failure must not discard a successful HTTP response.
        }
      }
    }

    final body = decodeResponseBytes(
      bytes,
      charsetHint: spec.charsetName,
      contentType: respHeaders['content-type'] ?? '',
    );

    return LegadoHttpResponse(
      url: streamed.request?.url.toString() ?? spec.url,
      statusCode: streamed.statusCode,
      body: body,
      bodyBytes: bytes,
      headers: respHeaders,
    );
  }
}
