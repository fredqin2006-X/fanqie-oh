import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
// The storage package owns this platform-interface dependency; the existing
// test suite imports it directly to install a controlled in-memory backend.
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/webdav_sync_document.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_setup_session.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/services/sync/sync_transport.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/upstream_webdav_exchange.dart';
import 'package:fqapp/services/webdav_client.dart';
import 'package:fqapp/services/webdav_http_client.dart';

import 'support/secure_key_storage_mock.dart';
import 'support/self_signed_tls_server.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';

class _RealDavHttp extends HttpOverrides {}

const config = WebDavConfig(
  directory: 'https://dav.example.com/books/',
  username: 'reader',
  password: 'private-password',
  enabled: false,
);

MediaItem item(
  String id, {
  String kind = 'book',
  String source = 'fanqie',
  String? title,
}) => MediaItem(
  id: id,
  kind: kind,
  title: title ?? id,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  source: source,
);
LibraryBackup backup({
  List<ShelfRecord> shelf = const [],
  List<Map<String, dynamic>> history = const [],
  Map<String, Map<String, int>> watched = const {},
  String? aiData,
  Map<String, dynamic> groups = const {},
  DateTime? createdAt,
}) => LibraryBackup.capture(
  shelf: shelf,
  history: history,
  watched: watched,
  aiData: aiData,
  groups: groups,
  createdAt: createdAt,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'reader exposes the exact mist blue background and persists it',
    () async {
      SharedPreferences.setMockInitialValues({});
      expect(
        ReaderThemePreset.mistBlue.backgroundColor,
        const Color(0xFFD8E4F0),
      );
      expect(
        ReaderThemePreset.mistBlue.theme(ThemeData()).scaffoldBackgroundColor,
        const Color(0xFFD8E4F0),
      );
      final prefs = const ReaderPreferences(
        themePreset: ReaderThemePreset.mistBlue,
      );
      await prefs.save();
      expect(
        (await ReaderPreferences.load()).themePreset,
        ReaderThemePreset.mistBlue,
      );
      expect(ReaderThemePreset.light.backgroundColor, const Color(0xFFFAF9F6));
    },
  );

  test(
    'merge keeps the newest position even when the reader went backwards',
    () {
      final older = WebDavSyncDocument(
        backup(
          history: [
            {'id': '123', 'kind': 'book', 'chapterId': 'c9', 'time': 100},
            {
              'id': 'shuqi:123',
              'bookId': 'shuqi:123',
              'contentId': '123',
              'source': 'shuqi',
              'kind': 'book',
              'chapterId': 's9',
              'time': 101,
            },
          ],
        ),
      );
      final newer = WebDavSyncDocument(
        backup(
          history: [
            {'id': '123', 'kind': 'book', 'chapterId': 'c2', 'time': 200},
            {
              'id': 'shuqi:123',
              'bookId': 'shuqi:123',
              'contentId': '123',
              'source': 'shuqi',
              'kind': 'book',
              'chapterId': 's2',
              'time': 201,
            },
            {'id': 'book2', 'kind': 'audio', 'position': 38.5, 'time': 201},
          ],
        ),
      );
      for (final merged in [older.merge(newer), newer.merge(older)]) {
        final decoded = WebDavSyncDocument.decode(merged.encode());
        expect(
          decoded.backup.history.firstWhere(
            (e) => e['id'] == '123' && e['source'] != 'shuqi',
          )['chapterId'],
          'c2',
        );
        expect(
          decoded.backup.history.firstWhere(
            (e) => e['id'] == '123' && e['source'] == 'shuqi',
          )['chapterId'],
          's2',
        );
        expect(decoded.backup.history, hasLength(3));
      }
    },
  );

  test('merge retains AI backup data from either device', () {
    final local = WebDavSyncDocument(
      LibraryBackup.capture(
        shelf: const [],
        history: const [],
        watched: const {},
        aiData: 'local-ai',
      ),
    );
    final remote = WebDavSyncDocument(
      LibraryBackup.capture(
        shelf: const [],
        history: const [],
        watched: const {},
        aiData: 'remote-ai',
      ),
    );

    expect(local.merge(remote).backup.aiData, 'local-ai');
    expect(remote.merge(local).backup.aiData, 'remote-ai');
  });

  test(
    'shelf tombstone defeats an offline copy but permits a later re-add',
    () {
      final old = WebDavSyncDocument(
        backup(
          shelf: [
            ShelfRecord(
              item: item('one'),
              addedAt: DateTime.fromMillisecondsSinceEpoch(100),
            ),
          ],
        ),
      );
      final removed = WebDavSyncDocument(backup(), {'shelf_v1:book:one': 200});
      expect(old.merge(removed).backup.shelf, isEmpty);
      expect(removed.merge(old).backup.shelf, isEmpty);
      final readded = WebDavSyncDocument(
        backup(
          shelf: [
            ShelfRecord(
              item: item('one'),
              addedAt: DateTime.fromMillisecondsSinceEpoch(300),
            ),
          ],
        ),
      );
      expect(removed.merge(readded).backup.shelf.single.item.id, 'one');
    },
  );

  test('creates missing WebDAV collections before retrying upload', () async {
    final methods = <String>[];
    var puts = 0;
    final client = WebDavClient(
      config,
      client: MockClient((request) async {
        methods.add('${request.method} ${request.url.path}');
        if (request.method == 'MKCOL') return http.Response('', 201);
        return http.Response('', ++puts == 1 ? 409 : 201);
      }),
    );
    expect(await client.write(Uint8List(0), null), isTrue);
    expect(methods, [
      'PUT /books/fqapp-sync.json',
      'MKCOL /books/',
      'PUT /books/fqapp-sync.json',
    ]);
    client.close();
  });

  test('reads BOM, legacy empty tombstones and portable backup files', () {
    final original = WebDavSyncDocument(
      backup(
        history: [
          {'id': 'legacy', 'kind': 'book', 'time': 1},
        ],
      ),
    );
    final raw = jsonDecode(utf8.decode(original.encode())) as Map;
    raw.remove('removedShelf');
    final decoded = WebDavSyncDocument.decode(
      Uint8List.fromList(utf8.encode('\uFEFF${jsonEncode(raw)}')),
    );
    expect(decoded.backup.history.single['id'], 'legacy');
    expect(decoded.removedShelf, isEmpty);
    expect(
      WebDavSyncDocument.decode(
        original.backup.encode(),
      ).backup.history.single['id'],
      'legacy',
    );
    raw['removedShelf'] = [];
    expect(
      () => WebDavSyncDocument.decode(
        Uint8List.fromList(utf8.encode(jsonEncode(raw))),
      ),
      throwsFormatException,
    );
  });

  test('rejects unsupported documents and malformed tombstones', () {
    expect(
      () => WebDavSyncDocument.decode(Uint8List.fromList(utf8.encode('{}'))),
      throwsFormatException,
    );
    final raw =
        jsonDecode(utf8.decode(WebDavSyncDocument(backup()).encode())) as Map;
    raw['removedShelf'] = {'unexpected-key': -1};
    expect(
      () => WebDavSyncDocument.decode(
        Uint8List.fromList(utf8.encode(jsonEncode(raw))),
      ),
      throwsFormatException,
    );
  });

  test(
    'uses conditional writes, Basic auth and never follows redirects',
    () async {
      final requests = <http.Request>[];
      final client = WebDavClient(
        config,
        client: MockClient((request) async {
          requests.add(request);
          if (request.method == 'GET') {
            return http.Response('{}', 200, headers: {'etag': '"v1"'});
          }
          return http.Response(
            '',
            request.headers['if-match'] == '"v1"' ? 412 : 201,
          );
        }),
      );
      addTearDown(client.close);
      expect((await client.read()).etag, '"v1"');
      expect(await client.write(Uint8List(0), '"v1"'), isFalse);
      expect(await client.write(Uint8List(0), null), isTrue);
      expect(requests.last.headers['if-none-match'], '*');
      expect(requests.first.followRedirects, isFalse);
      for (final request in requests) {
        expect(request.headers['accept-encoding'], 'identity');
      }
      expect(
        requests.first.url.toString(),
        'https://dav.example.com/books/fqapp-sync.json',
      );
      expect(
        requests.first.headers['authorization'],
        'Basic ${base64Encode(utf8.encode('reader:private-password'))}',
      );
    },
  );

  test(
    'authentication, weak ETags, redirects and oversized files fail safely',
    () async {
      for (final response in [
        http.Response('', 401),
        http.Response('', 302),
        http.Response('{}', 200, headers: {'etag': 'W/"v1"'}),
        http.Response('{}', 200),
      ]) {
        final client = WebDavClient(
          config,
          client: MockClient((_) async => response),
        );
        await expectLater(client.read(), throwsA(isA<WebDavException>()));
        client.close();
      }
      final client = WebDavClient(
        config,
        client: MockClient((_) async => http.Response('', 500)),
      );
      await expectLater(
        client.write(Uint8List(WebDavClient.maxBytes + 1), null),
        throwsA(isA<WebDavException>()),
      );
      client.close();
      expect(
        () => const WebDavConfig(
          directory: 'http://dav.example.com/',
          username: '',
          password: '',
          enabled: false,
        ).fileUri,
        throwsA(isA<WebDavException>()),
      );
    },
  );

  test('WebDAV device snapshots exchange changes without strong ETags', () async {
    const first = '11111111111111111111111111111111';
    const second = '22222222222222222222222222222222';
    final files = <String, Uint8List>{
      'fqapp-sync.json': Uint8List.fromList([1, 2, 3]),
    };
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = server.listen((request) async {
      final response = request.response;
      final name = request.uri.pathSegments.last;
      if (request.method == 'PROPFIND') {
        await request.drain<void>();
        response.statusCode = 207;
        response.write(
          '<d:multistatus xmlns:d="DAV:">'
          '${files.keys.map((file) => '<d:response><d:href>/books/$file</d:href></d:response>').join()}'
          '</d:multistatus>',
        );
      } else if (request.method == 'PUT') {
        final data = BytesBuilder();
        await for (final bytes in request) {
          data.add(bytes);
        }
        files[name] = data.takeBytes();
        response.statusCode = 201;
      } else if (request.method == 'GET' && files.containsKey(name)) {
        response.headers.set('etag', 'W/"weak"');
        response.add(files[name]!);
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/books/';
    WebDavSyncTransport connect() => HttpOverrides.runWithHttpOverrides(
      () => WebDavSyncTransport(url, 'reader', 'password'),
      _RealDavHttp(),
    );
    final device1 = connect();
    final device2 = connect();
    try {
      final exchange1 = SyncExchange(device1);
      final exchange2 = SyncExchange(device2);
      final record = SyncDocument()
        ..change(
          'h|book|one',
          {'id': 'one', 'kind': 'book'},
          actor: first,
          wall: 1,
        );
      await exchange1.publish(SyncSlot(first, 1, record));
      final updated = (await exchange2.readAll(prepare: false))[first]!.document
        ..change('h|book|one', null, actor: second, wall: 2);
      await exchange2.publish(SyncSlot(second, 1, updated));
      final slots = await exchange1.readAll(prepare: false);
      expect(slots.keys, unorderedEquals([first, second]));
      final merged = slots[first]!.document..merge(slots[second]!.document);
      expect(merged.visible, isEmpty);
      expect(files['fqapp-sync.json'], [1, 2, 3]);
    } finally {
      device1.close();
      device2.close();
      await server.close(force: true);
      await requests.cancel();
    }
  });

  group('unified WebDAV exchange', () {
    late Directory directory;
    late Map<String, String> secureKeys;
    late Map<String, String> flutterSecureValues;
    late _TestDav dav;
    late UpstreamWebDavExchange exchange;
    late _LocalWebDav local;

    setUp(() async {
      flutterSecureValues = {};
      secureKeys = mockSecureKeyStorage(flutterSecureValues);
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp('fqapp-webdav-');
      Hive.init(directory.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      dav = _TestDav();
      exchange = dav.exchange();
      local = _LocalWebDav();
    });

    tearDown(() async {
      exchange.close();
      await Hive.close().timeout(
        const Duration(seconds: 10),
        onTimeout: () => const <void>[],
      );
      await directory.delete(recursive: true);
    });

    test(
      'first priority sync publishes local edits and re-adds before returning',
      () async {
        ShelfRecord record(String id, String title, int at) => ShelfRecord(
          item: item(id, title: title),
          addedAt: DateTime.fromMillisecondsSinceEpoch(at),
        );
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                record('1', 'cloud', 5000),
                record('2', 'cloud only', 5000),
              ],
            ),
            {ShelfStore.keyFor('book', '3'): 5000},
          ).encode(),
        );
        final priority = SyncSnapshot.fromBackup(
          backup(
            shelf: [record('1', 'local', 100), record('3', 'restored', 100)],
          ),
        );
        final local = SyncDocument();
        for (final entry in priority.values.entries) {
          local.change(entry.key, entry.value, actor: 'b' * 32, wall: 100);
        }
        final preview = await exchange.preview(local);
        expect(preview.document.visible.containsKey('s|book|3'), isFalse);
        expect(dav.public.writes, 0);
        final result = await exchange.sync(local, localPriority: priority);
        final projected = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(dav.public.writes, 1);
        expect(projected.removedShelf, isEmpty);
        expect(
          {
            for (final row in projected.backup.shelf)
              row.item.id: row.item.title,
          },
          {'1': 'local', '2': 'cloud only', '3': 'restored'},
        );
        await exchange.sync(result, requireJournal: true);
        expect(dav.public.writes, 1);
      },
    );

    test(
      'legacy WebDAV prefill is review-only until the real service saves',
      () async {
        const activeKey = 'fqapp.multi-device-sync.config.v1';
        const providersKey = 'fqapp.multi-device-sync.providers.v1';
        const profile = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        const active = {
          'provider': 'ftp',
          'enabled': 'false',
          'endpoint': 'ftp://old.example/',
          'username': 'old-user',
          'password': '',
          'profile': profile,
        };
        secureKeys['fqapp.webdav.config.v1'] = jsonEncode({
          ...config.toJson(),
          'enabled': true,
        });
        flutterSecureValues
          ..[activeKey] = jsonEncode(active)
          ..[providersKey] = jsonEncode({'ftp': active});
        final storage = _DelayedSecureStorage(flutterSecureValues);
        FlutterSecureStoragePlatform.instance = storage;
        final nativeBefore = Map<String, String>.of(secureKeys);
        final modernBefore = Map<String, String>.of(flutterSecureValues);
        final service = MultiDeviceSyncService.instance;
        Future<void>? initialization;
        var shutDown = false;

        try {
          initialization = service.initialize();
          final concurrent = service.initialize();
          expect(identical(initialization, concurrent), isTrue);

          await storage.activeConfigReadStarted.future;
          expect(service.ready, isFalse);
          storage.releaseFirstRead.complete();
          await initialization;
          await concurrent;

          expect(service.ready, isTrue);
          expect(service.configFor('webdav'), {
            'provider': 'webdav',
            'endpoint': config.directory,
            'username': config.username,
            'password': config.password,
          });
          expect(service.needsWebDavReview, isTrue);
          expect(service.enabled, isFalse);
          expect(storage.writes, isEmpty);
          expect(secureKeys, nativeBefore);
          expect(flutterSecureValues, modernBefore);
          final activeBefore = Map<String, String>.of(service.config);
          final submitted = Map<String, String>.of(active)..remove('profile');

          await expectLater(
            service.configure({
              'provider': 'webdav',
              'enabled': 'true',
              'endpoint': config.directory,
              'username': config.username,
              'password': config.password,
            }),
            throwsA(
              isA<SyncFailure>().having(
                (error) => error.message,
                'message',
                contains('重新预览'),
              ),
            ),
          );
          expect(service.config, activeBefore);
          expect(service.enabled, isFalse);
          expect(storage.writes, isEmpty);
          expect(secureKeys, nativeBefore);
          expect(flutterSecureValues, modernBefore);

          final syncBox = Hive.box<dynamic>('multi_device_sync_v1');
          expect(syncBox.isEmpty, isTrue);
          storage.failNextWrite = providersKey;

          await expectLater(
            service.configure(submitted),
            throwsA(isA<StateError>()),
          );

          expect(syncBox.containsKey(profile), isTrue);
          expect(storage.writes, [providersKey]);
          expect(service.config, activeBefore);
          expect(service.enabled, isFalse);
          expect(secureKeys, nativeBefore);
          expect(flutterSecureValues, modernBefore);
          final preparedProfile = syncBox.get(profile) as String;
          final writesBeforePreparedFailure = List<String>.of(storage.writes);

          Future<void> expectRejectedProfile(String encoded) async {
            await syncBox.put(profile, encoded);
            await syncBox.flush();
            await expectLater(
              service.configure(submitted),
              throwsFormatException,
            );
            expect(service.config, activeBefore);
            expect(service.enabled, isFalse);
            expect(storage.writes, writesBeforePreparedFailure);
            expect(secureKeys, nativeBefore);
            expect(flutterSecureValues, modernBefore);
          }

          await expectRejectedProfile('not-json');

          final badBaseline =
              jsonDecode(preparedProfile) as Map<String, dynamic>;
          badBaseline['baseline'] = {
            'x|book|bad-id': {
              'id': 'bad-id',
              'kind': 'book',
              'title': '坏基线',
              'addedAt': 1,
            },
          };
          await expectRejectedProfile(jsonEncode(badBaseline));

          final badDocument =
              jsonDecode(preparedProfile) as Map<String, dynamic>;
          final actor = badDocument['actor'] as String;
          badDocument['document'] = {
            'vector': {actor: 1},
            'records': {
              's|book|foreign-id': [
                {
                  'actor': actor,
                  'counter': 1,
                  'wall': 1,
                  'seen': <String, int>{},
                  'value': {
                    'id': 'foreign-id',
                    'kind': 'book',
                    'title': '非番茄记录',
                    'cover': '',
                    'author': '',
                    'badge': '',
                    'ep': '',
                    'source': 'shuqi',
                    'addedAt': 1,
                  },
                },
              ],
            },
          };
          await expectRejectedProfile(jsonEncode(badDocument));

          final badPending =
              jsonDecode(preparedProfile) as Map<String, dynamic>;
          badPending['pending'] = {
            's|book|pending-id': {
              'id': 'pending-id',
              'kind': 'book',
              'title': '缺收藏时间',
            },
          };
          await expectRejectedProfile(jsonEncode(badPending));

          await syncBox.put(profile, preparedProfile);
          await syncBox.flush();
          await ShelfStore.instance.add(item('kept-local'));
          final successfulConfig = <String, String>{
            ...active,
            'endpoint': 'ftp://new.example/',
          }..remove('profile');
          storage.writes.clear();

          await service.configure(successfulConfig);

          final newProfile = service.config['profile']!;
          expect(newProfile, isNot(profile));
          expect(service.config['endpoint'], 'ftp://new.example/');
          expect(service.config['enabled'], 'false');
          expect(service.enabled, isFalse);
          expect(storage.writes, [providersKey, activeKey]);
          expect(syncBox.containsKey(profile), isTrue);
          expect(syncBox.containsKey(newProfile), isTrue);
          expect(
            jsonDecode(flutterSecureValues[activeKey]!) as Map<String, dynamic>,
            service.config,
          );
          expect(
            (jsonDecode(flutterSecureValues[providersKey]!) as Map)['ftp'],
            service.config,
          );
          expect(secureKeys, nativeBefore);
          expect(ShelfStore.instance.contains('book', 'kept-local'), isTrue);
          await _expectSyncSkipsUnchangedRecords(service, dav);
          await _expectManualSyncPreservesHistory(service, dav);
          final afterConfigure = Map<String, String>.of(flutterSecureValues);

          await service.shutdown();
          shutDown = true;
          expect(flutterSecureValues, afterConfigure);
          expect(syncBox.containsKey(profile), isTrue);
          expect(syncBox.containsKey(newProfile), isTrue);
          expect(ShelfStore.instance.contains('book', 'kept-local'), isTrue);
        } finally {
          if (!storage.releaseFirstRead.isCompleted) {
            storage.releaseFirstRead.complete();
          }
          if (initialization != null) {
            try {
              await initialization;
            } catch (_) {}
          }
          if (!shutDown) await service.shutdown();
        }
      },
    );

    test(
      'preview counts only fanqie records owned by the unified sync domain',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('fanqie'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(10),
                ),
                ShelfRecord(
                  item: item('123', source: 'shuqi'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(20),
                ),
              ],
              history: [
                {'id': 'fanqie', 'kind': 'book', 'time': 10},
                {
                  'id': '123',
                  'bookId': '123',
                  'source': 'shuqi',
                  'kind': 'book',
                  'time': 20,
                },
              ],
              watched: {
                'show': {'ep1': 30},
              },
            ),
          ).encode(),
        );

        final preview = await exchange.preview(SyncDocument());
        final scoped = SyncSnapshot.fromBackup(preview.remote!).toBackup();

        expect(scoped.shelf.single.item.id, 'fanqie');
        expect(scoped.history.single['id'], 'fanqie');
        expect(scoped.episodeCount, 1);
        final merged = SyncSnapshot.fromDocument(preview.document).values;
        expect(merged.keys, contains('s|book|fanqie'));
        expect(merged.keys, isNot(contains('s|book|123')));
      },
    );

    test('opaque cloud AI survives sync without local decoding', () async {
      // Sync must treat legacy AI data as opaque, even when it is not a
      // valid AI payload and therefore cannot be restored locally.
      const opaqueAi = 'opaque-ai-from-legacy-service';
      dav.seed(
        WebDavSyncDocument(
          backup(
            shelf: [
              ShelfRecord(
                item: item('cloud'),
                addedAt: DateTime.fromMillisecondsSinceEpoch(10),
              ),
            ],
            aiData: opaqueAi,
          ),
        ).encode(),
      );
      await ShelfStore.instance.add(item('local'));

      await local.sync(exchange);

      final remote = WebDavSyncDocument.decode(dav.public.bytes!);
      expect(remote.backup.aiData, opaqueAi);
      expect(
        ShelfStore.instance.records().map((record) => record.item.id).toSet(),
        {'cloud', 'local'},
      );
    });

    test(
      'fanqie sync preserves legacy owners, groups and local assignments',
      () async {
        final groups = ShelfGroupStore.instance;
        await groups.init();
        final localGroup = await groups.addGroup('本机分类');
        await groups.assignMany([item('local-assigned')], localGroup);
        final remoteGroups = {
          'version': 1,
          'groups': {
            'gcloud-1': {'name': '云端分类', 'at': 1, 'deleted': false},
          },
          'assignments': {
            'book:cloud': {'group': 'gcloud-1', 'at': 1},
          },
        };
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('cloud'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(10),
                ),
                ShelfRecord(
                  item: item('123', source: 'shuqi'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(20),
                ),
              ],
              history: [
                {'id': 'fanqie', 'kind': 'book', 'time': 10},
                {
                  'id': '123',
                  'bookId': '123',
                  'source': 'shuqi',
                  'kind': 'book',
                  'time': 20,
                },
              ],
              groups: remoteGroups,
            ),
          ).encode(),
        );
        await LibraryStore.instance.addHistory({
          'id': 'new-history',
          'kind': 'book',
          'time': 30,
        });

        await local.sync(exchange);

        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.shelf.map((record) => record.item.id).toSet(), {
          'cloud',
          '123',
        });
        expect(
          remote.backup.history.singleWhere(
            (record) => record['source'] == 'shuqi',
          )['id'],
          '123',
        );
        expect(remote.backup.groups, remoteGroups);
        expect(groups.groups[localGroup], '本机分类');
        expect(groups.groupOf(item('local-assigned')), localGroup);
      },
    );

    test(
      'an older cloud record cannot overwrite newer local shelf or progress',
      () async {
        await _putShelf(item('same', title: '本机新标题'), addedAt: 900);
        await LibraryStore.instance.addHistory({
          'id': 'progress',
          'kind': 'book',
          'chapterId': 'local-new',
          'time': 900,
        });
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('same', title: '云端旧标题'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(100),
                ),
              ],
              history: [
                {
                  'id': 'progress',
                  'kind': 'book',
                  'chapterId': 'cloud-old',
                  'time': 100,
                },
              ],
            ),
          ).encode(),
        );

        await local.sync(exchange);

        expect(ShelfStore.instance.records().single.item.title, '本机新标题');
        expect(
          (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
          'local-new',
        );
        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.shelf.single.item.title, '本机新标题');
        expect(remote.backup.history.single['chapterId'], 'local-new');
      },
    );

    Map<String, dynamic> progress(String chapter, int? time) => {
      'id': 'progress',
      'kind': 'book',
      'chapterId': chapter,
      'time': ?time,
    };

    // Byte-for-byte responses from the 09f860b exchange. Both peers started
    // at c2. The c9 read synced before the older c5 read. The stats case
    // also has 60 and 30 seconds respectively on the same day.
    group('upgrade WebDAV journals', () {
      const key = 'h|book|progress';
      const statKey = 'rt|progress';
      const day = '2026-12-20';

      Uint8List fixture(String name) =>
          File('test/fixtures/pr860/$name.json').readAsBytesSync();
      for (final (scenario, publicName, journalName) in [
        ('legacy pending before public PUT', 'before', 'pending'),
        ('legacy pending after public PUT', 'after', 'pending'),
        ('legacy committed with daily stats', 'stats_public', 'stats_journal'),
        ('Control: committed without stats', 'after', 'committed'),
      ]) {
        for (final preview in [true, false]) {
          test('$scenario, preview=$preview', () async {
            dav.public.seed(fixture(publicName));
            dav.journal.seed(fixture(journalName));

            final result = preview
                ? (await exchange.preview(
                    SyncDocument(),
                    requireJournal: true,
                  )).document
                : await exchange.sync(SyncDocument(), requireJournal: true);
            const expected = 'c9';
            expect(result.visible[key]?['chapterId'], expected);
            if (journalName == 'stats_journal') {
              expect(result.visible[statKey]?['days'][day], 60.0);
            }
            if (preview) {
              expect((dav.public.writes, dav.journal.writes), (0, 0));
            } else {
              // Recovery must not first publish the obsolete chapter, even
              // when the crash happened just before the original public PUT.
              expect(dav.public.writes, lessThanOrEqualTo(1));
              final writes = (dav.public.writes, dav.journal.writes);
              await exchange.sync(result, requireJournal: true);
              expect((dav.public.writes, dav.journal.writes), writes);
              final backup = WebDavSyncDocument.decode(
                dav.public.bytes!,
              ).backup;
              expect(backup.history.single['chapterId'], expected);
              if (journalName == 'stats_journal') {
                expect(backup.readingStats!.days['progress']![day], 60.0);
              }
            }
          });
        }
      }
      test(
        'a different chapter in a legacy pending projection is still rejected',
        () async {
          dav.seed(fixture('before'));
          final journal = jsonDecode(utf8.decode(fixture('pending')));
          final pending = journal['pending'];
          pending['projection'] = (pending['projection'] as String).replaceAll(
            'c5',
            'c8',
          );
          dav.journal.seed(
            Uint8List.fromList(utf8.encode(jsonEncode(journal))),
          );
          await expectLater(
            exchange.sync(SyncDocument()),
            throwsFormatException,
          );
          expect((dav.public.writes, dav.journal.writes), (0, 0));
        },
      );
      test(
        'legacy pending cannot overwrite an unrelated public revision',
        () async {
          dav.seed(fixture('stats_public'));
          dav.journal.seed(fixture('pending'));
          await expectLater(
            exchange.sync(SyncDocument()),
            throwsA(isA<SyncFailure>()),
          );
          expect((dav.public.writes, dav.journal.writes), (0, 0));
        },
      );

      for (final seconds in [45, 90]) {
        test(
          'unknown stats ($seconds) with stale progress still block writes',
          () async {
            final file = jsonDecode(utf8.decode(fixture('stats_public')));
            file['backup']['readingStats']['days']['progress'][day] = seconds;
            dav.seed(Uint8List.fromList(utf8.encode(jsonEncode(file))));
            dav.journal.seed(fixture('stats_journal'));
            await expectLater(
              exchange.sync(SyncDocument()),
              throwsA(isA<SyncFailure>()),
            );
            expect((dav.public.writes, dav.journal.writes), (0, 0));
          },
        );
      }
    });

    test(
      'real capture persists read time on subsequent book changes only',
      () async {
        final service = MultiDeviceSyncService.instance;
        service.resetForTesting();
        try {
          await service.initialize();
          await service.configure({
            'provider': 'webdav',
            'enabled': 'false',
            'endpoint': config.directory,
            'username': config.username,
            'password': config.password,
          });
          Future<void> read(String chapter, int time) async {
            await LibraryStore.instance.addHistory(progress(chapter, time));
            await LibraryStore.instance.addHistory({
              'id': 'listen',
              'kind': 'audio',
              'time': time,
              'chapterId': chapter,
            });
            await service.captureForTesting();
          }

          await read('c2', 200);
          final start = DateTime.now().millisecondsSinceEpoch;
          await read('c5', 500);
          final end = DateTime.now().millisecondsSinceEpoch;
          const key = 'h|book|progress';
          final doc = service.documentForTesting;
          expect(doc.records[key]!.single.wall, 500);
          expect(
            doc.records['h|audio|listen']!.single.wall,
            inInclusiveRange(start, end),
          );
          await service.shutdown();
          service.resetForTesting();
          await service.initialize();
          final restored = service.documentForTesting;
          expect(restored.records[key]!.single.wall, 500);
          expect(restored.visible[key]?['chapterId'], 'c5');
          final remote = SyncDocument()
            ..change(
              key,
              progress('c9', 900),
              actor: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
              wall: 900,
            );
          await exchange.sync(remote);
          final result = await exchange.sync(restored);
          expect(result.visible[key]?['chapterId'], 'c9');
        } finally {
          await service.shutdown();
          service.resetForTesting();
        }
      },
    );

    test('equal read times converge and a concurrent removal still wins', () {
      const key = 'h|book|progress';
      const other = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final a = SyncDocument()
        ..change(key, progress('c2', 200), actor: local.actor, wall: 300);
      final b = SyncDocument()
        ..change(key, progress('c4', 200), actor: other, wall: 200);
      final ab = a.copy()..merge(b);
      final ba = b.copy()..merge(a);
      expect(ab.visible[key], ba.visible[key]);
      a.change(key, null, actor: local.actor, wall: 400);
      b.merge(a);
      expect(b.visible, isNot(contains(key)));
      b.change(key, progress('c1', 100), actor: other, wall: 500);
      expect(b.visible[key]?['chapterId'], 'c1');
    });

    test('undated reads cannot outrank dated reads; audio still uses wall', () {
      const other = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final a = SyncDocument()
        ..change(
          'h|book|progress',
          progress('c2', null),
          actor: local.actor,
          wall: 900,
        )
        ..change(
          'h|audio|progress',
          {...progress('c2', 100), 'kind': 'audio'},
          actor: local.actor,
          wall: 900,
        );
      final b = SyncDocument()
        ..change(
          'h|book|progress',
          progress('c4', 400),
          actor: other,
          wall: 400,
        )
        ..change(
          'h|audio|progress',
          {...progress('c4', 400), 'kind': 'audio'},
          actor: other,
          wall: 400,
        );
      a.merge(b);
      expect(a.visible['h|book|progress']?['chapterId'], 'c4');
      expect(a.visible['h|audio|progress']?['chapterId'], 'c2');
    });

    test('a delayed sync cannot win by capturing an earlier read last', () async {
      const key = 'h|book|progress';
      const other = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final base = SyncDocument()
        ..change(key, progress('c2', 200), actor: local.actor, wall: 200);
      // Existing journals can timestamp versions when sync runs, not when read.
      final early = base.copy()
        ..change(key, progress('c5', 500), actor: local.actor, wall: 1200);
      final late = base.copy()
        ..change(key, progress('c9', 900), actor: other, wall: 1000);
      for (final (first, second) in [(early, late), (late, early)]) {
        final merged = first.copy()..merge(second);
        expect(merged.visible[key]?['chapterId'], 'c9');
        expect(merged.records[key], hasLength(2));
      }

      await exchange.sync(late);
      final merged = await exchange.sync(early);
      expect(merged.visible[key]?['chapterId'], 'c9');
      expect(
        WebDavSyncDocument.decode(
          dav.public.bytes!,
        ).backup.history.single['chapterId'],
        'c9',
      );
      // A local reader who has seen both versions can still go back.
      merged.change(key, progress('c3', 300), actor: local.actor, wall: 1300);
      expect((await exchange.sync(merged)).visible[key]?['chapterId'], 'c3');
    });

    test(
      'restoring only an old public file keeps newer progress and permits a later reread',
      () async {
        await LibraryStore.instance.addHistory(progress('c2', 200));
        await local.sync(exchange);
        final oldFile = dav.public.bytes!;
        await LibraryStore.instance.addHistory(progress('c9', 900));
        await local.sync(exchange);
        dav.seed(oldFile);

        final preview = await exchange.preview(SyncDocument());
        expect(preview.document.visible['h|book|progress']?['chapterId'], 'c9');
        expect(dav.public.bytes, oldFile);
        await local.sync(exchange);
        expect(
          (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
          'c9',
        );
        expect(
          WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.history.single['chapterId'],
          'c9',
        );
        final writes = (dav.public.writes, dav.journal.writes);
        await local.sync(exchange);
        expect((dav.public.writes, dav.journal.writes), writes);

        dav.seed(
          WebDavSyncDocument(backup(history: [progress('c4', 1100)])).encode(),
        );
        await local.sync(exchange);
        expect(
          (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
          'c4',
        );
      },
    );

    test(
      'a stale public file cannot implicitly delete newer records',
      () async {
        await LibraryStore.instance.addHistory(progress('c9', 900));
        await ShelfStore.instance.add(item('keep'));
        await local.sync(exchange);
        dav.seed(
          WebDavSyncDocument(backup(history: [progress('c2', null)])).encode(),
        );
        final writes = (dav.public.writes, dav.journal.writes);
        await expectLater(local.sync(exchange), throwsA(isA<SyncFailure>()));
        expect((dav.public.writes, dav.journal.writes), writes);
        expect(ShelfStore.instance.contains('book', 'keep'), isTrue);
        expect(
          (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
          'c9',
        );
      },
    );

    test('an old public file cannot resurrect a removed book', () async {
      final book = item('removed');
      await ShelfStore.instance.add(book);
      await LibraryStore.instance.addHistory(progress('c2', 200));
      await local.sync(exchange);
      final oldFile = dav.public.bytes!;
      await ShelfStore.instance.removeKeys([ShelfStore.keyOf(book)]);
      await LibraryStore.instance.addHistory(progress('c9', 900));
      await local.sync(exchange);
      final current = dav.public.bytes!;
      dav.seed(oldFile);

      final writes = (dav.public.writes, dav.journal.writes);
      await expectLater(
        exchange.preview(local.document),
        throwsA(isA<SyncFailure>()),
      );
      await expectLater(local.sync(exchange), throwsA(isA<SyncFailure>()));
      expect((dav.public.writes, dav.journal.writes), writes);
      expect(ShelfStore.instance.containsItem(book), isFalse);

      dav.seed(current);
      await local.sync(exchange);
      expect(ShelfStore.instance.containsItem(book), isFalse);
      expect(
        (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
        'c9',
      );
    });

    test('a later reader rewind supersedes the older synced chapter', () async {
      dav.seed(
        WebDavSyncDocument(
          backup(
            history: [
              {
                'id': 'progress',
                'kind': 'book',
                'chapterId': 'chapter-9',
                'time': 900,
              },
            ],
          ),
        ).encode(),
      );
      await local.sync(exchange);
      expect(
        (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
        'chapter-9',
      );

      await LibraryStore.instance.addHistory({
        'id': 'progress',
        'kind': 'book',
        'chapterId': 'chapter-2',
        'time': 100,
      });
      await local.sync(exchange);

      expect(
        (await LibraryStore.instance.historyEntry('progress'))?['chapterId'],
        'chapter-2',
      );
      expect(
        WebDavSyncDocument.decode(
          dav.public.bytes!,
        ).backup.history.single['chapterId'],
        'chapter-2',
      );
    });

    test(
      'local-only and source-qualified records survive fanqie application',
      () async {
        final imported = item('local_100_abcd');
        final shuqi = item('123', source: 'shuqi');
        await ShelfStore.instance.add(imported);
        await ShelfStore.instance.add(shuqi);
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('cloud'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(10),
                ),
              ],
            ),
          ).encode(),
        );

        await local.sync(exchange);

        expect(
          ShelfStore.instance.records().map((record) => record.item.id).toSet(),
          {'local_100_abcd', '123', 'cloud'},
        );
        expect(
          WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.shelf.map((record) => record.item.id),
          ['cloud'],
        );
      },
    );

    test(
      'legacy history migrates before the first sync document is published',
      () async {
        SharedPreferences.setMockInitialValues({
          'hist': jsonEncode([
            {
              'id': 'legacy',
              'title': '旧版进度',
              'chapterId': 'chapter-3',
              'position': 42,
              'time': 100,
            },
          ]),
        });
        await LibraryStore.instance.init();

        await local.sync(exchange);

        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.history.single['id'], 'legacy');
        expect(remote.backup.history.single['kind'], 'book');
        expect(remote.backup.history.single['chapterId'], 'chapter-3');
        expect(
          (await LibraryStore.instance.historyEntry('legacy'))?['position'],
          42,
        );
      },
    );

    test(
      'a fresh upload journals its proposal before the public file',
      () async {
        await ShelfStore.instance.add(item('local'));

        await local.sync(exchange);

        expect(dav.public.writes, 1);
        expect(dav.journal.writes, 2);
        expect(dav.log.where((entry) => entry.endsWith('PUT')).toList(), [
          'journal PUT',
          'public PUT',
          'journal PUT',
        ]);
        expect(
          WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.shelf.single.item.id,
          'local',
        );
      },
    );

    test(
      'a fresh device conditionally applies the online fanqie shelf',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('from-other-device'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(10),
                ),
              ],
            ),
          ).encode(),
        );
        expect(ShelfStore.instance.records(), isEmpty);

        await local.sync(exchange);

        expect(
          ShelfStore.instance.records().single.item.id,
          'from-other-device',
        );
      },
    );

    test(
      'preview is read-only and a later confirmed sync applies the merge',
      () async {
        await ShelfStore.instance.add(item('local-only'));
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: item('cloud-only'),
                  addedAt: DateTime.fromMillisecondsSinceEpoch(10),
                ),
              ],
            ),
          ).encode(),
        );
        await local.capture();
        final publicBefore = dav.public.bytes!.toList();
        final journalBefore = dav.journal.bytes?.toList();

        final preview = await exchange.preview(local.document.copy());

        expect(dav.public.bytes, orderedEquals(publicBefore));
        if (journalBefore == null) {
          expect(dav.journal.bytes, isNull);
        } else {
          expect(dav.journal.bytes, orderedEquals(journalBefore));
        }
        expect(dav.public.writes, 0);
        expect(dav.journal.writes, 0);
        expect(
          SyncSnapshot.fromDocument(preview.document).values.keys,
          containsAll(<String>['s|book|local-only', 's|book|cloud-only']),
        );

        await local.sync(exchange);
        expect(
          ShelfStore.instance.records().map((record) => record.item.id).toSet(),
          {'local-only', 'cloud-only'},
        );
        expect(
          WebDavSyncDocument.decode(
            dav.public.bytes!,
          ).backup.shelf.map((record) => record.item.id).toSet(),
          {'local-only', 'cloud-only'},
        );
      },
    );

    test(
      'offline history deletion is retained and uploaded on retry',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              history: [
                {'id': 'one', 'kind': 'book', 'time': 1},
              ],
            ),
          ).encode(),
        );
        await local.sync(exchange);
        await LibraryStore.instance.removeHistoryEntry('one', 'book');
        final publicBefore = dav.public.bytes!.toList();

        dav.offline = true;
        await expectLater(
          local.sync(exchange),
          throwsA(isA<WebDavException>()),
        );
        expect(dav.public.bytes, orderedEquals(publicBefore));
        expect(await LibraryStore.instance.historyEntry('one'), isNull);

        dav.offline = false;
        await local.sync(exchange);
        expect(
          WebDavSyncDocument.decode(dav.public.bytes!).backup.history,
          isEmpty,
        );
      },
    );

    test(
      'a pending offline deletion survives a sync document restart',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              history: [
                {'id': 'one', 'kind': 'book', 'time': 1},
              ],
            ),
          ).encode(),
        );
        await local.sync(exchange);
        await LibraryStore.instance.removeHistoryEntry('one', 'book');
        dav.offline = true;
        await expectLater(
          local.sync(exchange),
          throwsA(isA<WebDavException>()),
        );

        local = _LocalWebDav(
          document: SyncDocument.fromJson(
            jsonDecode(jsonEncode(local.document.toJson()))
                as Map<String, dynamic>,
          ),
          baseline: SyncSnapshot({
            for (final entry in local.baseline.values.entries)
              entry.key: Map<String, dynamic>.from(entry.value),
          }),
          journalEstablished: true,
        );
        dav.offline = false;
        await local.sync(exchange);

        expect(
          WebDavSyncDocument.decode(dav.public.bytes!).backup.history,
          isEmpty,
        );
        expect(await LibraryStore.instance.historyEntry('one'), isNull);
      },
    );

    test(
      'fanqie shelf removal uses a tombstone and preserves legacy owners',
      () async {
        final fanqie = item('fanqie');
        final legacy = item('123', source: 'shuqi');
        dav.seed(
          WebDavSyncDocument(
            backup(
              shelf: [
                ShelfRecord(
                  item: fanqie,
                  addedAt: DateTime.fromMillisecondsSinceEpoch(100),
                ),
                ShelfRecord(
                  item: legacy,
                  addedAt: DateTime.fromMillisecondsSinceEpoch(100),
                ),
              ],
            ),
          ).encode(),
        );
        await local.sync(exchange);
        await ShelfStore.instance.removeKeys([ShelfStore.keyOf(fanqie)]);

        await local.sync(exchange);

        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.shelf.single.item.id, legacy.id);
        expect(remote.removedShelf.keys, [ShelfStore.keyOf(fanqie)]);
        expect(ShelfStore.instance.containsItem(fanqie), isFalse);
      },
    );

    test(
      'a conditional conflict keeps the deletion and remote addition',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              history: [
                {'id': 'one', 'kind': 'book', 'time': 1},
              ],
            ),
          ).encode(),
        );
        await local.sync(exchange);
        await LibraryStore.instance.removeHistoryEntry('one', 'book');
        dav.public.injectBeforeWrite = WebDavSyncDocument(
          backup(
            history: [
              {'id': 'one', 'kind': 'book', 'time': 1},
              {'id': 'two', 'kind': 'book', 'time': 2},
            ],
          ),
        ).encode();

        await local.sync(exchange);

        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.history.map((record) => record['id']), ['two']);
        expect(await LibraryStore.instance.historyEntry('one'), isNull);
        expect((await LibraryStore.instance.historyEntry('two'))?['id'], 'two');
      },
    );

    test(
      'forgetting watched episodes does not delete unrelated history',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              history: [
                {'id': 'show', 'kind': 'video', 'time': 1},
              ],
              watched: {
                'show': {'ep1': 1},
              },
            ),
          ).encode(),
        );
        await local.sync(exchange);
        expect(await LibraryStore.instance.watchedEpisodeIds('show'), {'ep1'});

        await LibraryStore.instance.forgetWatchedEpisodes('show');
        await local.sync(exchange);

        final remote = WebDavSyncDocument.decode(dav.public.bytes!);
        expect(remote.backup.watched, isEmpty);
        expect(remote.backup.history.single['id'], 'show');
        expect(await LibraryStore.instance.historyEntry('show'), isNotNull);
      },
    );

    test(
      'a vanished established cloud file is not recreated from stale state',
      () async {
        dav.seed(
          WebDavSyncDocument(
            backup(
              history: [
                {'id': 'one', 'kind': 'book', 'time': 1},
              ],
            ),
          ).encode(),
        );
        await local.sync(exchange);
        dav.public.remove();

        await expectLater(
          local.sync(exchange),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('已消失'),
            ),
          ),
        );
        expect(dav.public.bytes, isNull);
        expect(await LibraryStore.instance.historyEntry('one'), isNotNull);
      },
    );

    test(
      'a corrupt merge journal stops before the public file changes',
      () async {
        await ShelfStore.instance.add(item('keep'));
        await local.sync(exchange);
        final publicBefore = dav.public.bytes!.toList();
        dav.journal.bytes = Uint8List.fromList(utf8.encode('not-json'));
        dav.journal.version++;
        await ShelfStore.instance.add(item('new'));

        await expectLater(local.sync(exchange), throwsFormatException);

        expect(dav.public.bytes, orderedEquals(publicBefore));
        expect(ShelfStore.instance.contains('book', 'keep'), isTrue);
        expect(ShelfStore.instance.contains('book', 'new'), isTrue);
      },
    );

    test(
      'invalid remote data never replaces the public file or local shelf',
      () async {
        await ShelfStore.instance.add(item('keep'));
        final invalid = Uint8List.fromList(utf8.encode('not-json'));
        dav.public.bytes = invalid;
        dav.public.version = 1;

        await expectLater(local.sync(exchange), throwsFormatException);

        expect(dav.public.bytes, orderedEquals(invalid));
        expect(ShelfStore.instance.contains('book', 'keep'), isTrue);
      },
    );

    test(
      'conditional shelf application preserves a user tap during sync',
      () async {
        final baseline = SyncSnapshot({});
        final incoming = SyncSnapshot.fromBackup(
          backup(
            shelf: [
              ShelfRecord(
                item: item('cloud'),
                addedAt: DateTime.fromMillisecondsSinceEpoch(10),
              ),
            ],
          ),
        ).toBackup();
        await ShelfStore.instance.add(item('racing'));

        final applied = await ShelfStore.instance.applySyncedRecords(
          incoming: incoming.shelf,
          acceptsCurrent: (shelf) => SyncSnapshot.fromBackup(
            LibraryBackup.capture(shelf: shelf, history: [], watched: {}),
          ).sameDomain(baseline, 's|'),
        );

        expect(applied, isFalse);
        expect(ShelfStore.instance.records().map((record) => record.item.id), [
          'racing',
        ]);
      },
    );

    test(
      'a missing journal after establishment blocks automatic rebuilding',
      () async {
        await ShelfStore.instance.add(item('one'));
        await local.sync(exchange);
        final publicBefore = dav.public.bytes!.toList();
        dav.journal.remove();
        await ShelfStore.instance.add(item('two'));

        await expectLater(
          local.sync(exchange),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('合并日志已消失'),
            ),
          ),
        );

        expect(dav.public.bytes, orderedEquals(publicBefore));
        expect(ShelfStore.instance.contains('book', 'two'), isTrue);
      },
    );
  });

  group('WebDAV self-signed HTTPS certificate handling', () {
    test('endpoint TLS matcher scopes bypass to exact host and port', () {
      expect(normalizeWebDavTlsHost('[::1]'), '::1');
      expect(normalizeWebDavTlsHost('Pan.Server.LAN.'), 'pan.server.lan');

      final lan = Uri.parse('https://pan.server.lan/fqapp/');
      expect(matchesWebDavTlsEndpoint(lan, 'pan.server.lan', 443), isTrue);
      expect(matchesWebDavTlsEndpoint(lan, 'PAN.SERVER.LAN.', 443), isTrue);
      expect(matchesWebDavTlsEndpoint(lan, 'pan.server.lan', 8443), isFalse);
      expect(matchesWebDavTlsEndpoint(lan, 'other.lan', 443), isFalse);

      final customPort = Uri.parse('https://192.168.1.10:5006/fqapp/');
      expect(
        matchesWebDavTlsEndpoint(customPort, '192.168.1.10', 5006),
        isTrue,
      );
      expect(
        matchesWebDavTlsEndpoint(customPort, '192.168.1.10', 443),
        isFalse,
      );
      expect(
        matchesWebDavTlsEndpoint(customPort, '192.168.1.11', 5006),
        isFalse,
      );

      final ipv6 = Uri.parse('https://[::1]:8443/fqapp/');
      expect(matchesWebDavTlsEndpoint(ipv6, '::1', 8443), isTrue);
      expect(matchesWebDavTlsEndpoint(ipv6, '[::1]', 8443), isTrue);
      expect(matchesWebDavTlsEndpoint(ipv6, '::2', 8443), isFalse);

      final plaintext = Uri.parse('http://127.0.0.1:8080/fqapp/');
      expect(matchesWebDavTlsEndpoint(plaintext, '127.0.0.1', 8080), isFalse);
    });

    test('WebDavConfig defaults allowInsecureTls to false and round-trips', () {
      final legacy = WebDavConfig.fromJson(const {
        'directory': 'https://pan.server.lan/fqapp/',
        'username': 'u',
        'password': 'p',
        'enabled': true,
      });
      expect(legacy.allowInsecureTls, isFalse);
      expect(legacy.toJson().containsKey('allowInsecureTls'), isFalse);

      final enabled = WebDavConfig.fromJson(const {
        'directory': 'https://pan.server.lan/fqapp/',
        'username': 'u',
        'password': 'p',
        'enabled': true,
        'allowInsecureTls': true,
      });
      expect(enabled.allowInsecureTls, isTrue);
      expect(enabled.toJson()['allowInsecureTls'], isTrue);
    });

    test('rejects self-signed HTTPS by default, allows when opted in, and '
        'isolates other clients and origins', () async {
      final serverA = await SelfSignedWebDavServer.start();
      final serverB = await SelfSignedWebDavServer.start();
      addTearDown(serverA.close);
      addTearDown(serverB.close);

      await HttpOverrides.runWithHttpOverrides(() async {
        // 1. Default strict WebDavClient rejects self-signed server.
        final strictClient = WebDavClient(
          WebDavConfig(
            directory: serverA.rootUrl,
            username: serverA.username,
            password: serverA.password,
            enabled: true,
          ),
        );
        addTearDown(strictClient.close);
        await expectLater(
          strictClient.read(),
          throwsA(
            isA<WebDavException>().having(
              (error) => error.message,
              'message',
              contains('证书'),
            ),
          ),
        );

        // 2. Default strict WebDavSyncTransport & openSyncSetup reject it.
        final strictTransport = WebDavSyncTransport(
          serverA.rootUrl,
          serverA.username,
          serverA.password,
        );
        addTearDown(strictTransport.close);
        await expectLater(
          strictTransport.list(),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('证书'),
            ),
          ),
        );
        await expectLater(
          openSyncSetup({
            'provider': 'webdav',
            'endpoint': serverA.rootUrl,
            'username': serverA.username,
            'password': serverA.password,
          }).then((session) async {
            try {
              await session.folders(session.root);
            } finally {
              session.close();
            }
          }),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('证书'),
            ),
          ),
        );

        // 3. Opt-in WebDavClient completes GET/PUT/MKCOL over self-signed TLS.
        final insecureClient = WebDavClient(
          WebDavConfig(
            directory: '${serverA.rootUrl}nested/',
            username: serverA.username,
            password: serverA.password,
            enabled: true,
            allowInsecureTls: true,
          ),
        );
        addTearDown(insecureClient.close);
        expect((await insecureClient.read()).bytes, isNull);
        final payload = Uint8List.fromList(utf8.encode('{"ok":true}'));
        expect(await insecureClient.write(payload, null), isTrue);
        final remote = await insecureClient.read();
        expect(remote.bytes, payload);
        expect(remote.etag, isNotNull);
        expect(
          await insecureClient.write(
            Uint8List.fromList(utf8.encode('{"ok":2}')),
            remote.etag,
          ),
          isTrue,
        );

        // 4. Opt-in openSyncSetup works for both webdav and webdav-compat.
        for (final provider in ['webdav', 'webdav-compat']) {
          final session = await openSyncSetup({
            'provider': provider,
            'endpoint': serverA.rootUrl,
            'username': serverA.username,
            'password': serverA.password,
            'allowInsecureTls': 'true',
          });
          try {
            final before = await session.folders(session.root);
            final created = await session.createFolder(
              session.root,
              'dir-$provider',
            );
            final after = await session.folders(session.root);
            expect(
              after.map((folder) => folder.name),
              contains('dir-$provider'),
            );
            expect(after.length, before.length + 1);
            expect(session.select(created)['allowInsecureTls'], 'true');
          } finally {
            session.close();
          }
        }

        // 5. Opt-in WebDavSyncTransport (webdav-compat sync path) works.
        final compatTransport = WebDavSyncTransport(
          serverA.rootUrl,
          serverA.username,
          serverA.password,
          allowInsecureTls: true,
        );
        addTearDown(compatTransport.close);
        const actor = '11111111111111111111111111111111';
        final exchange = SyncExchange(compatTransport);
        final doc = SyncDocument()
          ..change(
            'h|book|lan',
            {'id': 'lan', 'kind': 'book'},
            actor: actor,
            wall: 1,
          );
        await exchange.publish(SyncSlot(actor, 1, doc));
        final slots = await exchange.readAll(prepare: false);
        expect(slots.keys, [actor]);

        // 6. Isolation: unrelated default HttpClient STILL rejects serverA,
        //    and the client scoped to serverA STILL rejects serverB.
        final unrelatedClient = HttpClient();
        addTearDown(() => unrelatedClient.close(force: true));
        await expectLater(
          unrelatedClient.getUrl(Uri.parse(serverA.rootUrl)),
          throwsA(isA<TlsException>()),
        );

        final scopedToA = createWebDavHttpClient(
          Uri.parse(serverA.rootUrl),
          allowInsecureTls: true,
        );
        addTearDown(() => scopedToA.close(force: true));
        await expectLater(
          scopedToA.getUrl(Uri.parse(serverB.rootUrl)),
          throwsA(isA<TlsException>()),
        );
      }, _RealDavHttp());
    });
  });
}

