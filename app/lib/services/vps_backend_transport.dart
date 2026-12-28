import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'backend_transport.dart';
import 'vps_fallback_preferences.dart';
import 'vps_hmac_signer.dart';

/// Structured diagnostic result from probing a VPS fallback server.
class VpsHealthProbeResult {
  const VpsHealthProbeResult({
    required this.healthzOk,
    required this.healthOk,
    required this.summary,
    this.healthzStatusCode,
    this.healthzLatencyMs,
    this.healthStatusCode,
    this.healthLatencyMs,
    this.devices,
    this.serverTimeSec,
    this.clockSkewSec,
    this.error,
  });

  final bool healthzOk;
  final int? healthzStatusCode;
  final int? healthzLatencyMs;
  final bool healthOk;
  final int? healthStatusCode;
  final int? healthLatencyMs;
  final int? devices;
  final int? serverTimeSec;
  final int? clockSkewSec;
  final String summary;
  final String? error;

  bool get isHealthy => healthzOk && healthOk;
}

/// Signed HTTP(S) transport targeting the remote VPS fallback server.
class VpsBackendTransport implements BackendTransport {
  VpsBackendTransport({
    VpsFallbackPreferences? preferences,
    this._serverUrlProvider,
    this._secretProvider,
    http.Client? client,
    DateTime Function()? clock,
  }) : _preferences = preferences ?? VpsFallbackPreferences.instance,
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _clock = clock ?? DateTime.now;

  final VpsFallbackPreferences _preferences;
  final String Function()? _serverUrlProvider;
  final String Function()? _secretProvider;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;

  String _currentServerUrl() => VpsFallbackConfig.normalizeUrl(
    _serverUrlProvider != null
        ? _serverUrlProvider()
        : _preferences.config.value.serverUrl,
  );

  String _currentSecretForUrl(String serverUrl) =>
      _preferences.resolveEffectiveSecretForUrl(
        serverUrl,
        secretOverride: _secretProvider?.call(),
      );

  @override
  String get baseUrl => _currentServerUrl();

  @override
  String get capability => '';

  @override
  int get routeEpoch => 0;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    if (request != null && request.isCancelled) {
      throw BackendRequestAborted('请求已取消');
    }

    final serverUrl = _currentServerUrl();
    final urlError = VpsFallbackConfig.validateUrl(serverUrl);
    if (urlError != null) {
      throw StateError('远程线路地址无效：$urlError');
    }
    final secret = _currentSecretForUrl(serverUrl).trim();
    if (secret.isEmpty) {
      throw StateError('远程线路缺少 HMAC 密钥');
    }

    final cleanUrl = VpsHmacSigner.stripLocalParams(url);
    var rawPath = cleanUrl.path;
    if (rawPath.isEmpty) {
      rawPath = '/';
    } else if (!rawPath.startsWith('/')) {
      rawPath = '/$rawPath';
    }
    final rawQuery = cleanUrl.query;
    final wireUri = Uri.parse(
      '$serverUrl$rawPath${rawQuery.isEmpty ? '' : '?$rawQuery'}',
    );
    final rawBody = body ?? Uint8List(0);
    final now = _clock();
    final upperMethod = method.trim().toUpperCase();
    final instance = _preferences.instanceId;
    final signedHeaders = VpsHmacSigner.signHeaders(
      method: upperMethod,
      rawPath: rawPath,
      rawQuery: rawQuery,
      body: rawBody,
      secret: secret,
      instance: instance,
      timestampSec: now.millisecondsSinceEpoch ~/ 1000,
    );

    final abort = Completer<void>();
    void abortNow() {
      if (!abort.isCompleted) abort.complete();
    }

    if (request != null && !request.register(abortNow)) {
      throw BackendRequestAborted('请求已取消');
    }

