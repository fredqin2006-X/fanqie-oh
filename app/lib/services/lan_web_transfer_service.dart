import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'imported_book_store.dart';
import 'shelf_store.dart';

const _maxUploadBytes = 32 * 1024 * 1024;
const _maxPendingPreviews = 3;
const _maxSessions = 4;

/// One explicitly selected IPv4 interface and the subnet used to scope peers.
class LanWebInterface {
  const LanWebInterface({
    required this.name,
    required this.address,
    required this.prefixLength,
  });

  final String name;
  final InternetAddress address;
  final int prefixLength;

  String get scope => '${_networkAddress(address, prefixLength)}/$prefixLength';

  bool contains(InternetAddress peer) =>
      _sameIpv4Subnet(address, peer, prefixLength);

  bool get isUsable =>
      address.type == InternetAddressType.IPv4 &&
      !address.isLoopback &&
      prefixLength >= 1 &&
      prefixLength <= 32 &&
      _isPrivateLanAddress(address);

  static Future<List<LanWebInterface>> discover() async {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
      type: InternetAddressType.IPv4,
    );
    final result = <LanWebInterface>[];
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        final candidate = LanWebInterface(
          name: interface.name,
          address: InternetAddress(address.address),
          // Dart 3.12 (Flutter-OH) does not expose the interface prefix, so
          // assume the common home/office /24. Peers outside it are refused even
          // when the real subnet is larger.
          prefixLength: 24,
        );
        if (candidate.isUsable) result.add(candidate);
      }
    }
    result.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0
          ? byName
          : a.address.address.compareTo(b.address.address);
    });
    return List.unmodifiable(result);
  }
}

@immutable
class LanWebTransferStatus {
  const LanWebTransferStatus({
    required this.isRunning,
    required this.isStarting,
    this.bindAddress,
    this.port,
    this.scope,
    this.startedAt,
    this.pairingExpiresAt,
    this.stopsAt,
    this.activeSessions = 0,
    this.closedReason = '服务已关闭（默认关闭）',
  });

  final bool isRunning;
  final bool isStarting;
  final String? bindAddress;
  final int? port;
  final String? scope;
  final DateTime? startedAt;
  final DateTime? pairingExpiresAt;
  final DateTime? stopsAt;
  final int activeSessions;
  final String closedReason;

  String? get url => isRunning && bindAddress != null && port != null
      ? 'http://$bindAddress:$port/'
      : null;
}

@immutable
class LanWebTransferCredentials {
  const LanWebTransferCredentials({
    required this.pairingToken,
    required this.pairingExpiresAt,
  });

  final String pairingToken;
  final DateTime pairingExpiresAt;
}

/// A short-lived, same-subnet web manager for local TXT and EPUB imports.
///
/// This service is deliberately independent of the Rust-backed core: it owns
/// its Dart HttpServer and does not change the core's HTTP contract.
class LanWebTransferService extends ChangeNotifier {
  LanWebTransferService({
    ImportedBookStore? importedBookStore,
    ShelfStore? shelfStore,
    Future<Directory> Function()? stagingDirectoryProvider,
    this.bindAddressForTest,
    DateTime Function()? clock,
    int? maxUploadBytes,
    this.pairingTokenTtl = const Duration(minutes: 2),
    this.sessionTtl = const Duration(minutes: 10),
    this.maxServerLifetime = const Duration(minutes: 15),
  }) : maxUploadBytes =
           maxUploadBytes == null || maxUploadBytes > _maxUploadBytes
           ? _maxUploadBytes
           : maxUploadBytes,
       _importedBookStore = importedBookStore ?? ImportedBookStore.instance,
       _shelfStore = shelfStore ?? ShelfStore.instance,
       _stagingDirectoryProvider =
           stagingDirectoryProvider ?? getTemporaryDirectory,
       _clock = clock ?? DateTime.now;

  static final LanWebTransferService instance = LanWebTransferService();

  final ImportedBookStore _importedBookStore;
  final ShelfStore _shelfStore;
  final Future<Directory> Function() _stagingDirectoryProvider;
  @visibleForTesting
  final InternetAddress Function(LanWebInterface)? bindAddressForTest;
  final DateTime Function() _clock;
  final int maxUploadBytes;
  final Duration pairingTokenTtl;
  final Duration sessionTtl;
  final Duration maxServerLifetime;
  final Random _random = Random.secure();