Future<void> _expectManualSyncPreservesHistory(
  MultiDeviceSyncService service,
  _TestDav dav,
) async {
  await http.runWithClient(() async {
    await service.setAutoSync(false);
    expect(service.enabled, isFalse);
    for (var index = 1; index <= 100; index++) {
      await LibraryStore.instance.addHistory({
        'id': 'retained-$index',
        'kind': 'book',
        'time': index,
      });
    }
    await service.sync();
    expect(service.status, '同步完成');
    expect(
      WebDavSyncDocument.decode(dav.public.bytes!).backup.history,
      hasLength(100),
    );

    await LibraryStore.instance.addHistory({
      'id': 'retained-101',
      'kind': 'book',
      'time': 101,
    });
    await LibraryStore.instance.removeHistoryEntry('retained-2', 'book');
    await service.sync();
    expect(service.status, '同步完成');
    final ids = WebDavSyncDocument.decode(
      dav.public.bytes!,
    ).backup.history.map((row) => row['id']);
    expect(ids, hasLength(100));
    expect(ids, containsAll(['retained-1', 'retained-101']));
    expect(ids, isNot(contains('retained-2')));
  }, dav.client);
}

Future<void> _expectSyncSkipsUnchangedRecords(
  MultiDeviceSyncService service,
  _TestDav dav,
) async {
  await LibraryStore.instance.addHistory({
    'id': 'reading-progress',
    'kind': 'book',
    'position': 42,
  });
  final connection = {
    'provider': 'webdav',
    'enabled': 'true',
    'endpoint': config.directory,
    'username': config.username,
    'password': config.password,
  };
  await http.runWithClient(() async {
    final preview = await service.previewWebDav(connection);
    expect(dav.probe.writes, 0);
    final prior = Map.of(service.config);
    final attempted = {...connection, 'webdavPreview': preview.revision};
    for (final provider in ['webdav', 'webdav-compat']) {
      final requests = <String>[];
      await http.runWithClient(
        () async {
          await expectLater(
            service.configure({...attempted, 'provider': provider}),
            throwsA(
              isA<SyncFailure>().having(
                (e) => e.message,
                'write',
                allOf(contains('目录不可写'), contains('403')),
              ),
            ),
          );
        },
        () => MockClient((request) async {
          if (!request.url.pathSegments.last.startsWith('fqapp-probe-')) {
            expect(request.method, 'GET');
            return http.Response('', 404);
          }
          requests.add(request.method);
          return http.Response('', request.method == 'GET' ? 404 : 403);
        }),
      );
      expect(requests, ['GET', 'PUT']);
      expect(service.config, prior);
      expect(service.enabled, isFalse);
    }
    final concurrent = _TestDav();
    concurrent.onProbeWrite = () => concurrent.seed(
      WebDavSyncDocument(
        backup(
          history: [
            {'id': 'during-probe', 'kind': 'book', 'time': 100},
          ],
        ),
        const {},
      ).encode(),
    );
    await http.runWithClient(() async {
      await expectLater(
        service.configure(attempted),
        throwsA(
          isA<SyncFailure>().having(
            (e) => e.message,
            'stale preview',
            contains('重新预览'),
          ),
        ),
      );
    }, concurrent.client);
    expect(concurrent.probe.writes, 1);
    expect(concurrent.probe.bytes, isNull);
    expect(concurrent.public.writes, 0);
    expect(service.config, prior);
    await service.configure(attempted);
    expect(dav.probe.writes, 1);
    expect(dav.probe.bytes, isNull);
    await service.sync();
    expect(service.status, '同步完成');

    final historyWrites = <BoxEvent>[];
    final watch = LibraryStore.instance.historyChanges.listen(
      historyWrites.add,
    );
    try {
      final writes = (dav.public.writes, dav.journal.writes);
      await service.sync();
      expect(service.status, '同步完成');
      expect((dav.public.writes, dav.journal.writes), writes);
      expect(historyWrites, isEmpty);

      final remote = WebDavSyncDocument.decode(dav.public.bytes!);
      expect(remote.backup.history.single['id'], 'reading-progress');
      dav.seed(
        WebDavSyncDocument(
          backup(
            shelf: remote.backup.shelf,
            createdAt: remote.backup.createdAt,
          ),
          remote.removedShelf,
        ).encode(),
      );
      await service.sync();
      expect(service.status, '同步完成');
      expect(await LibraryStore.instance.history(), isEmpty);
      expect(historyWrites.where((event) => event.deleted), hasLength(1));
    } finally {
      await watch.cancel();
    }
  }, dav.client);
}

