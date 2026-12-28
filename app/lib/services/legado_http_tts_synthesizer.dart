import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' as io_client;

import 'backend_transport.dart';
import 'legado_http_tts_rule.dart';

const int _maxAudioBytes = 20 * 1024 * 1024;
const int _maxJsonBytes = 1024 * 1024;

class LegadoHttpTtsException implements Exception {
  const LegadoHttpTtsException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

@immutable
class LegadoHttpTtsAudio {
  const LegadoHttpTtsAudio({required this.bytes, required this.contentType});

  final Uint8List bytes;
  final String contentType;
}

/// Executes the supported Legado URL-rule subset and extracts audio bytes.
///
/// Every network hop is validated, DNS results are pinned to the socket that
/// is actually used, redirects are rejected, and JSON audio links must remain
/// on the rule's origin. This prevents an imported response from turning into
/// a request to an unrelated LAN service.
class LegadoHttpTtsSynthesizer {
  LegadoHttpTtsSynthesizer({this.clientFactory});

  final http.Client Function()? clientFactory;

  Future<LegadoHttpTtsAudio> synthesize({
    required LegadoHttpTtsRule rule,
    required String text,
    required double rate,
    BackendRequest? cancellation,
  }) async {
    if (text.trim().isEmpty) {
      throw const LegadoHttpTtsException('没有可朗读的正文');
    }
    if (text.length > 12000) {
      throw const LegadoHttpTtsException('朗读段落超过 12000 个字符');
    }
    if (cancellation?.isCancelled == true) {
      throw BackendRequestAborted('朗读请求已取消');
    }

    try {
      final template = rule.validate();
      final url = Uri.parse(
        LegadoHttpTtsRule.expandTemplate(
          template.url.toString(),
          text: text,
          rate: rate,
        ),
      );
      _requireSameOrigin(template.url, url);
      final body = template.body == null
          ? null
          : LegadoHttpTtsRule.expandTemplate(
              template.body!,
              text: text,
              rate: rate,
            );
      final headers = <String, String>{
        for (final entry in template.headers.entries)
          entry.key: LegadoHttpTtsRule.expandTemplate(
            entry.value,
            text: text,
            rate: rate,
          ),
      };
      if (headers.values.any(
        (value) => value.contains('\r') || value.contains('\n'),
      )) {
        throw const LegadoHttpTtsException('请求头模板不能包含换行符');
      }
      if (body != null && template.contentType != null) {
        headers.putIfAbsent('content-type', () => template.contentType!);
      } else if (body != null &&
          !headers.keys.any((key) => key.toLowerCase() == 'content-type')) {
        headers['content-type'] =
            'application/x-www-form-urlencoded; charset=utf-8';
      }

      final response = await _exchange(
        rule: rule,
        uri: url,
        method: template.method,
        headers: headers,
        body: body,
        cancellation: cancellation,
      );
      if (response.status < 200 || response.status >= 300) {
        throw LegadoHttpTtsException(_statusMessage(response.status));
      }
      final mediaType = _mediaType(response.contentType);
      if (mediaType.startsWith('audio/') || _looksLikeAudio(response.bytes)) {
        return LegadoHttpTtsAudio(
          bytes: response.bytes,
          contentType: mediaType,
        );
      }

      final audio = await _parseJsonAudio(
        rule: rule,
        ruleUri: url,
        bytes: response.bytes,
        contentType: mediaType,
        cancellation: cancellation,
      );
      if (audio != null) return audio;

      final payload = _tryJson(response.bytes);
      final message = _safeMessage(
        _findText(payload, const [
          'message',
          'msg',
          'error_description',
          'error',
        ]),
      );
      throw LegadoHttpTtsException(
        message == null || message.isEmpty
            ? '服务响应中没有可识别的音频数据'
            : '语音服务错误：$message',
      );
    } on LegadoHttpTtsException {
      rethrow;
    } on BackendRequestAborted {
      rethrow;
    } on TimeoutException {
      throw const LegadoHttpTtsException('在线朗读请求超时，请检查网络或延长规则超时');
    } on FormatException catch (error) {
      throw LegadoHttpTtsException('朗读规则或服务响应格式错误：${error.message}');
    } on SocketException catch (error) {
      throw LegadoHttpTtsException(
        error.osError?.errorCode == 11001 || error.osError?.errorCode == 11002
            ? '无法解析朗读服务地址，请检查规则 URL'
            : '无法连接朗读服务，请检查网络、地址和本地网络权限',
        cause: error,
      );
    } on TlsException catch (error) {
      throw LegadoHttpTtsException('朗读服务 TLS 连接失败：${error.message}');
    } catch (error) {
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      throw LegadoHttpTtsException(
        '在线朗读请求失败：${error.runtimeType}',
        cause: error,
      );
    }
  }

