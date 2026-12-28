import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

SecurityContext? _cachedSelfSignedContext;

String _findOpenSslExecutable() {
  final candidates = <String>[
    if (Platform.isWindows) ...[
      'openssl.exe',
      r'C:\Program Files\Git\usr\bin\openssl.exe',
      r'C:\Program Files (x86)\Git\usr\bin\openssl.exe',
    ] else
      'openssl',
  ];
  for (final candidate in candidates) {
    if (candidate.contains(Platform.pathSeparator)) {
      if (File(candidate).existsSync()) return candidate;
      continue;
    }
    try {
      final probe = Process.runSync(candidate, ['version']);
      if (probe.exitCode == 0) return candidate;
    } on ProcessException {
      // Try next candidate.
    }
  }
  if (Platform.isWindows) {
    try {
      final whereGit = Process.runSync('where', ['git']);
      if (whereGit.exitCode == 0) {
        for (final line in LineSplitter.split('${whereGit.stdout}')) {
          final gitFile = File(line.trim());
          if (!gitFile.existsSync()) continue;
          final gitRoot = gitFile.parent.parent;
          final bundled = File(
            '${gitRoot.path}${Platform.pathSeparator}usr'
            '${Platform.pathSeparator}bin${Platform.pathSeparator}openssl.exe',
          );
          if (bundled.existsSync()) return bundled.path;
        }
      }
    } on ProcessException {
      // Fall through to error.
    }
  }
  throw StateError('OpenSSL executable not found for self-signed TLS tests');
}

/// Generates an ephemeral test-only self-signed X.509 certificate for
/// `CN=pan.server.lan` (SAN `DNS:pan.server.lan`) in memory. Connecting to
/// `https://127.0.0.1:<port>` exercises both untrusted self-signed CA and
/// hostname/IP SAN mismatch against Dart's real BoringSSL verifier.
Future<SecurityContext> createSelfSignedSecurityContext() async {
  final cached = _cachedSelfSignedContext;
  if (cached != null) return cached;

  final tempDir = await Directory.systemTemp.createTemp('fqapp-tls-test-');
  try {
    final configFile = File('${tempDir.path}${Platform.pathSeparator}req.cnf');
    final keyFile = File('${tempDir.path}${Platform.pathSeparator}key.pem');
    final certFile = File('${tempDir.path}${Platform.pathSeparator}cert.pem');
    await configFile.writeAsString('''
[req]
prompt = no
distinguished_name = dn
x509_extensions = ext

[dn]
CN = pan.server.lan

[ext]
basicConstraints = CA:TRUE
subjectAltName = DNS:pan.server.lan
''');
    final openssl = _findOpenSslExecutable();
    final result = await Process.run(openssl, [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-keyout',
      keyFile.path,
      '-out',
      certFile.path,
      '-days',
      '1',
      '-config',
      configFile.path,
    ]);
    if (result.exitCode != 0) {
      throw StateError(
        'Failed to generate self-signed test cert (${result.exitCode}): '
        '${result.stderr}',
      );
    }
    final certBytes = await certFile.readAsBytes();
    final keyBytes = await keyFile.readAsBytes();
    final context = SecurityContext()
      ..useCertificateChainBytes(certBytes)
      ..usePrivateKeyBytes(keyBytes);
    _cachedSelfSignedContext = context;
    return context;
  } finally {
    await tempDir.delete(recursive: true);
  }
}

/// Minimal in-memory HTTPS WebDAV server backed by a real self-signed cert.
class SelfSignedWebDavServer {
  SelfSignedWebDavServer._(
    this._server, {
    required this.username,
    required this.password,
  }) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final String username;
  final String password;
  final Set<String> collections = {'/fqapp/'};
  final Map<String, ({Uint8List bytes, String etag})> files = {};
  final List<String> requests = [];
  int _version = 0;

  int get port => _server.port;
  String get rootUrl => 'https://127.0.0.1:$port/fqapp/';

  static Future<SelfSignedWebDavServer> start({
    String username = 'reader',
    String password = 'secret',
  }) async {
    final context = await createSelfSignedSecurityContext();
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    return SelfSignedWebDavServer._(
      server,
      username: username,
      password: password,
    );
  }