class _LocalWebDav {
  _LocalWebDav({
    SyncDocument? document,
    SyncSnapshot? baseline,
    this.journalEstablished = false,
  }) : document = document ?? SyncDocument(),
       baseline = baseline ?? SyncSnapshot({});

  static const _actor = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  String get actor => _actor;
  SyncDocument document;
  SyncSnapshot baseline;
  bool journalEstablished;
  int _nextWall = 10000;

  Future<SyncSnapshot> current() async {
    final library = await LibraryStore.instance.backupSnapshot();
    return SyncSnapshot.fromBackup(
      LibraryBackup.capture(
        shelf: ShelfStore.instance.records(),
        history: library.history,
        watched: library.watched,
      ),
    );
  }

  Future<void> capture() async {
    final currentSnapshot = await current();
    final firstCapture = document.vector.isEmpty;
    final keys = {...baseline.values.keys, ...currentSnapshot.values.keys};
    for (final key in keys) {
      final value = currentSnapshot.values[key];
      if (syncJson(value) == syncJson(baseline.values[key])) continue;
      final rawWall = value?['time'] ?? value?['addedAt'] ?? value?['at'];
      document.change(
        key,
        value,
        actor: actor,
        wall: firstCapture
            ? rawWall is num
                  ? rawWall.toInt()
                  : 0
            : _nextWall++,
      );
    }
    baseline = currentSnapshot;
  }

