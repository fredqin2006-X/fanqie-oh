import 'dart:async';
import 'dart:convert';
import 'dart:io' show TlsException;
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'webdav_http_client.dart';

class WebDavException implements Exception {
  const WebDavException(this.message);
  final String message;
  @override
  String toString() => message;
}

class WebDavConfig {
  const WebDavConfig({
    required this.directory,
    required this.username,
    required this.password,
    required this.enabled,
    this.allowInsecureTls = false,
  });
  final String directory;
  final String username;
  final String password;
  final bool enabled;
  final bool allowInsecureTls;

  Uri get fileUri {
    final uri = Uri.tryParse(directory.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const WebDavException('请输入 HTTPS WebDAV 目录地址，不要包含账号、查询参数或片段');
    }
    return uri.replace(
      path:
          '${uri.path.endsWith('/') ? uri.path : '${uri.path}/'}fqapp-sync.json',
    );
  }

  Map<String, dynamic> toJson() => {
    'directory': directory,
    'username': username,
    'password': password,
    'enabled': enabled,
    if (allowInsecureTls) 'allowInsecureTls': true,
  };

  factory WebDavConfig.fromJson(Map<String, dynamic> json) => WebDavConfig(
    directory: json['directory'] as String,
    username: json['username'] as String,
    password: json['password'] as String,
    enabled: json['enabled'] == true,
    allowInsecureTls: json['allowInsecureTls'] == true,
  );
}

class WebDavRemote {
  const WebDavRemote(this.bytes, this.etag);
  final Uint8List? bytes;
  final String? etag;
}

/// Conditional PUT prevents one device from silently replacing another's edit.
/// Redirects are deliberately not followed with the Authorization header.
class WebDavClient {
  WebDavClient(this.config, {http.Client? client, this.forSyncMetadata = false})
    : _client = client ?? _defaultClient(config);

  // Keep http.Client() for the default strict-TLS path so http.runWithClient
  // test zones continue intercepting requests; only construct a dedicated
  // IOClient when this WebDAV server explicitly skips TLS verification.
  static http.Client _defaultClient(WebDavConfig config) {
    if (!config.allowInsecureTls) return http.Client();
    return IOClient(
      createWebDavHttpClient(
        Uri.tryParse(config.directory.trim()),
        allowInsecureTls: true,
      ),
    );
  }

  final WebDavConfig config;
  final http.Client _client;
  final bool forSyncMetadata;
  static const metadataName = 'fqapp-webdav-state.json';
  static const maxBytes = 20 * 1024 * 1024;
  int get _limit => forSyncMetadata ? 64 * 1024 * 1024 : maxBytes;
  Uri get _fileUri =>
      forSyncMetadata ? config.fileUri.resolve(metadataName) : config.fileUri;

