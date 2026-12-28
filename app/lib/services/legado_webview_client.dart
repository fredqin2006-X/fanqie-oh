import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/legado_book_source.dart';
import 'legado_source_store.dart';

/// Explicit exception thrown when native WebView fetching is unavailable on the
/// current platform (e.g. desktop without a WebView bridge or headless tests)
/// or cancelled by the user. Callers must surface this clearly instead of
/// pretending success.
class LegadoWebViewUnavailableException implements Exception {
  const LegadoWebViewUnavailableException(
    this.message, {
    this.cancelled = false,
  });

  final String message;
  final bool cancelled;

  @override
  String toString() => message;
}

/// Result returned by a real native WebView render/fetch pass.
class LegadoWebViewResult {
  const LegadoWebViewResult({
    required this.url,
    required this.html,
    this.cookieHeader = '',
    this.jsResult = '',
    this.overrideUrl = '',
    this.statusCode = 200,
  });

  final String url;
  final String html;
  final String cookieHeader;
  final String jsResult;
  final String overrideUrl;
  final int statusCode;
}

typedef LegadoWebViewHandler =
    Future<LegadoWebViewResult> Function({
      required LegadoBookSource source,
      String? url,
      String? html,
      String? method,
      String? body,
      String? js,
      String? sourceRegex,
      String? title,
      Map<String, String> headers,
      String initialCookie,
      bool interactive,
    });

/// Real native WebView fetch bridge for Legado JSON book sources:
/// - Routes `java.webView`, `java.webViewGetSource`, `java.webViewGetOverrideUrl`,
///   `java.startBrowser` / `java.startBrowserAwait`, URL `{"webView":true}`, and
///   `ruleContent.webJs` to a visible interactive native WebView on Android/iOS.
/// - Writes back cookies strictly per [LegadoBookSource.sourceKey], refusing
///   protected Fanqie/Bytedance hosts so user's real Fanqie account login state
///   is never touched or leaked.
/// - Explicitly degrades with [LegadoWebViewUnavailableException] on desktop
///   platforms without a native WebView host rather than faking success.
class LegadoWebViewClient {
  LegadoWebViewClient._();

  static const MethodChannel _channel = MethodChannel('fqapp/legado_webview');

  /// Test hook allowing unit tests to verify WebView routing, cookie isolation,
  /// and desktop degradation without requiring a device platform channel.
  @visibleForTesting
  static LegadoWebViewHandler? debugHandler;

  /// Hosts belonging to the built-in Fanqie account login flow. Legado WebView
  /// fetch strictly refuses to read, write, or clear cookies for these hosts.
  static const List<String> _protectedHostSuffixes = [
    'fanqienovel.com',
    'fqnovel.com',
    'snssdk.com',
    'bytedance.com',
    'toutiao.com',
    'douyin.com',
  ];

  static bool isProtectedHost(String urlOrHost) {
    final host = (Uri.tryParse(urlOrHost)?.host ?? urlOrHost)
        .trim()
        .toLowerCase();
    if (host.isEmpty) return false;
    for (final suffix in _protectedHostSuffixes) {
      if (host == suffix || host.endsWith('.$suffix')) return true;
    }
    return false;
  }

  static bool get isNativeSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<LegadoWebViewResult> fetch({
    required LegadoBookSource source,
    String? url,
    String? html,
    String method = 'GET',
    String? body,
    String? js,
    String? sourceRegex,
    String? title,
    Map<String, String> headers = const {},
    bool interactive = false,
    LegadoSourceStore? store,
  }) async {
    final activeStore = store ?? LegadoSourceStore.instance;
    final targetUrl = (url ?? '').trim();
    final initialCookie =
        source.enabledCookieJar &&
            targetUrl.isNotEmpty &&
            !isProtectedHost(targetUrl)
        ? await activeStore.getCookieHeader(source.sourceKey)
        : '';

    final override = debugHandler;
    LegadoWebViewResult result;
    if (override != null) {
      result = await override(
        source: source,
        url: targetUrl.isEmpty ? null : targetUrl,
        html: html,
        method: method,
        body: body,
        js: js,
        sourceRegex: sourceRegex,
        title: title,
        headers: headers,
        initialCookie: initialCookie,
        interactive: interactive,
      );
    } else {
      if (!isNativeSupportedPlatform) {
        throw LegadoWebViewUnavailableException(
          '当前桌面端（${Platform.operatingSystem}）未提供原生 WebView 抓取环境，'
          '无法执行「${source.bookSourceName}」的 WebView 渲染/人机验证（已明确降级，未伪装成功）。',
        );
      }
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>('fetch', {
          'sourceName': source.bookSourceName,
          'sourceUrl': source.bookSourceUrl,
          'sourceKey': source.sourceKey,
          'url': targetUrl,
          'html': html ?? '',
          'method': method.toUpperCase(),
          'body': body ?? '',
          'js': js ?? '',
          'sourceRegex': sourceRegex ?? '',
          'title': (title != null && title.trim().isNotEmpty)
              ? title.trim()
              : '${source.bookSourceName} · WebView',
          'headers': headers,
          'initialCookie': initialCookie,
          'interactive': interactive,
        });
        if (raw == null) {
          throw const LegadoWebViewUnavailableException(
            '用户取消了 WebView 验证抓取',
            cancelled: true,
          );
        }
        result = LegadoWebViewResult(
          url: (raw['url'] ?? targetUrl).toString(),
          html: (raw['html'] ?? '').toString(),
          cookieHeader: (raw['cookie'] ?? '').toString(),
          jsResult: (raw['jsResult'] ?? '').toString(),
          overrideUrl: (raw['overrideUrl'] ?? '').toString(),
          statusCode: (raw['statusCode'] as num?)?.toInt() ?? 200,
        );
      } on MissingPluginException {
        throw LegadoWebViewUnavailableException(
          '当前平台未注册原生 WebView 抓取通道（fqapp/legado_webview），已明确降级。',
        );
      } on PlatformException catch (e) {
        if (e.code == 'CANCELLED') {
          throw const LegadoWebViewUnavailableException(
            '用户取消了 WebView 验证抓取',
            cancelled: true,
          );
        }
        throw LegadoWebViewUnavailableException(
          'WebView 抓取失败（${e.code}）：${e.message ?? '未知错误'}',
        );
      }
    }

    // Write back cookies strictly under this Legado source's isolated key,
    // never touching protected Fanqie/Bytedance domains.
    final resolvedHostUrl = result.url.isNotEmpty ? result.url : targetUrl;
    if (source.enabledCookieJar &&
        result.cookieHeader.trim().isNotEmpty &&
        !isProtectedHost(resolvedHostUrl)) {
      await activeStore.mergeCookiesFromHeader(
        source.sourceKey,
        result.cookieHeader,
      );
    }

    return result;
  }
}