  Future<_HttpBytes> _exchange({
    required LegadoHttpTtsRule rule,
    required Uri uri,
    required String method,
    required Map<String, String> headers,
    required String? body,
    required BackendRequest? cancellation,
  }) async {
    final addresses = await _validatedAddresses(uri, rule.allowLocalTarget);
    final abort = Completer<void>();
    void abortNow() {
      if (!abort.isCompleted) abort.complete();
    }

    if (cancellation != null && !cancellation.register(abortNow)) {
      throw BackendRequestAborted('朗读请求已取消');
    }

    final client =
        clientFactory?.call() ?? _pinnedClient(addresses.first, rule.timeoutMs);
    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )..followRedirects = false;
    request.headers.addAll(headers);
    if (body != null) request.bodyBytes = utf8.encode(body);

    try {
      final stream = await client
          .send(request)
          .timeout(Duration(milliseconds: rule.timeoutMs));
      if (stream.isRedirect ||
          (stream.statusCode >= 300 && stream.statusCode < 400)) {
        throw const LegadoHttpTtsException('朗读服务返回了重定向；为保护本地网络，已拒绝跳转目标');
      }
      final limit = _isJsonType(stream.headers['content-type'] ?? '')
          ? _maxJsonBytes
          : _maxAudioBytes;
      final bytes = await _readBounded(
        stream,
        limit,
      ).timeout(Duration(milliseconds: rule.timeoutMs));
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      return _HttpBytes(
        status: stream.statusCode,
        contentType: stream.headers['content-type'] ?? '',
        bytes: bytes,
      );
    } on TimeoutException {
      abortNow();
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      rethrow;
    } catch (_) {
      abortNow();
      if (cancellation?.isCancelled == true) {
        throw BackendRequestAborted('朗读请求已取消');
      }
      rethrow;
    } finally {
      cancellation?.unregister(abortNow);
      if (clientFactory == null) client.close();
    }
  }