  Future<http.Response> _request(
    String method, {
    Uint8List? bytes,
    Map<String, String> headers = const {},
    Uri? uri,
  }) async {
    final request = http.Request(method, uri ?? _fileUri)
      ..followRedirects = false
      ..headers.addAll({
        // Compression proxies can weaken ETags; conditional PUT needs the
        // validator for the original representation.
        'accept-encoding': 'identity',
        'authorization':
            'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}',
        ...headers,
      });
    if (bytes != null) request.bodyBytes = bytes;
    try {
      return await (() async {
        final response = await _client.send(request);
        if ((response.contentLength ?? 0) > _limit) {
          throw const WebDavException('WebDAV 同步文件超过大小限制');
        }
        final body = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (body.length + chunk.length > _limit) {
            throw const WebDavException('WebDAV 同步文件超过大小限制');
          }
          body.add(chunk);
        }
        return http.Response.bytes(
          body.takeBytes(),
          response.statusCode,
          headers: response.headers,
        );
      })().timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw const WebDavException('WebDAV 请求超时，请检查网络后重试');
    } on TlsException {
      throw const WebDavException(
        'WebDAV HTTPS 证书验证失败；如使用内网自签证书，可在同步设置中开启“跳过 HTTPS 证书验证”',
      );
    } on http.ClientException {
      throw const WebDavException('无法连接 WebDAV，请检查地址和网络');
    }
  }

  Never _fail(String operation, int status) =>
      throw WebDavException(webDavFailure(operation, status));

  static bool _strong(String? tag) =>
      tag != null &&
      tag.length >= 2 &&
      tag.startsWith('"') &&
      tag.endsWith('"');

  static const _weakTag = WebDavException('服务器未提供强 ETag，请选择 WebDAV 兼容模式');

  /// Only run on explicit setup. Never use a sync file or a device slot.
  Future<void> verifyAccess({required bool compatible}) async {
    final random = Random.secure();
    String nonce() => List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final name = 'fqapp-probe-${nonce()}.json';
    final uri = config.fileUri.resolve(name);
    final payload = jsonEncode({'probe': nonce()});
    final prior = await _request('GET', uri: uri);
    if (prior.statusCode == 200) {
      throw const WebDavException('测试文件已存在，未改动该文件，请重试');
    }
    if (prior.statusCode != 404) _fail('读取', prior.statusCode);

    final http.Response created;
    try {
      created = await _request(
        'PUT',
        uri: uri,
        bytes: Uint8List.fromList(utf8.encode(payload)),
        headers: {
          'content-type': 'application/json; charset=utf-8',
          if (!compatible) 'if-none-match': '*',
        },
      );
      if (created.statusCode >= 500 || created.statusCode == 408) {
        _fail('写入', created.statusCode);
      }
    } on WebDavException catch (error) {
      // The server may have stored the probe before the connection dropped.
      // Delete only if we can independently identify our exact payload.
      try {
        final observed = await _request('GET', uri: uri);
        if (observed.statusCode == 200 &&
            utf8.decode(observed.bodyBytes, allowMalformed: true) == payload) {
          await _removeProbe(uri, compatible ? null : observed.headers['etag']);
        } else {
          throw const WebDavException('无法确认写入结果');
        }
      } on WebDavException {
        throw WebDavException('${error.message}。请检查同步目录中是否残留 $name');
      }
      rethrow;
    }
    if (![200, 201, 204].contains(created.statusCode)) {
      _fail('写入', created.statusCode);
    }

    // Only delete a verified payload or the exact revision we just wrote.
    // The PUT response can lack a validator even on strong ETag servers.
    var tag = compatible ? null : created.headers['etag'];
    var matched = false;
    WebDavException? verificationError;
    try {
      final saved = await _request('GET', uri: uri);
      if (saved.statusCode != 200) _fail('回读测试文件', saved.statusCode);
      matched = utf8.decode(saved.bodyBytes, allowMalformed: true) == payload;
      if (!matched) {
        throw const WebDavException('WebDAV 回读内容与写入不一致');
      }
      if (!compatible) {
        final readTag = saved.headers['etag'];
        if (!_strong(readTag)) throw _weakTag;
        tag = readTag;
      }
    } on WebDavException catch (error) {
      if (!matched && !_strong(tag)) {
        throw WebDavException('${error.message}。未删除无法核实的文件，请检查 $name');
      }
      verificationError = error;
    }
    try {
      await _removeProbe(uri, tag);
    } on WebDavException catch (cleanup) {
      if (verificationError == null) rethrow;
      throw WebDavException('${verificationError.message}。${cleanup.message}');
    }
    if (verificationError != null) throw verificationError;
  }

  Future<void> _removeProbe(Uri uri, String? tag) async {
    try {
      final removed = await _request(
        'DELETE',
        uri: uri,
        headers: {if (_strong(tag)) 'if-match': tag!},
      );
      if (![200, 204, 404].contains(removed.statusCode)) {
        _fail('清理测试文件', removed.statusCode);
      }
      final check = await _request('GET', uri: uri);
      if (check.statusCode == 200) {
        throw const WebDavException('服务器仍保留测试文件');
      }
      if (check.statusCode != 404) _fail('确认清理结果', check.statusCode);
    } on WebDavException catch (error) {
      throw WebDavException(
        '${error.message}。请检查同步目录中的 ${uri.pathSegments.last}',
      );
    }
  }

  Future<WebDavRemote> read() async {
    final response = await _request('GET');
    if (response.statusCode == 404) return const WebDavRemote(null, null);
    if (response.statusCode != 200) _fail('读取', response.statusCode);
    final etag = response.headers['etag'];
    if (!_strong(etag)) throw _weakTag;
    return WebDavRemote(response.bodyBytes, etag);
  }

  /// False means another device won this write; re-read and merge before retry.
  Future<bool> write(Uint8List bytes, String? etag) async {
    if (bytes.length > _limit) {
      throw const WebDavException('WebDAV 同步文件超过大小限制');
    }
    var response = await _request(
      'PUT',
      bytes: bytes,
      headers: {
        'content-type': 'application/json; charset=utf-8',
        if (etag == null) 'if-none-match': '*' else 'if-match': etag,
      },
    );
    if (response.statusCode == 409 || response.statusCode == 404) {
      final directory = config.fileUri.resolve('.');
      var path = '';
      for (final segment in directory.pathSegments.where((s) => s.isNotEmpty)) {
        path += '/${Uri.encodeComponent(segment)}';
        final created = await _request(
          'MKCOL',
          uri: directory.replace(path: '$path/'),
        );
        if (![200, 201, 204, 405].contains(created.statusCode)) {
          _fail('新建目录', created.statusCode);
        }
      }
      response = await _request(
        'PUT',
        bytes: bytes,
        headers: {
          'content-type': 'application/json; charset=utf-8',
          if (etag == null) 'if-none-match': '*' else 'if-match': etag,
        },
      );
    }
    if (response.statusCode == 412) return false;
    if (![200, 201, 204].contains(response.statusCode)) {
      _fail('写入', response.statusCode);
    }
    return true;
  }

  void close() => _client.close();
}
