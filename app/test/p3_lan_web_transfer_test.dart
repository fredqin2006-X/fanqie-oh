import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/lan_web_transfer_service.dart';
import 'package:fqapp/services/shelf_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late Directory stagingDirectory;
  late ImportedBookStore importedBooks;
  late ShelfStore shelf;
  HttpOverrides? previousHttpOverrides;
  final services = <LanWebTransferService>[];

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    directory = await Directory.systemTemp.createTemp('fqapp-p3-lan-test-');
    stagingDirectory = Directory(
      '${directory.path}${Platform.pathSeparator}tmp',
    );
    await stagingDirectory.create();
    Hive.init(directory.path);
    shelf = ShelfStore.instance;
    await shelf.init();
    importedBooks = ImportedBookStore(
      rootDirectoryProvider: () async =>
          Directory('${directory.path}${Platform.pathSeparator}library'),
    );
    services.clear();
  });

  tearDown(() async {
    for (final service in services) {
      await service.stop(reason: 'test teardown');
      service.dispose();
    }
    await Hive.close();
    if (await directory.exists()) await directory.delete(recursive: true);
    HttpOverrides.global = previousHttpOverrides;
  });

  LanWebTransferService createService({
    Duration pairingTokenTtl = const Duration(minutes: 2),
    Duration sessionTtl = const Duration(minutes: 10),
  }) {
    final service = LanWebTransferService(
      importedBookStore: importedBooks,
      shelfStore: shelf,
      stagingDirectoryProvider: () async => stagingDirectory,
      bindAddressForTest: (_) => InternetAddress.loopbackIPv4,
      pairingTokenTtl: pairingTokenTtl,
      sessionTtl: sessionTtl,
      maxServerLifetime: const Duration(minutes: 1),
    );
    services.add(service);
    return service;
  }

  test(
    'service is off by default and serves a real management page when started',
    () async {
      final service = createService();

      expect(service.status.isRunning, isFalse);
      expect(service.status.bindAddress, isNull);
      expect(service.status.port, isNull);
      expect(service.status.closedReason, contains('默认关闭'));

      final credentials = await service.start(_loopbackInterface());
      expect(service.status.isRunning, isTrue);
      expect(service.status.bindAddress, '127.0.0.1');
      expect(service.status.port, greaterThan(0));
      expect(service.status.scope, '127.0.0.0/8');
      expect(credentials.pairingToken.length, greaterThanOrEqualTo(40));

      final response = await _send(service, 'GET', '/');
      expect(response.statusCode, HttpStatus.ok);
      expect(response.body, contains('局域网传书'));
      expect(response.body, contains('/api/uploads/preview'));
      expect(
        response.headers[HttpHeaders.cacheControlHeader],
        contains('no-store'),
      );

      await service.stop(reason: 'test close');
      expect(service.status.isRunning, isFalse);
      expect(service.status.closedReason, 'test close');
    },
  );

  test(
    'wrong and expired pairing tokens and expired sessions are rejected',
    () async {
      final service = createService(
        pairingTokenTtl: const Duration(milliseconds: 700),
        sessionTtl: const Duration(milliseconds: 120),
      );
      final credentials = await service.start(_loopbackInterface());

      final wrong = await _send(
        service,
        'POST',
        '/api/session',
        jsonBody: {'token': 'wrong'},
      );
      expect(wrong.statusCode, HttpStatus.unauthorized);

      final paired = await _send(
        service,
        'POST',
        '/api/session',
        jsonBody: {'token': credentials.pairingToken},
      );
      expect(paired.statusCode, HttpStatus.created);
      final token = paired.json['token'] as String;
      final csrf = paired.json['csrfToken'] as String;
      await Future<void>.delayed(const Duration(milliseconds: 160));
      final expiredSession = await _send(
        service,
        'GET',
        '/api/books',
        token: token,
        csrf: csrf,
      );
      expect(expiredSession.statusCode, HttpStatus.unauthorized);

      await Future<void>.delayed(const Duration(milliseconds: 600));
      final expiredPairing = await _send(
        service,
        'POST',
        '/api/session',
        jsonBody: {'token': credentials.pairingToken},
      );
      expect(expiredPairing.statusCode, HttpStatus.unauthorized);
    },
  );

  test(
    'requests outside the selected peer scope are rejected before page access',
    () async {
      final outsideScope = LanWebInterface(
        name: 'test-wifi',
        address: InternetAddress('192.168.50.4'),
        prefixLength: 24,
      );
      final service = createService();
      await service.start(outsideScope);

      final response = await _send(service, 'GET', '/');
      expect(response.statusCode, HttpStatus.forbidden);
      expect(response.json['error'], contains('网络范围'));
    },
  );

  test(
    'TXT preview can be cancelled without importing or retaining staging data',
    () async {
      final service = createService();
      final session = await _pair(service);
      final staged = await _previewTxt(service, session);

      expect(staged.statusCode, HttpStatus.created);
      expect(staged.json['title'], 'LAN Test Book');
      expect(
        staged.json.keys,
        containsAll(['title', 'author', 'format', 'chapterCount', 'size']),
      );
      expect(staged.body, isNot(contains('Chapter body')));
      expect(await importedBooks.books(), isEmpty);
      expect(shelf.records(), isEmpty);
      expect(await _stagedFiles(stagingDirectory), hasLength(1));

      final cancelled = await _send(
        service,
        'DELETE',
        '/api/uploads/${staged.json['id']}',
        token: session.token,
        csrf: session.csrf,
      );
      expect(cancelled.statusCode, HttpStatus.ok);
      expect(cancelled.json['cancelled'], isTrue);
      expect(await _stagedFiles(stagingDirectory), isEmpty);
      expect(await importedBooks.books(), isEmpty);
      expect(shelf.records(), isEmpty);
    },
  );

  test(
    'confirmed upload persists a local book file and shelf entry; failure stays staged-free',
    () async {
      final service = createService();
      final session = await _pair(service);

      final invalid = await _send(
        service,
        'PUT',
        '/api/uploads/preview?filename=bad.exe',
        token: session.token,
        csrf: session.csrf,
        bytes: utf8.encode('not a book'),
      );
      expect(invalid.statusCode, HttpStatus.badRequest);
      expect(await _stagedFiles(stagingDirectory), isEmpty);

      final invalidEpub = await _send(
        service,
        'PUT',
        '/api/uploads/preview?filename=broken.epub',
        token: session.token,
        csrf: session.csrf,
        bytes: utf8.encode('not a ZIP archive'),
      );
      expect(invalidEpub.statusCode, HttpStatus.badRequest);
      expect(await _stagedFiles(stagingDirectory), isEmpty);

      final preview = await _previewTxt(service, session);
      expect(preview.statusCode, HttpStatus.created);
      expect(await importedBooks.books(), isEmpty);
      expect(shelf.records(), isEmpty);

      final confirmed = await _send(
        service,
        'POST',
        '/api/uploads/${preview.json['id']}/confirm',
        token: session.token,
        csrf: session.csrf,
        jsonBody: const {},
      );
      expect(confirmed.statusCode, HttpStatus.ok);
      expect(confirmed.json['addedToShelf'], isTrue);
      expect(confirmed.json.keys, [
        'title',
        'author',
        'format',
        'addedToShelf',
      ]);
      expect(await _stagedFiles(stagingDirectory), isEmpty);

      final imported = (await importedBooks.books()).single;
      expect(imported.title, 'LAN Test Book');
      expect(imported.sourceFileName, 'LAN Test Book.txt');
      expect(
        await File(
          '${imported.directory}${Platform.pathSeparator}book.json',
        ).exists(),
        isTrue,
      );
      expect(await importedBooks.book(imported.id), isNotNull);
      expect(shelf.containsItem(imported.toMediaItem()), isTrue);
      expect(shelf.records(), hasLength(1));

      final listing = await _send(
        service,
        'GET',
        '/api/books',
        token: session.token,
        csrf: session.csrf,
      );
      expect(listing.statusCode, HttpStatus.ok);
      final listedBook = (listing.json['books'] as List).single as Map;
      expect(listedBook.keys, ['title', 'author', 'format']);
      expect(listedBook['title'], imported.title);
      expect(listedBook.containsKey('id'), isFalse);
      expect(listing.body, isNot(contains('Chapter body')));

      await Hive.close();
      Hive.init(directory.path);
      await shelf.init();
      expect(shelf.containsItem(imported.toMediaItem()), isTrue);
    },
  );

  test(
    'state-changing browser requests require same-origin and CSRF proof',
    () async {
      final service = createService();
      final session = await _pair(service);

      final missingCsrf = await _send(
        service,
        'POST',
        '/api/session/logout',
        token: session.token,
        jsonBody: const {},
      );
      expect(missingCsrf.statusCode, HttpStatus.forbidden);

      final crossOrigin = await _send(
        service,
        'POST',
        '/api/session/logout',
        token: session.token,
        csrf: session.csrf,
        jsonBody: const {},
        origin: 'http://attacker.invalid',
      );
      expect(crossOrigin.statusCode, HttpStatus.forbidden);
    },
  );
}