    final httpRequest = http.AbortableRequest(
      upperMethod,
      wireUri,
      abortTrigger: abort.future,
    );
    // X-FQ-* HMAC headers sign the exact request; never forward them to a
    // redirect target.
    httpRequest.followRedirects = false;
    httpRequest.headers.addAll(signedHeaders);
    if (rawBody.isNotEmpty) {
      httpRequest.headers['content-type'] = 'application/json';
      httpRequest.bodyBytes = rawBody;
    }

    try {
      final response = await _client
          .send(httpRequest)
          .then(http.Response.fromStream)
          .timeout(timeout ?? const Duration(seconds: 20));
      final resourceBase = VpsHmacSigner.signedResourceBase(
        serverUrl,
        secret,
        instance: instance,
        now: now,
      );
      return BackendResponse(
        response.statusCode,
        response.bodyBytes,
        _headerValue(response.headers, 'content-type') ?? '',
        resourceBase: resourceBase,
      );
    } catch (error) {
      abortNow();
      if (request != null &&
          request.isCancelled &&
          error is! BackendRequestAborted) {
        throw BackendRequestAborted('请求已取消');
      }
      rethrow;
    } finally {
      request?.unregister(abortNow);
    }
  }

  /// Probes both unauthenticated `GET /healthz` (reachability + TLS) and
  /// HMAC-signed `GET /health` (secret + clock skew + device pool).
  Future<VpsHealthProbeResult> probeHealth({
    String? serverUrlOverride,
    String? secretOverride,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final serverUrl = VpsFallbackConfig.normalizeUrl(
      serverUrlOverride ?? _currentServerUrl(),
    );
    final urlError = VpsFallbackConfig.validateUrl(serverUrl);
    if (urlError != null) {
      return VpsHealthProbeResult(
        healthzOk: false,
        healthOk: false,
        summary: '地址无效：$urlError',
        error: urlError,
      );
    }

    // Step 1: Unauthenticated liveness check (`GET /healthz`).
    final healthzWatch = Stopwatch()..start();
    http.Response healthzResp;
    try {
      healthzResp = await _getNoRedirect(
        Uri.parse('$serverUrl/healthz'),
        headers: {VpsHmacSigner.instanceHeader: _preferences.instanceId},
        timeout: timeout,
      );
    } catch (error) {
      healthzWatch.stop();
      return VpsHealthProbeResult(
        healthzOk: false,
        healthOk: false,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        summary: '无法连接远程线路（${error.runtimeType}）',
        error: '$error',
      );
    }
    healthzWatch.stop();
    if (healthzResp.statusCode != 200) {
      return VpsHealthProbeResult(
        healthzOk: false,
        healthzStatusCode: healthzResp.statusCode,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        healthOk: false,
        summary: '节点存活检查失败（HTTP ${healthzResp.statusCode}）',
        error: 'HTTP ${healthzResp.statusCode}',
      );
    }

    final secret = _preferences
        .resolveEffectiveSecretForUrl(
          serverUrl,
          secretOverride: secretOverride ?? _secretProvider?.call(),
        )
        .trim();
    if (secret.isEmpty) {
      return VpsHealthProbeResult(
        healthzOk: true,
        healthzStatusCode: healthzResp.statusCode,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        healthOk: false,
        summary: VpsFallbackConfig.isDefaultOrigin(serverUrl)
            ? '节点可达（${healthzWatch.elapsedMilliseconds}ms），当前构建未包含内置密钥'
            : '节点可达（${healthzWatch.elapsedMilliseconds}ms），但未配置 HMAC 密钥',
        error: 'missing_secret',
      );
    }

    // Step 2: Authenticated health check (`GET /health`).
    final now = _clock();
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    final headers = VpsHmacSigner.signHeaders(
      method: 'GET',
      rawPath: '/health',
      rawQuery: '',
      body: Uint8List(0),
      secret: secret,
      instance: _preferences.instanceId,
      timestampSec: nowSec,
    );
    final healthWatch = Stopwatch()..start();
    http.Response healthResp;
    try {
      healthResp = await _getNoRedirect(
        Uri.parse('$serverUrl/health'),
        headers: headers,
        timeout: timeout,
      );
    } catch (error) {
      healthWatch.stop();
      return VpsHealthProbeResult(
        healthzOk: true,
        healthzStatusCode: healthzResp.statusCode,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        healthOk: false,
        healthLatencyMs: healthWatch.elapsedMilliseconds,
        summary: '签名健康检查失败（${error.runtimeType}）',
        error: '$error',
      );
    }
    healthWatch.stop();

    final serverTimeHeader = _headerValue(
      healthResp.headers,
      'x-fq-server-time',
    );
    final serverTimeSec = serverTimeHeader == null
        ? null
        : int.tryParse(serverTimeHeader.trim());
    final clockSkewSec = serverTimeSec == null
        ? null
        : (nowSec - serverTimeSec).abs();

    if (healthResp.statusCode == 200) {
      int? devices;
      try {
        final decoded = jsonDecode(utf8.decode(healthResp.bodyBytes));
        if (decoded is Map && decoded['devices'] is num) {
          devices = (decoded['devices'] as num).toInt();
        }
      } catch (_) {}
      final devicePart = devices == null ? '' : ' · $devices 个设备';
      return VpsHealthProbeResult(
        healthzOk: true,
        healthzStatusCode: healthzResp.statusCode,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        healthOk: true,
        healthStatusCode: healthResp.statusCode,
        healthLatencyMs: healthWatch.elapsedMilliseconds,
        devices: devices,
        serverTimeSec: serverTimeSec,
        clockSkewSec: clockSkewSec,
        summary: '连通正常 · ${healthWatch.elapsedMilliseconds}ms$devicePart',
      );
    }

    if (healthResp.statusCode == 401) {
      if (clockSkewSec != null && clockSkewSec > 30) {
        return VpsHealthProbeResult(
          healthzOk: true,
          healthzStatusCode: healthzResp.statusCode,
          healthzLatencyMs: healthzWatch.elapsedMilliseconds,
          healthOk: false,
          healthStatusCode: healthResp.statusCode,
          healthLatencyMs: healthWatch.elapsedMilliseconds,
          serverTimeSec: serverTimeSec,
          clockSkewSec: clockSkewSec,
          summary: '本机时间与服务器偏差 ${clockSkewSec}s，请校准系统时间',
          error: 'clock_skew',
        );
      }
      return VpsHealthProbeResult(
        healthzOk: true,
        healthzStatusCode: healthzResp.statusCode,
        healthzLatencyMs: healthzWatch.elapsedMilliseconds,
        healthOk: false,
        healthStatusCode: healthResp.statusCode,
        healthLatencyMs: healthWatch.elapsedMilliseconds,
        serverTimeSec: serverTimeSec,
        clockSkewSec: clockSkewSec,
        summary: 'HMAC 签名校验失败（HTTP 401），请检查密钥配置',
        error: 'unauthorized',
      );
    }

    return VpsHealthProbeResult(
      healthzOk: true,
      healthzStatusCode: healthzResp.statusCode,
      healthzLatencyMs: healthzWatch.elapsedMilliseconds,
      healthOk: false,
      healthStatusCode: healthResp.statusCode,
      healthLatencyMs: healthWatch.elapsedMilliseconds,
      serverTimeSec: serverTimeSec,
      clockSkewSec: clockSkewSec,
      summary: '远程线路响应异常（HTTP ${healthResp.statusCode}）',
      error: 'HTTP ${healthResp.statusCode}',
    );
  }

  Future<http.Response> _getNoRedirect(
    Uri url, {
    Map<String, String>? headers,
    required Duration timeout,
  }) {
    final request = http.Request('GET', url);
    request.followRedirects = false;
    if (headers != null) request.headers.addAll(headers);
    return _client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(timeout);
  }

  static String? _headerValue(Map<String, String> headers, String lowerName) {
    final direct = headers[lowerName];
    if (direct != null) return direct;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lowerName) return entry.value;
    }
    return null;
  }

  @override
  Future<void> close() async {
    if (_ownsClient) {
      _client.close();
    }
  }
}
