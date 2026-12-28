import 'dart:io';

/// Normalizes a URI host for exact comparison with `badCertificateCallback`'s
/// `host` argument (lowercased, without optional IPv6 brackets or trailing dot).
String normalizeWebDavTlsHost(String host) {
  var value = host.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']') && value.length > 2) {
    value = value.substring(1, value.length - 1);
  }
  while (value.endsWith('.') && value.length > 1) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

bool isJianguoyunWebDav(Uri? uri) =>
    uri != null && normalizeWebDavTlsHost(uri.host) == 'dav.jianguoyun.com';

String webDavFailure(String operation, int status) {
  final reason = switch (status) {
    400 when operation == '新建目录' => '请尝试更短的目录名，或选择已有目录',
    401 => '认证失败，请检查账号和应用密码',
    403 => switch (operation) {
      '新建目录' => '没有创建目录的权限，请选择已有的可写目录',
      '写入' => '目录不可写，请选择有写入权限的独立文件夹',
      '清理测试文件' => '没有删除权限，请检查目录权限',
      _ => '没有读取权限，请检查目录授权',
    },
    301 || 302 || 307 || 308 => '地址发生重定向，请填写最终目录地址',
    404 || 409 => '目录或文件不存在，请检查同步目录',
    412 => '文件已变化，请重新检查目录',
    507 => '存储空间不足',
    _ => '请检查服务器设置',
  };
  return 'WebDAV $operation失败（HTTP $status），$reason';
}

/// Returns whether [host]:[port] matches the configured HTTPS [endpoint] so
/// certificate bypass never applies to any other origin.
bool matchesWebDavTlsEndpoint(Uri endpoint, String host, int port) {
  if (endpoint.scheme != 'https' || endpoint.host.isEmpty) return false;
  final expectedPort = endpoint.hasPort ? endpoint.port : 443;
  return normalizeWebDavTlsHost(host) ==
          normalizeWebDavTlsHost(endpoint.host) &&
      port == expectedPort;
}

/// Creates a dedicated `dart:io` [HttpClient] scoped solely to WebDAV sync.
///
/// When [allowInsecureTls] is true, certificate verification is relaxed only
/// on this client instance and only for the exact host and port of [endpoint].
/// Global [HttpOverrides] is never touched, so unrelated App traffic stays
/// under strict TLS verification.
HttpClient createWebDavHttpClient(
  Uri? endpoint, {
  bool allowInsecureTls = false,
  Duration connectionTimeout = const Duration(seconds: 20),
}) {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  if (allowInsecureTls &&
      endpoint != null &&
      endpoint.scheme == 'https' &&
      endpoint.host.isNotEmpty) {
    client.badCertificateCallback =
        (X509Certificate _, String host, int port) =>
            matchesWebDavTlsEndpoint(endpoint, host, port);
  }
  return client;
}
