import 'dart:convert';
import 'dart:io';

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

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/sync_transport.dart';

import 'support/secure_key_storage_mock.dart';
import 'support/self_signed_tls_server.dart';

class _RealTlsHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('MultiDeviceSyncService syncs over real self-signed HTTPS only when '
      'explicitly enabled, persists per-server flag, and preserves profile '
      'when re-enabling TLS checks', () async {
    final flutterSecureValues = <String, String>{};
    mockSecureKeyStorage(flutterSecureValues);
    FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
      flutterSecureValues,
    );
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp(
      'fqapp-webdav-tls-',
    );
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();

    final server = await SelfSignedWebDavServer.start();
    final service = MultiDeviceSyncService.instance;
    try {
      await service.initialize();
      await HttpOverrides.runWithHttpOverrides(() async {
        final strictConfig = <String, String>{
          'provider': 'webdav',
          'endpoint': server.rootUrl,
          'username': server.username,
          'password': server.password,
          'allowInsecureTls': 'false',
          'enabled': 'true',
        };
        await expectLater(
          service.previewWebDav(strictConfig),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('证书'),
            ),
          ),
        );

        await ShelfStore.instance.add(
          MediaItem(
            id: 'lan-book',
            kind: 'book',
            title: '内网测试书',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            source: 'fanqie',
          ),
        );
        final insecureConfig = <String, String>{
          ...strictConfig,
          'allowInsecureTls': 'true',
        };
        final preview = await service.previewWebDav(insecureConfig);
        expect(preview.localShelf, 1);

        await service.configure({
          ...insecureConfig,
          'webdavPreview': preview.revision,
        });
        expect(
          server.files.keys.where((key) => key.contains('fqapp-probe-')),
          isEmpty,
        );
        final savedProfile = service.config['profile']!;
        expect(service.config['allowInsecureTls'], 'true');
        expect(service.configFor('webdav')['allowInsecureTls'], 'true');
        // Switching to webdav-compat must not inherit TLS bypass by default.
        expect(service.configFor('webdav-compat')['allowInsecureTls'], isNull);

        final persisted =
            jsonDecode(
                  flutterSecureValues['fqapp.multi-device-sync.config.v1']!,
                )
                as Map<String, dynamic>;
        expect(persisted['allowInsecureTls'], 'true');

        await service.sync();
        expect(service.status, '同步完成');
        expect(server.files.containsKey('/fqapp/fqapp-sync.json'), isTrue);
        expect(
          server.files.containsKey('/fqapp/fqapp-webdav-state.json'),
          isTrue,
        );

        // Switching allowInsecureTls back to false against the self-signed
        // server must reject the connection with a certificate error.
        await expectLater(
          service.configure({
            ...strictConfig,
            'webdavPreview': preview.revision,
          }),
          throwsA(
            isA<SyncFailure>().having(
              (error) => error.message,
              'message',
              contains('证书'),
            ),
          ),
        );

        // Re-enabling strict TLS after installing a trusted cert (mocked
        // strict HTTPS endpoint via http.runWithClient) must reject the
        // stale preview revision and preserve the profile once re-previewed.
        http.Client trustedRemote() => MockClient((request) async {
          final path = request.url.path;
          if (path.contains('/fqapp-probe-')) {
            if (request.method == 'PUT') {
              server.files[path] = (bytes: request.bodyBytes, etag: '"test"');
              return http.Response('', 201);
            }
            if (request.method == 'DELETE') server.files.remove(path);
          }
          final entry = server.files[path];
          if (request.method == 'GET') {
            return entry == null
                ? http.Response('', 404)
                : http.Response.bytes(
                    entry.bytes,
                    200,
                    headers: {'etag': entry.etag},
                  );
          }
          return http.Response('', 204);
        });
        await http.runWithClient(() async {
          await expectLater(
            service.configure({
              ...strictConfig,
              'webdavPreview': preview.revision,
            }),
            throwsA(
              isA<SyncFailure>().having(
                (error) => error.message,
                'message',
                contains('重新预览'),
              ),
            ),
          );
          final strictPreview = await service.previewWebDav(strictConfig);
          expect(strictPreview.revision, isNot(preview.revision));
          await service.configure({
            ...strictConfig,
            'webdavPreview': strictPreview.revision,
          });
          expect(service.config['allowInsecureTls'], 'false');
          expect(service.config['profile'], savedProfile);
        }, trustedRemote);

        // webdav-compat mode also syncs end-to-end against self-signed TLS
        // once explicitly opted in.
        await service.configure({
          'provider': 'webdav-compat',
          'endpoint': server.rootUrl,
          'username': server.username,
          'password': server.password,
          'allowInsecureTls': 'true',
          'enabled': 'true',
        });
        await service.sync();
        expect(service.status, '同步完成');
        expect(
          server.files.keys.where((key) => key.contains('fqapp-probe-')),
          isEmpty,
        );
        expect(
          server.files.keys.any(
            (path) =>
                RegExp(r'/fqapp/[a-f0-9]{32}\.[ab]\.json$').hasMatch(path),
          ),
          isTrue,
        );
      }, _RealTlsHttpOverrides());
    } finally {
      await service.shutdown();
      await server.close();
      await Hive.close().timeout(
        const Duration(seconds: 10),
        onTimeout: () => const <void>[],
      );
      await directory.delete(recursive: true);
    }
  });
}