  http.Client _pinnedClient(InternetAddress address, int timeoutMs) {
    final client = HttpClient()
      ..connectionTimeout = Duration(milliseconds: timeoutMs)
      ..findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (proxyHost != null) {
        return Future<ConnectionTask<Socket>>.error(
          const LegadoHttpTtsException('代理连接不能绕过 URL 安全检查'),
        );
      }
      return Socket.startConnect(address, uri.port);
    };
    return io_client.IOClient(client);
  }

  Future<LegadoHttpTtsAudio?> _parseJsonAudio({
    required LegadoHttpTtsRule rule,
    required Uri ruleUri,
    required Uint8List bytes,
    required String contentType,
    required BackendRequest? cancellation,
  }) async {
    if (!_isJsonType(contentType) &&
        (bytes.isEmpty || (bytes.first != 0x7b && bytes.first != 0x5b))) {
      return null;
    }
    final decoded = _tryJson(bytes);
    if (decoded == null) return null;
    final inline = _findInlineAudio(decoded);
    if (inline != null) return inline;
    return _downloadJsonAudioUrl(
      rule: rule,
      ruleUri: ruleUri,
      responseBytes: bytes,
      contentType: contentType,
      cancellation: cancellation,
    );
  }

  Future<LegadoHttpTtsAudio?> _downloadJsonAudioUrl({
    required LegadoHttpTtsRule rule,
    required Uri ruleUri,
    required Uint8List responseBytes,
    required String contentType,
    required BackendRequest? cancellation,
  }) async {
    if (!_isJsonType(contentType) &&
        (responseBytes.isEmpty ||
            (responseBytes.first != 0x7b && responseBytes.first != 0x5b))) {
      return null;
    }
    final decoded = _tryJson(responseBytes);
    final rawUrl = _findText(decoded, const [
      'audioUrl',
      'audio_url',
      'audioURL',
      'url',
      'src',
    ]);
    if (rawUrl == null || rawUrl.trim().isEmpty) return null;
    final audioUri = ruleUri.resolve(rawUrl.trim());
    _requireSameOrigin(ruleUri, audioUri);
    final audioResponse = await _exchange(
      rule: rule,
      uri: audioUri,
      method: 'GET',
      headers: const {},
      body: null,
      cancellation: cancellation,
    );
    if (audioResponse.status < 200 || audioResponse.status >= 300) {
      throw LegadoHttpTtsException('语音文件请求失败（HTTP ${audioResponse.status}）');
    }
    final type = _mediaType(audioResponse.contentType);
    if (!type.startsWith('audio/') && !_looksLikeAudio(audioResponse.bytes)) {
      throw const LegadoHttpTtsException('服务返回的音频地址不是可识别的音频文件');
    }
    return LegadoHttpTtsAudio(bytes: audioResponse.bytes, contentType: type);
  }

  static Future<Uint8List> _readBounded(
    http.StreamedResponse response,
    int limit,
  ) async {
    final builder = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in response.stream) {
      size += chunk.length;
      if (size > limit) {
        throw const LegadoHttpTtsException('朗读服务响应超过允许的大小限制');
      }
      builder.add(chunk);
    }
    if (size == 0) throw const LegadoHttpTtsException('朗读服务返回了空响应');
    return builder.takeBytes();
  }

  static Future<List<InternetAddress>> _validatedAddresses(
    Uri uri,
    bool allowLocal,
  ) async {
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.$'), '');
    if (host.isEmpty || _metadataHosts.contains(host)) {
      throw const LegadoHttpTtsException('规则地址指向了禁止访问的元数据服务');
    }
    final literal = InternetAddress.tryParse(host);
    final addresses = literal == null
        ? await InternetAddress.lookup(host)
        : [literal];
    if (addresses.isEmpty) {
      throw const LegadoHttpTtsException('朗读服务域名没有解析到 IP 地址');
    }
    for (final address in addresses) {
      if (_isMetadataAddress(address) || _isReservedAddress(address)) {
        throw const LegadoHttpTtsException('规则地址解析到了禁止访问的特殊网络地址');
      }
      if (_isLocalAddress(address) && !allowLocal) {
        throw const LegadoHttpTtsException('规则地址属于本机或内网；请在规则中明确允许本地网络目标后重试');
      }
    }
    return addresses;
  }

  static bool _isLocalAddress(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal) return true;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0], b = bytes[1];
      return a == 10 ||
          a == 127 ||
          a == 192 && b == 168 ||
          a == 172 && b >= 16 && b <= 31 ||
          a == 169 && b == 254 ||
          a == 100 && b >= 64 && b <= 127;
    }
    if (bytes.length == 16) {
      if (bytes.take(10).every((value) => value == 0) &&
          bytes[10] == 0xff &&
          bytes[11] == 0xff) {
        return _isLocalAddress(
          InternetAddress.fromRawAddress(bytes.sublist(12)),
        );
      }
      return bytes[0] & 0xfe == 0xfc;
    }
    return false;
  }

  static bool _isReservedAddress(InternetAddress address) {
    if (address == InternetAddress.anyIPv4 ||
        address == InternetAddress.anyIPv6 ||
        address.isMulticast) {
      return true;
    }
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0], b = bytes[1], c = bytes[2];
      return a == 0 ||
          a >= 224 ||
          a == 192 && b == 0 && c == 0 ||
          a == 192 && b == 0 && c == 2 ||
          a == 198 && (b == 18 || b == 19 || b == 51 && c == 100) ||
          a == 203 && b == 0 && c == 113;
    }
    return false;
  }

  static bool _isMetadataAddress(InternetAddress address) =>
      address.address == '169.254.169.254' ||
      address.address == '100.100.100.200' ||
      address.address == 'fd00:ec2::254';

  static void _requireSameOrigin(Uri source, Uri destination) {
    if (destination.scheme != source.scheme ||
        destination.host.toLowerCase() != source.host.toLowerCase() ||
        destination.port != source.port ||
        destination.userInfo.isNotEmpty ||
        destination.hasFragment ||
        !const {'http', 'https'}.contains(destination.scheme.toLowerCase())) {
      throw const LegadoHttpTtsException('音频地址必须与朗读规则使用同一服务器');
    }
  }

  static bool _looksLikeAudio(Uint8List bytes) {
    if (bytes.length < 4) return false;
    bool ascii(int i, String value) =>
        bytes.length >= i + value.length &&
        List<int>.generate(
          value.length,
          (index) => bytes[i + index],
        ).every((byte) => byte >= 0) &&
        String.fromCharCodes(bytes.sublist(i, i + value.length)) == value;
    if (ascii(0, 'ID3') ||
        ascii(0, 'RIFF') && ascii(8, 'WAVE') ||
        ascii(0, 'OggS') ||
        ascii(0, 'fLaC') ||
        ascii(4, 'ftyp')) {
      return true;
    }
    return bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0;
  }

  static Object? _tryJson(Uint8List bytes) {
    if (bytes.length > _maxJsonBytes) return null;
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return null;
    }
  }

  static LegadoHttpTtsAudio? _findInlineAudio(Object? value, [int depth = 0]) {
    if (depth > 6) return null;
    if (value is String) {
      final dataMatch = RegExp(
        r'^data:(audio/[a-zA-Z0-9.+-]+);base64,([A-Za-z0-9+/=\r\n]+)$',
      ).firstMatch(value.trim());
      final rawBase64 = dataMatch?.group(2) ?? value.trim();
      if (rawBase64.length > _maxAudioBytes * 2) return null;
      try {
        final bytes = base64.decode(rawBase64.replaceAll(RegExp(r'\s'), ''));
        if (bytes.length > _maxAudioBytes || !_looksLikeAudio(bytes)) {
          return null;
        }
        return LegadoHttpTtsAudio(
          bytes: Uint8List.fromList(bytes),
          contentType: dataMatch?.group(1) ?? 'application/octet-stream',
        );
      } on FormatException {
        return null;
      }
    }
    if (value is List) {
      if (value.isNotEmpty &&
          value.length <= _maxAudioBytes &&
          value.every(
            (element) => element is int && element >= 0 && element <= 255,
          )) {
        final bytes = Uint8List.fromList(value.cast<int>());
        if (_looksLikeAudio(bytes)) {
          return LegadoHttpTtsAudio(
            bytes: bytes,
            contentType: 'application/octet-stream',
          );
        }
      }
      for (final item in value) {
        final found = _findInlineAudio(item, depth + 1);
        if (found != null) return found;
      }
    }
    if (value is Map) {
      for (final key in const [
        'audioBase64',
        'audio_base64',
        'base64',
        'audio',
        'data',
      ]) {
        final found = _findInlineAudio(value[key], depth + 1);
        if (found != null) return found;
      }
      for (final item in value.values) {
        final found = _findInlineAudio(item, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static String? _findText(Object? value, List<String> keys, [int depth = 0]) {
    if (depth > 6 || value is! Map) return null;
    for (final key in keys) {
      final item = value[key];
      if (item is String && item.trim().isNotEmpty) return item.trim();
    }
    for (final key in const ['data', 'result', 'payload']) {
      final nested = _findText(value[key], keys, depth + 1);
      if (nested != null) return nested;
    }
    return null;
  }

  static String? _safeMessage(String? value) {
    if (value == null) return null;
    final safe = value
        .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '<地址>')
        .replaceAll(
          RegExp(
            r'(token|secret|password|authorization|cookie)\s*[:=]\s*\S+',
            caseSensitive: false,
          ),
          r'$1=<已隐藏>',
        )
        .trim();
    return safe.substring(0, safe.length.clamp(0, 240));
  }

  static String _statusMessage(int status) => switch (status) {
    401 || 403 => '朗读服务拒绝访问（HTTP $status），请检查令牌或认证配置',
    404 => '朗读规则地址不存在（HTTP 404）',
    429 => '朗读服务请求过于频繁（HTTP 429），请稍后重试',
    >= 500 => '朗读服务暂时不可用（HTTP $status）',
    _ => '朗读服务请求失败（HTTP $status）',
  };

  static bool _isJsonType(String value) => value.toLowerCase().contains('json');

  static String _mediaType(String value) =>
      value.split(';').first.trim().toLowerCase();
}

const _metadataHosts = {
  'metadata',
  'metadata.google.internal',
  'metadata.google',
  'instance-data',
};

class _HttpBytes {
  const _HttpBytes({
    required this.status,
    required this.contentType,
    required this.bytes,
  });

  final int status;
  final String contentType;
  final Uint8List bytes;
}