  Future<SyncDocument> sync(
    UpstreamWebDavExchange exchange, {
    bool? requireJournal,
  }) async {
    await capture();
    final merged = await exchange.sync(
      document.copy(),
      requireJournal: requireJournal ?? journalEstablished,
    );
    journalEstablished = true;
    await capture();
    merged.merge(document);
    document = merged.copy();
    await apply(SyncSnapshot.fromDocument(document));
    return document.copy();
  }

  Future<bool> apply(SyncSnapshot desired) async {
    final backup = desired.toBackup();
    final shelfApplied = await ShelfStore.instance.applySyncedRecords(
      incoming: backup.shelf,
      acceptsCurrent: (shelf) => SyncSnapshot.fromBackup(
        LibraryBackup.capture(shelf: shelf, history: [], watched: {}),
      ).sameDomain(baseline, 's|'),
    );
    if (shelfApplied) baseline.replaceDomain(desired, 's|');
    final libraryApplied = await LibraryStore.instance.applySyncedRecords(
      history: backup.history,
      watched: backup.watched,
      acceptsCurrent: (history, watched) {
        final current = SyncSnapshot.fromBackup(
          LibraryBackup.capture(shelf: [], history: history, watched: watched),
        );
        return current.sameDomain(baseline, 'h|') &&
            current.sameDomain(baseline, 'w|');
      },
    );
    if (libraryApplied) {
      baseline.replaceDomain(desired, 'h|');
      baseline.replaceDomain(desired, 'w|');
    }
    await capture();
    return shelfApplied && libraryApplied;
  }
}