LanWebInterface _loopbackInterface() => LanWebInterface(
  name: 'test-loopback',
  address: InternetAddress.loopbackIPv4,
  prefixLength: 8,
);

Future<_Pairing> _pair(LanWebTransferService service) async {
  final credentials = await service.start(_loopbackInterface());
  final paired = await _send(
    service,
    'POST',
    '/api/session',
    jsonBody: {'token': credentials.pairingToken},
  );
  expect(paired.statusCode, HttpStatus.created);
  return _Pairing(
    paired.json['token'] as String,
    paired.json['csrfToken'] as String,
  );
}

Future<_Response> _previewTxt(
  LanWebTransferService service,
  _Pairing session,
) => _send(
  service,
  'PUT',
  '/api/uploads/preview?filename=..%2FLAN%20Test%20Book.txt',
  token: session.token,
  csrf: session.csrf,
  bytes: utf8.encode('Chapter One\nChapter body must never be listed.'),
);

Future<List<File>> _stagedFiles(Directory stagingDirectory) async {
  // The service creates its unique child directory inside the test staging root.
  return stagingDirectory
      .list(recursive: true)
      .where(
        (entity) =>
            entity is File &&
            entity.path.contains('fqapp-lan-transfer-') &&
            (entity.path.endsWith('.txt') || entity.path.endsWith('.epub')),
      )
      .cast<File>()
      .toList();
}