  String get _expectedAuth =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  String _normalizeDir(String path) => path.endsWith('/') ? path : '$path/';

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    requests.add('${request.method} $path');
    if (request.headers.value(HttpHeaders.authorizationHeader) !=
        _expectedAuth) {
      await request.drain<void>();
      response.statusCode = 401;
      await response.close();
      return;
    }

    if (request.method == 'PROPFIND') {
      await request.drain<void>();
      final dir = _normalizeDir(path);
      if (!collections.contains(dir)) {
        response.statusCode = 404;
        await response.close();
        return;
      }
      final baseSegments = Uri(
        path: dir,
      ).pathSegments.where((s) => s.isNotEmpty).toList();
      final buffer = StringBuffer(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<d:multistatus xmlns:d="DAV:">',
      );
      buffer.write(
        '<d:response><d:href>$dir</d:href>'
        '<d:propstat><d:prop><d:resourcetype><d:collection/>'
        '</d:resourcetype></d:prop></d:propstat></d:response>',
      );
      for (final col in collections) {
        if (col == dir || !col.startsWith(dir)) continue;
        final segs = Uri(
          path: col,
        ).pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.length != baseSegments.length + 1) continue;
        buffer.write(
          '<d:response><d:href>$col</d:href>'
          '<d:propstat><d:prop><d:resourcetype><d:collection/>'
          '</d:resourcetype></d:prop></d:propstat></d:response>',
        );
      }
      for (final filePath in files.keys) {
        if (!filePath.startsWith(dir)) continue;
        final segs = Uri(
          path: filePath,
        ).pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.length != baseSegments.length + 1) continue;
        buffer.write(
          '<d:response><d:href>$filePath</d:href>'
          '<d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat>'
          '</d:response>',
        );
      }
      buffer.write('</d:multistatus>');
      response.statusCode = 207;
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/xml; charset=utf-8',
      );
      response.write(buffer.toString());
      await response.close();
      return;
    }

    if (request.method == 'MKCOL') {
      await request.drain<void>();
      final dir = _normalizeDir(path);
      if (collections.contains(dir)) {
        response.statusCode = 405;
      } else {
        collections.add(dir);
        response.statusCode = 201;
      }
      await response.close();
      return;
    }

    if (request.method == 'GET') {
      await request.drain<void>();
      final entry = files[path];
      if (entry == null) {
        response.statusCode = 404;
      } else {
        response.statusCode = 200;
        response.headers.set('etag', entry.etag);
        response.add(entry.bytes);
      }
      await response.close();
      return;
    }

    if (request.method == 'DELETE' && path.contains('/fqapp-probe-')) {
      await request.drain<void>();
      final match = request.headers.value('if-match');
      if (match != null && files[path]?.etag != match) {
        response.statusCode = 412;
      } else {
        response.statusCode = files.remove(path) == null ? 404 : 204;
      }
      await response.close();
      return;
    }

    if (request.method == 'PUT') {
      final body = BytesBuilder(copy: false);
      await for (final chunk in request) {
        body.add(chunk);
      }
      final parent = path.substring(0, path.lastIndexOf('/') + 1);
      if (!collections.contains(parent)) {
        response.statusCode = 409;
        await response.close();
        return;
      }
      final existing = files[path];
      final ifNoneMatch = request.headers.value('if-none-match');
      final ifMatch = request.headers.value('if-match');
      if (ifNoneMatch == '*' && existing != null) {
        response.statusCode = 412;
        await response.close();
        return;
      }
      if (ifMatch != null && existing?.etag != ifMatch) {
        response.statusCode = 412;
        await response.close();
        return;
      }
      final etag = '"v${++_version}"';
      files[path] = (bytes: body.takeBytes(), etag: etag);
      response.headers.set('etag', etag);
      response.statusCode = existing == null ? 201 : 204;
      await response.close();
      return;
    }

    await request.drain<void>();
    response.statusCode = 405;
    await response.close();
  }

  Future<void> close() => _server.close(force: true);
}