  HttpServer? _server;
  Directory? _stagingRoot;
  Timer? _maxLifetimeTimer;
  Timer? _expiryTimer;
  LanWebInterface? _selectedInterface;
  LanWebTransferStatus _status = const LanWebTransferStatus(
    isRunning: false,
    isStarting: false,
  );
  String? _pairingTokenHash;
  DateTime? _pairingTokenExpiresAt;
  final Map<String, _LanSession> _sessions = {};
  final Map<String, List<DateTime>> _pairingAttempts = {};
  final Map<String, _PendingUpload> _pendingUploads = {};
  final Set<Future<void>> _handlers = {};
  int _generation = 0;
  bool _stopping = false;
  bool _uploadInProgress = false;
  Future<void>? _stopFuture;

  LanWebTransferStatus get status => _status;

  static Future<List<LanWebInterface>> discoverInterfaces() async {
    try {
      return await LanWebInterface.discover();
    } on SocketException {
      return const [];
    } on OSError {
      return const [];
    }
  }

  Future<LanWebTransferCredentials> start(LanWebInterface interface) async {
    final stopping = _stopFuture;
    if (stopping != null) {
      await stopping;
      return start(interface);
    }
    if (_server != null || _status.isStarting) {
      throw StateError('局域网管理服务已经开启');
    }
    if (!interface.isUsable && bindAddressForTest == null) {
      throw const FormatException('请选择有效的本机私有 IPv4 网络地址');
    }

    final generation = ++_generation;
    _stopping = false;
    _selectedInterface = interface;
    _status = LanWebTransferStatus(
      isRunning: false,
      isStarting: true,
      scope: interface.scope,
      closedReason: '正在启动',
    );
    notifyListeners();

    Directory? stagingRoot;
    HttpServer? server;
    try {
      final temp = await _stagingDirectoryProvider();
      stagingRoot = Directory(
        '${temp.path}${Platform.pathSeparator}fqapp-lan-transfer-${_randomToken(12)}',
      );
      await stagingRoot.create();
      if (generation != _generation) throw StateError('服务启动已取消');

      final address = bindAddressForTest?.call(interface) ?? interface.address;
      server = await HttpServer.bind(address, 0, shared: false);
      if (generation != _generation) throw StateError('服务启动已取消');

      final now = _clock();
      final token = _randomToken(32);
      _server = server;
      _stagingRoot = stagingRoot;
      _pairingTokenHash = _digest(token);
      _pairingTokenExpiresAt = now.add(pairingTokenTtl);
      _pendingUploads.clear();
      _sessions.clear();
      _pairingAttempts.clear();
      _uploadInProgress = false;
      _status = LanWebTransferStatus(
        isRunning: true,
        isStarting: false,
        bindAddress: address.address,
        port: server.port,
        scope: interface.scope,
        startedAt: now,
        pairingExpiresAt: _pairingTokenExpiresAt,
        stopsAt: now.add(maxServerLifetime),
        closedReason: '',
      );
      server.listen(
        _trackRequest,
        onError: (_) => unawaited(stop(reason: '监听异常，服务已关闭')),
      );
      _maxLifetimeTimer = Timer(maxServerLifetime, () {
        unawaited(stop(reason: '已达到最长开启时限'));
      });
      _expiryTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        _expireState();
      });
      notifyListeners();
      return LanWebTransferCredentials(
        pairingToken: token,
        pairingExpiresAt: _pairingTokenExpiresAt!,
      );
    } catch (error) {
      if (server != null) await server.close(force: true);
      if (stagingRoot != null && await stagingRoot.exists()) {
        await stagingRoot.delete(recursive: true);
      }
      if (generation == _generation) {
        _server = null;
        _stagingRoot = null;
        _status = LanWebTransferStatus(
          isRunning: false,
          isStarting: false,
          scope: interface.scope,
          closedReason: '启动失败：${_safeError(error)}',
        );
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> stop({String reason = '用户已关闭'}) {
    final active = _stopFuture;
    if (active != null) return active;
    late final Future<void> tracked;
    tracked = _stopInternal(reason).whenComplete(() {
      if (identical(_stopFuture, tracked)) _stopFuture = null;
    });
    _stopFuture = tracked;
    return tracked;
  }

  Future<void> _stopInternal(String reason) async {
    if (_stopping) return;
    if (_server == null && !_status.isStarting) {
      _status = LanWebTransferStatus(
        isRunning: false,
        isStarting: false,
        closedReason: reason,
      );
      notifyListeners();
      return;
    }
    _stopping = true;
    ++_generation;
    _maxLifetimeTimer?.cancel();
    _maxLifetimeTimer = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _pairingTokenHash = null;
    _pairingTokenExpiresAt = null;
    _sessions.clear();
    _pendingUploads.clear();
    _pairingAttempts.clear();
    _uploadInProgress = false;
    final server = _server;
    _server = null;
    _status = LanWebTransferStatus(
      isRunning: false,
      isStarting: false,
      scope: _selectedInterface?.scope,
      closedReason: '正在关闭',
    );
    notifyListeners();

    await server?.close(force: true);
    final handlers = List<Future<void>>.of(_handlers);
    if (handlers.isNotEmpty) {
      await Future.wait(
        handlers,
      ).timeout(const Duration(seconds: 3), onTimeout: () => const <void>[]);
    }
    await _deleteStagingRoot();
    _selectedInterface = null;
    _stopping = false;
    _status = LanWebTransferStatus(
      isRunning: false,
      isStarting: false,
      closedReason: reason,
    );
    notifyListeners();
  }

  void _trackRequest(HttpRequest request) {
    late final Future<void> task;
    task = _handleSafely(request).whenComplete(() => _handlers.remove(task));
    _handlers.add(task);
  }

  Future<void> _handleSafely(HttpRequest request) async {
    final generation = _generation;
    try {
      await _handle(request, generation);
    } catch (_) {
      try {
        await _json(request.response, HttpStatus.internalServerError, {
          'error': '请求处理失败',
        });
      } catch (_) {}
    }
  }

  Future<void> _handle(HttpRequest request, int generation) async {
    if (_stopping || generation != _generation || _server == null) {
      await _json(request.response, HttpStatus.serviceUnavailable, {
        'error': '服务已关闭',
      });
      return;
    }
    final scope = _selectedInterface;
    final peer = request.connectionInfo?.remoteAddress;
    if (scope == null || peer == null || !scope.contains(peer)) {
      await _json(request.response, HttpStatus.forbidden, {
        'error': '来源不在允许的网络范围内',
      });
      return;
    }
    if (!_validHost(request)) {
      await _json(request.response, HttpStatus.forbidden, {'error': '请求主机不匹配'});
      return;
    }

    final path = request.uri.path;
    if (path == '/' && request.method == 'GET') {
      await _html(request.response, _managementPage);
      return;
    }
    if (!path.startsWith('/api/')) {
      await _json(request.response, HttpStatus.notFound, {'error': '未找到'});
      return;
    }
    if (!_validFetchSite(request)) {
      await _json(request.response, HttpStatus.forbidden, {'error': '跨站请求已拒绝'});
      return;
    }

    if (path == '/api/session' && request.method == 'POST') {
      if (!_validOrigin(request)) {
        await _json(request.response, HttpStatus.forbidden, {
          'error': '来源验证失败',
        });
        return;
      }
      await _pair(request, peer, generation);
      return;
    }

    final session = _authorizedSession(request);
    if (session == null) {
      await _json(request.response, HttpStatus.unauthorized, {
        'error': '会话无效或已过期',
      });
      return;
    }
    if (request.method != 'GET' && !_validOrigin(request)) {
      await _json(request.response, HttpStatus.forbidden, {'error': '来源验证失败'});
      return;
    }
    if (request.method != 'GET' && !_validCsrf(request, session)) {
      await _json(request.response, HttpStatus.forbidden, {
        'error': 'CSRF 验证失败',
      });
      return;
    }

    if (path == '/api/books' && request.method == 'GET') {
      await _listBooks(request.response);
      return;
    }
    if (path == '/api/uploads/preview' && request.method == 'PUT') {
      await _previewUpload(request, session);
      return;
    }
    final uploadPath = RegExp(
      r'^/api/uploads/([A-Za-z0-9_-]+)(?:/(confirm))?$',
    ).firstMatch(path);
    if (uploadPath != null &&
        request.method == 'DELETE' &&
        uploadPath[2] == null) {
      await _cancelUpload(request.response, uploadPath[1]!, session);
      return;
    }
    if (uploadPath != null &&
        request.method == 'POST' &&
        uploadPath[2] == 'confirm') {
      await _confirmUpload(request, uploadPath[1]!, session, generation);
      return;
    }
    if (path == '/api/session/logout' && request.method == 'POST') {
      await _logout(request.response, session);
      return;
    }
    await _json(request.response, HttpStatus.notFound, {'error': '未找到'});
  }

  Future<void> _pair(
    HttpRequest request,
    InternetAddress peer,
    int generation,
  ) async {
    final attemptKey = peer.address;
    final now = _clock();
    final recent = (_pairingAttempts[attemptKey] ?? const <DateTime>[])
        .where((time) => now.difference(time) < const Duration(minutes: 1))
        .toList();
    if (recent.length >= 8) {
      _pairingAttempts[attemptKey] = recent;
      await _json(request.response, HttpStatus.tooManyRequests, {
        'error': '尝试过多，请稍后重试',
      });
      return;
    }
    recent.add(now);
    _pairingAttempts[attemptKey] = recent;
    if (request.contentLength > 4096) {
      await _json(request.response, HttpStatus.requestEntityTooLarge, {
        'error': '请求过大',
      });
      return;
    }
    final body = await _readJson(request, 4096);
    final supplied = body['token'];
    final expected = _pairingTokenHash;
    final expiresAt = _pairingTokenExpiresAt;
    if (supplied is! String ||
        expected == null ||
        expiresAt == null ||
        !_clock().isBefore(expiresAt) ||
        !_constantTimeEquals(_digest(supplied), expected)) {
      await _json(request.response, HttpStatus.unauthorized, {
        'error': '配对 token 错误或已过期',
      });
      return;
    }
    _expireState();
    if (_sessions.length >= _maxSessions) {
      await _json(request.response, HttpStatus.tooManyRequests, {
        'error': '会话数量已满',
      });
      return;
    }
    if (generation != _generation || _server == null) {
      await _json(request.response, HttpStatus.serviceUnavailable, {
        'error': '服务已关闭',
      });
      return;
    }
    final sessionToken = _randomToken(32);
    final csrfToken = _randomToken(24);
    final session = _LanSession(
      tokenHash: _digest(sessionToken),
      csrfHash: _digest(csrfToken),
      expiresAt: now.add(sessionTtl),
    );
    _sessions[session.tokenHash] = session;
    _refreshStatusSessions();
    await _json(request.response, HttpStatus.created, {
      'token': sessionToken,
      'csrfToken': csrfToken,
      'expiresAt': session.expiresAt.toIso8601String(),
    });
  }

  _LanSession? _authorizedSession(HttpRequest request) {
    _expireState();
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return null;
    }
    final token = authorization.substring('Bearer '.length).trim();
    if (token.isEmpty) return null;
    final hash = _digest(token);
    final session = _sessions[hash];
    if (session == null || !_clock().isBefore(session.expiresAt)) return null;
    return session;
  }

  Future<void> _listBooks(HttpResponse response) async {
    if (!_shelfStore.isReady) await _shelfStore.init();
    final books = <Map<String, String>>[];
    for (final record in _shelfStore.records()) {
      final item = record.item;
      if (item.kind != 'book' || !ImportedBookStore.isLocalBookId(item.id)) {
        continue;
      }
      final book = await _importedBookStore.book(item.id);
      if (book == null) continue;
      books.add({
        'title': book.title,
        'author': book.author,
        'format': book.format,
      });
    }
    await _json(response, HttpStatus.ok, {'books': books});
  }

  Future<void> _previewUpload(HttpRequest request, _LanSession session) async {
    if (_uploadInProgress) {
      await _json(request.response, HttpStatus.conflict, {'error': '已有上传正在处理'});
      return;
    }
    _expireState();
    if (_pendingUploads.length >= _maxPendingPreviews) {
      await _json(request.response, HttpStatus.conflict, {
        'error': '待确认上传已满，请先确认或取消',
      });
      return;
    }
    final fileName = _safeFileName(request.uri.queryParameters['filename']);
    if (fileName == null) {
      await _json(request.response, HttpStatus.badRequest, {
        'error': '仅支持 TXT 或 EPUB 文件',
      });
      return;
    }
    if (request.contentLength > maxUploadBytes) {
      await _json(request.response, HttpStatus.requestEntityTooLarge, {
        'error': '文件超过当前大小上限',
      });
      return;
    }
    final root = _stagingRoot;
    if (root == null) {
      await _json(request.response, HttpStatus.serviceUnavailable, {
        'error': '服务已关闭',
      });
      return;
    }

    _uploadInProgress = true;
    final id = _randomToken(18);
    final extension = fileName
        .substring(fileName.lastIndexOf('.'))
        .toLowerCase();
    final staged = File('${root.path}${Platform.pathSeparator}$id$extension');
    try {
      final size = await _writeBoundedUpload(request, staged);
      if (size == 0) throw const FormatException('文件内容为空');
      final bytes = await staged.readAsBytes();
      final preview = await Isolate.run<Map<String, Object?>>(() {
        final parsed = parseImportedBookBytes(fileName: fileName, bytes: bytes);
        return {
          'title': parsed.title,
          'author': parsed.author,
          'format': parsed.format,
          'chapterCount': parsed.chapters.length,
        };
      });
      final expiresAt = session.expiresAt;
      _pendingUploads[id] = _PendingUpload(
        id: id,
        file: staged,
        fileName: fileName,
        sessionHash: session.tokenHash,
        expiresAt: expiresAt,
        title: preview['title']! as String,
        author: preview['author']! as String,
        format: preview['format']! as String,
        chapterCount: preview['chapterCount']! as int,
        size: size,
      );
      await _json(request.response, HttpStatus.created, {
        'id': id,
        'title': preview['title'],
        'author': preview['author'],
        'format': preview['format'],
        'chapterCount': preview['chapterCount'],
        'size': size,
        'expiresAt': expiresAt.toIso8601String(),
      });
    } on FormatException catch (error) {
      await _deleteFile(staged);
      await _json(request.response, HttpStatus.badRequest, {
        'error': _safeError(error),
      });
    } on _UploadTooLarge {
      await _deleteFile(staged);
      await _json(request.response, HttpStatus.requestEntityTooLarge, {
        'error': '文件超过 32 MB 上限',
      });
    } on SocketException {
      await _deleteFile(staged);
      await _json(request.response, HttpStatus.badRequest, {'error': '上传未完成'});
    } catch (_) {
      await _deleteFile(staged);
      await _json(request.response, HttpStatus.badRequest, {
        'error': '文件无法预览，请检查 TXT/EPUB 格式',
      });
    } finally {
      _uploadInProgress = false;
    }
  }

  Future<void> _confirmUpload(
    HttpRequest request,
    String id,
    _LanSession session,
    int generation,
  ) async {
    final upload = _pendingUploads[id];
    if (upload == null || upload.sessionHash != session.tokenHash) {
      await _json(request.response, HttpStatus.notFound, {'error': '预览已取消或过期'});
      return;
    }
    if (!_clock().isBefore(upload.expiresAt)) {
      _pendingUploads.remove(id);
      await _deleteFile(upload.file);
      await _json(request.response, HttpStatus.gone, {'error': '预览已过期'});
      return;
    }
    if (request.contentLength > 4096) {
      await _json(request.response, HttpStatus.requestEntityTooLarge, {
        'error': '请求过大',
      });
      return;
    }
    await _readJson(request, 4096);
    _pendingUploads.remove(id);
    ImportedBook? imported;
    try {
      if (generation != _generation || _server == null) {
        throw StateError('服务已关闭');
      }
      final bytes = await upload.file.readAsBytes();
      imported = await _importedBookStore.importBytes(
        fileName: upload.fileName,
        bytes: bytes,
      );
      if (!_shelfStore.isReady) await _shelfStore.init();
      await _shelfStore.add(imported.toMediaItem());
      if (!_shelfStore.containsItem(imported.toMediaItem())) {
        throw StateError('本机书架暂不可用');
      }
    } on FormatException catch (error) {
      if (imported != null) await _rollbackImport(imported);
      await _deleteFile(upload.file);
      await _json(request.response, HttpStatus.badRequest, {
        'error': _safeError(error),
      });
      return;
    } catch (_) {
      if (imported != null) await _rollbackImport(imported);
      await _deleteFile(upload.file);
      await _json(request.response, HttpStatus.internalServerError, {
        'error': '导入失败，本机书架未确认更新',
      });
      return;
    }
    await _deleteFile(upload.file);
    await _json(request.response, HttpStatus.ok, {
      'title': imported.title,
      'author': imported.author,
      'format': imported.format,
      'addedToShelf': true,
    });
  }

  Future<void> _rollbackImport(ImportedBook book) async {
    try {
      if (_shelfStore.isReady) {
        await _shelfStore.removeKeys([ShelfStore.keyOf(book.toMediaItem())]);
      }
    } catch (_) {}
    try {
      await _importedBookStore.deleteBook(book.id);
    } catch (_) {}
  }

  Future<void> _cancelUpload(
    HttpResponse response,
    String id,
    _LanSession session,
  ) async {
    final upload = _pendingUploads[id];
    if (upload == null || upload.sessionHash != session.tokenHash) {
      await _json(response, HttpStatus.notFound, {'error': '预览已取消或过期'});
      return;
    }
    _pendingUploads.remove(id);
    await _deleteFile(upload.file);
    await _json(response, HttpStatus.ok, {'cancelled': true});
  }

  Future<void> _logout(HttpResponse response, _LanSession session) async {
    _sessions.remove(session.tokenHash);
    final uploads = _pendingUploads.values
        .where((upload) => upload.sessionHash == session.tokenHash)
        .toList();
    for (final upload in uploads) {
      _pendingUploads.remove(upload.id);
      await _deleteFile(upload.file);
    }
    _refreshStatusSessions();
    await _json(response, HttpStatus.ok, {'loggedOut': true});
  }

  Future<int> _writeBoundedUpload(HttpRequest request, File target) async {
    await target.create(exclusive: true);
    final sink = target.openWrite(mode: FileMode.write);
    var size = 0;
    try {
      await for (final chunk in request.timeout(const Duration(seconds: 60))) {
        size += chunk.length;
        if (size > maxUploadBytes) throw const _UploadTooLarge();
        sink.add(chunk);
      }
      await sink.flush();
      return size;
    } finally {
      await sink.close();
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request, int limit) async {
    final bytes = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in request.timeout(const Duration(seconds: 10))) {
      size += chunk.length;
      if (size > limit) throw const FormatException('请求过大');
      bytes.add(chunk);
    }
    final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('请求格式无效');
    }
    return decoded;
  }

  void _expireState() {
    final now = _clock();
    final expiredSessions = _sessions.entries
        .where((entry) => !now.isBefore(entry.value.expiresAt))
        .map((entry) => entry.key)
        .toSet();
    for (final expired in expiredSessions) {
      _sessions.remove(expired);
    }
    final expired = _pendingUploads.values
        .where(
          (upload) =>
              !now.isBefore(upload.expiresAt) ||
              expiredSessions.contains(upload.sessionHash),
        )
        .toList();
    for (final upload in expired) {
      _pendingUploads.remove(upload.id);
      unawaited(_deleteFile(upload.file));
    }
    _refreshStatusSessions();
  }

  void _refreshStatusSessions() {
    if (!_status.isRunning || _status.activeSessions == _sessions.length) {
      return;
    }
    _status = LanWebTransferStatus(
      isRunning: _status.isRunning,
      isStarting: _status.isStarting,
      bindAddress: _status.bindAddress,
      port: _status.port,
      scope: _status.scope,
      startedAt: _status.startedAt,
      pairingExpiresAt: _status.pairingExpiresAt,
      stopsAt: _status.stopsAt,
      activeSessions: _sessions.length,
      closedReason: _status.closedReason,
    );
    notifyListeners();
  }

  bool _validHost(HttpRequest request) {
    final status = _status;
    return request.headers.value(HttpHeaders.hostHeader) ==
        '${status.bindAddress}:${status.port}';
  }

  bool _validOrigin(HttpRequest request) =>
      _status.url != null &&
      request.headers.value('origin') ==
          _status.url!.substring(0, _status.url!.length - 1);

  bool _validFetchSite(HttpRequest request) {
    final value = request.headers.value('sec-fetch-site');
    return value == null || value == 'same-origin';
  }

  bool _validCsrf(HttpRequest request, _LanSession session) {
    final raw = request.headers.value('x-csrf-token');
    return raw != null && _constantTimeEquals(_digest(raw), session.csrfHash);
  }

  Future<void> _html(HttpResponse response, String body) async {
    _setSecurityHeaders(response);
    response.headers.contentType = ContentType.html;
    response.headers.set(
      'Content-Security-Policy',
      "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
    );
    response.headers.set('X-Frame-Options', 'DENY');
    response.write(body);
    await response.close();
  }

  Future<void> _json(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) async {
    _setSecurityHeaders(response);
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  void _setSecurityHeaders(HttpResponse response) {
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set('Cross-Origin-Resource-Policy', 'same-origin');
    response.headers.set('X-Frame-Options', 'DENY');
  }

  String _randomToken(int byteLength) {
    final bytes = List<int>.generate(byteLength, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

  Future<void> _deleteStagingRoot() async {
    final root = _stagingRoot;
    _stagingRoot = null;
    if (root == null) return;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on FileSystemException {
      // Stop remains fail-closed if the temporary filesystem refuses cleanup.
    }
  }

  static Future<void> _deleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Expiry and cancel remain fail-closed; the service root is also removed
      // when the settings page closes.
    }
  }

  static bool _constantTimeEquals(String left, String right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var index = 0; index < left.length; index++) {
      difference |= left.codeUnitAt(index) ^ right.codeUnitAt(index);
    }
    return difference == 0;
  }
}