class _DelayedSecureStorage extends TestFlutterSecureStoragePlatform {
  _DelayedSecureStorage(super.data);

  final activeConfigReadStarted = Completer<void>();
  final releaseFirstRead = Completer<void>();
  final writes = <String>[];
  String? failNextWrite;
  bool _delayed = false;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    if (!_delayed && key == 'fqapp.multi-device-sync.config.v1') {
      _delayed = true;
      activeConfigReadStarted.complete();
      await releaseFirstRead.future;
    }
    return super.read(key: key, options: options);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    writes.add(key);
    if (failNextWrite == key) {
      failNextWrite = null;
      throw StateError('secure write failed');
    }
    await super.write(key: key, value: value, options: options);
  }
}

class _TestDav {
  final public = _TestDavResource();
  final journal = _TestDavResource();
  final probe = _TestDavResource();
  void Function()? onProbeWrite;
  final log = <String>[];
  bool offline = false;

  http.Client client() => MockClient((request) {
    if (request.url.pathSegments.last.startsWith('fqapp-probe-')) {
      if (request.method == 'DELETE') {
        probe.remove();
        return Future.value(http.Response('', 204));
      }
      if (request.method == 'PUT') onProbeWrite?.call();
      return probe.handle(request, offline);
    }
    final metadata = request.url.pathSegments.last == WebDavClient.metadataName;
    log.add('${metadata ? 'journal' : 'public'} ${request.method}');
    return (metadata ? journal : public).handle(request, offline);
  });