Future<_Response> _send(
  LanWebTransferService service,
  String method,
  String path, {
  String? token,
  String? csrf,
  String? origin,
  Map<String, Object?>? jsonBody,
  List<int>? bytes,
}) async {
  final status = service.status;
  final uri = Uri.parse(status.url!).replace(path: path.split('?').first);
  final query = path.contains('?')
      ? path.substring(path.indexOf('?') + 1)
      : null;
  final target = query == null ? uri : uri.replace(query: query);
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, target);
    if (path.startsWith('/api/')) {
      request.headers.set('origin', origin ?? _origin(status.url!));
      request.headers.set('sec-fetch-site', 'same-origin');
    }
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (csrf != null) request.headers.set('x-csrf-token', csrf);
    if (jsonBody != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(jsonBody));
    }
    if (bytes != null) {
      request.headers.contentType = ContentType.binary;
      request.add(bytes);
    }
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    Map<String, dynamic> decoded = const {};
    try {
      final value = jsonDecode(body);
      if (value is Map<String, dynamic>) decoded = value;
    } on FormatException {
      // The management page is HTML.
    }
    return _Response(
      statusCode: response.statusCode,
      body: body,
      json: decoded,
      headers: response.headers,
    );
  } finally {
    client.close(force: true);
  }
}

String _origin(String url) => url.substring(0, url.length - 1);

class _Pairing {
  const _Pairing(this.token, this.csrf);

  final String token;
  final String csrf;
}

class _Response {
  const _Response({
    required this.statusCode,
    required this.body,
    required this.json,
    required this.headers,
  });

  final int statusCode;
  final String body;
  final Map<String, dynamic> json;
  final HttpHeaders headers;
}