class _LanSession {
  const _LanSession({
    required this.tokenHash,
    required this.csrfHash,
    required this.expiresAt,
  });

  final String tokenHash;
  final String csrfHash;
  final DateTime expiresAt;
}

class _PendingUpload {
  const _PendingUpload({
    required this.id,
    required this.file,
    required this.fileName,
    required this.sessionHash,
    required this.expiresAt,
    required this.title,
    required this.author,
    required this.format,
    required this.chapterCount,
    required this.size,
  });

  final String id;
  final File file;
  final String fileName;
  final String sessionHash;
  final DateTime expiresAt;
  final String title;
  final String author;
  final String format;
  final int chapterCount;
  final int size;
}

class _UploadTooLarge implements Exception {
  const _UploadTooLarge();
}

const _managementPage = r'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer"><title>局域网传书</title>
<style>
:root{color-scheme:light dark;font:16px system-ui,sans-serif;--accent:#b44539;--line:#85858555;--panel:#88888812}*{box-sizing:border-box}body{margin:0 auto;padding:24px 18px 56px;max-width:760px;line-height:1.55}h1{font-size:1.6rem;margin:0 0 4px}h2{font-size:1.1rem;margin:0 0 12px}p{margin:8px 0;color:color-mix(in srgb,currentColor 76%,transparent)}.panel{border:1px solid var(--line);border-radius:18px;background:var(--panel);padding:18px;margin:16px 0}label{display:block;font-weight:650;margin:12px 0 6px}input,button{font:inherit;border-radius:10px;padding:10px 12px}input[type=password],input[type=file]{width:100%;border:1px solid var(--line);background:transparent}button{border:0;background:var(--accent);color:#fff;font-weight:650;cursor:pointer;margin:8px 8px 0 0}button.secondary{background:transparent;color:inherit;border:1px solid var(--line)}button:disabled{opacity:.55;cursor:default}.row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}.status{min-height:1.5em;color:var(--accent);font-weight:600}.book{border-top:1px solid var(--line);padding:10px 0}.muted{font-size:.9rem;opacity:.76}.preview{border:1px dashed var(--line);border-radius:12px;padding:14px;margin-top:12px}.danger{color:#b33}ul{padding-left:22px}
</style></head>
<body>
<h1>局域网传书</h1><p>本页面仅用于管理本机 TXT / EPUB 导入。上传文件会先预览，确认后才写入本机书架。</p>
<section class="panel" id="pairPanel"><h2>连接本机</h2><label for="pairToken">在本机设置页显示的短期配对 token</label><input id="pairToken" type="password" autocomplete="off" spellcheck="false"><div class="row"><button id="connect">连接</button></div><p class="muted">配对 token 和会话都将在短时间后失效。连接只接受本机显示的地址和同一网络范围内的设备。</p></section>
<main id="app" hidden><section class="panel"><div class="row" style="justify-content:space-between"><h2>本机书架</h2><button class="secondary" id="refresh">刷新</button></div><div id="books"></div></section>
<section class="panel"><h2>上传 TXT / EPUB</h2><label for="file">选择文件（最大 32 MB）</label><input id="file" type="file" accept=".txt,.epub,text/plain,application/epub+zip"><div class="row"><button id="upload">上传并预览</button></div><div id="preview"></div></section>
<section class="panel"><button class="secondary" id="disconnect">断开此会话</button><span class="muted" id="sessionInfo"></span></section></main>
<p class="status" id="message" role="status" aria-live="polite"></p>
<script>
(()=>{const $=id=>document.getElementById(id),message=$('message');let session=null,previewId=null;const say=text=>{message.textContent=text};const saved=()=>{try{return JSON.parse(sessionStorage.getItem('lan-session')||'null')}catch(_){return null}};const api=async(path,options={})=>{const headers=new Headers(options.headers||{});if(session){headers.set('Authorization','Bearer '+session.token);headers.set('X-CSRF-Token',session.csrfToken)}const response=await fetch(path,{...options,headers,cache:'no-store',credentials:'omit',redirect:'error'});let body={};try{body=await response.json()}catch(_){}if(!response.ok)throw new Error(body.error||('请求失败（'+response.status+'）'));return body};const unlock=async token=>{const result=await api('/api/session',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({token})});session={token:result.token,csrfToken:result.csrfToken,expiresAt:result.expiresAt};sessionStorage.setItem('lan-session',JSON.stringify(session));$('pairPanel').hidden=true;$('app').hidden=false;$('sessionInfo').textContent='会话到期：'+new Date(result.expiresAt).toLocaleTimeString();await refreshBooks()};const refreshBooks=async()=>{const data=await api('/api/books');const root=$('books');root.replaceChildren();if(!data.books.length){root.textContent='书架中还没有本机导入书籍。';return}for(const book of data.books){const row=document.createElement('div');row.className='book';const title=document.createElement('strong');title.textContent=book.title;const meta=document.createElement('div');meta.className='muted';meta.textContent=(book.author||'作者未知')+' · '+book.format.toUpperCase();row.append(title,meta);root.append(row)}};$('connect').onclick=async()=>{try{say('正在连接…');await unlock($('pairToken').value.trim());say('连接成功')}catch(error){say(error.message)}};$('refresh').onclick=async()=>{try{await refreshBooks();say('书架已刷新')}catch(error){say(error.message)}};$('upload').onclick=async()=>{const file=$('file').files[0];if(!file){say('请先选择 TXT 或 EPUB 文件');return}if(file.size>32*1024*1024){say('文件超过 32 MB 上限');return}try{say('正在安全上传并生成预览…');const url='/api/uploads/preview?filename='+encodeURIComponent(file.name);const result=await api(url,{method:'PUT',headers:{'Content-Type':'application/octet-stream'},body:file});previewId=result.id;const box=document.createElement('div');box.className='preview';const text=document.createElement('p');text.textContent='书名：'+result.title+'；作者：'+(result.author||'未知')+'；格式：'+result.format.toUpperCase()+'；章节：'+result.chapterCount+'；大小：'+result.size+' 字节。';const confirm=document.createElement('button');confirm.textContent='确认导入并加入本机书架';confirm.onclick=async()=>{confirm.disabled=true;try{const imported=await api('/api/uploads/'+encodeURIComponent(previewId)+'/confirm',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'});previewId=null;$('preview').replaceChildren();await refreshBooks();say('已导入《'+imported.title+'》并加入本机书架')}catch(error){confirm.disabled=false;say(error.message)}};const cancel=document.createElement('button');cancel.className='secondary';cancel.textContent='取消';cancel.onclick=async()=>{try{await api('/api/uploads/'+encodeURIComponent(previewId),{method:'DELETE'});previewId=null;$('preview').replaceChildren();say('已取消，暂存文件已删除')}catch(error){say(error.message)}};box.append(text,confirm,cancel);$('preview').replaceChildren(box);say('预览已就绪，请核对后确认导入。')}catch(error){say(error.message)}};$('disconnect').onclick=async()=>{try{await api('/api/session/logout',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'})}catch(_){}session=null;sessionStorage.removeItem('lan-session');$('app').hidden=true;$('pairPanel').hidden=false;$('pairToken').value='';$('preview').replaceChildren();say('会话已断开')};const existing=saved();if(existing&&new Date(existing.expiresAt)>new Date()){session=existing;$('pairPanel').hidden=true;$('app').hidden=false;$('sessionInfo').textContent='会话到期：'+new Date(existing.expiresAt).toLocaleTimeString();refreshBooks().catch(error=>{session=null;sessionStorage.removeItem('lan-session');$('app').hidden=true;$('pairPanel').hidden=false;say(error.message)})}else if(existing)sessionStorage.removeItem('lan-session')})();
</script></body></html>''';

String _networkAddress(InternetAddress address, int prefixLength) {
  if (address.type != InternetAddressType.IPv4 ||
      prefixLength < 0 ||
      prefixLength > 32) {
    return address.address;
  }
  final bytes = Uint8List.fromList(address.rawAddress);
  for (var bit = prefixLength; bit < 32; bit++) {
    bytes[bit ~/ 8] &= ~(1 << (7 - bit % 8));
  }
  return InternetAddress.fromRawAddress(bytes).address;
}

bool _isPrivateLanAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final bytes = address.rawAddress;
  return bytes[0] == 10 ||
      (bytes[0] == 192 && bytes[1] == 168) ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31);
}

bool _sameIpv4Subnet(
  InternetAddress local,
  InternetAddress peer,
  int prefixLength,
) {
  if (local.type != InternetAddressType.IPv4 ||
      peer.type != InternetAddressType.IPv4 ||
      prefixLength < 0 ||
      prefixLength > 32) {
    return false;
  }
  final localBytes = local.rawAddress;
  final peerBytes = peer.rawAddress;
  for (var bit = 0; bit < prefixLength; bit++) {
    final byte = bit ~/ 8;
    final mask = 1 << (7 - bit % 8);
    if ((localBytes[byte] & mask) != (peerBytes[byte] & mask)) return false;
  }
  return true;
}

String? _safeFileName(String? raw) {
  if (raw == null || raw.length > 512) return null;
  final leaf = raw.replaceAll('\\', '/').split('/').last.trim();
  final dot = leaf.lastIndexOf('.');
  if (dot <= 0) return null;
  final extension = leaf.substring(dot).toLowerCase();
  if (extension != '.txt' && extension != '.epub') return null;
  var base = leaf
      .substring(0, dot)
      .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), '_');
  base = base.replaceAll(RegExp(r'[ .]+$'), '').trim();
  if (base.isEmpty || base == '.' || base == '..') base = '未命名书籍';
  base = String.fromCharCodes(base.runes.take(116));
  if (RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  ).hasMatch(base)) {
    base = '_$base';
  }
  return '$base$extension';
}

String _safeError(Object error) {
  final message = error is FormatException ? error.message : error.toString();
  if (message.contains('32 MB')) return '文件超过 32 MB 上限';
  if (message.contains('为空')) return '文件内容为空';
  return '文件格式无效或无法读取';
}