  UpstreamWebDavExchange exchange() => UpstreamWebDavExchange(
    WebDavClient(config, client: client()),
    WebDavClient(config, forSyncMetadata: true, client: client()),
  );

  void seed(Uint8List bytes) => public.seed(bytes);
}

class _TestDavResource {
  Uint8List? bytes;
  int version = 0;
  int writes = 0;
  Uint8List? injectBeforeWrite;

  void seed(Uint8List value) {
    bytes = value;
    version++;
  }

  void remove() {
    bytes = null;
    version++;
  }

  Future<http.Response> handle(http.Request request, bool offline) async {
    if (offline) throw http.ClientException('offline');
    if (request.method == 'GET') {
      final value = bytes;
      return value == null
          ? http.Response('', 404)
          : http.Response.bytes(value, 200, headers: {'etag': '"$version"'});
    }
    if (request.method != 'PUT') return http.Response('', 405);
    writes++;
    final injected = injectBeforeWrite;
    if (injected != null) {
      injectBeforeWrite = null;
      seed(injected);
    }
    final existed = bytes != null;
    if ((!existed && request.headers['if-none-match'] != '*') ||
        (existed && request.headers['if-match'] != '"$version"')) {
      return http.Response('', 412);
    }
    bytes = request.bodyBytes;
    version++;
    return http.Response('', existed ? 204 : 201);
  }
}

Future<void> _putShelf(MediaItem value, {required int addedAt}) async {
  await Hive.box<dynamic>(ShelfStore.boxName).put(ShelfStore.keyOf(value), {
    'id': value.id,
    'kind': value.kind,
    'title': value.title,
    'cover': value.cover,
    'author': value.author,
    'badge': value.badge,
    'ep': value.ep,
    'addedAt': addedAt,
  });
}
