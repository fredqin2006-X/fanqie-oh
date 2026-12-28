import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/pages/multi_device_sync_page.dart';
import 'package:fqapp/pages/sync_folder_picker.dart';
import 'package:fqapp/pages/sync_setup_page.dart';
import 'package:fqapp/pages/webdav_sync_page.dart';
import 'package:fqapp/services/sync/sync_settings_store.dart';
import 'package:fqapp/services/sync/sync_setup_session.dart';
import 'package:fqapp/services/sync/sync_transport.dart';

import 'support/secure_key_storage_mock.dart';

void main() {
  late Map<String, String> secureKeys;

  setUp(() {
    secureKeys = mockSecureKeyStorage();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('backup page opens safe WebDAV migration guidance', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: LibraryBackupPage()));
    final entry = find.text('WebDAV 同步');
    await tester.drag(
      find.byKey(const ValueKey('backup-scroll')),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(WebDavSyncPage), findsOneWidget);
    expect(find.text('旧版 WebDAV 直接同步已停用'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'legacy WebDAV entry routes to preview-confirmed multi-device setup',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: WebDavSyncPage()));
      expect(secureKeys, isEmpty);
      await tester.tap(find.byKey(const ValueKey('open-multi-device-sync')));
      await tester.pumpAndSettle();
      expect(find.byType(MultiDeviceSyncPage), findsOneWidget);
      expect(secureKeys, isEmpty);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Jianguoyun suggests compat without silently changing settings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _FakeSyncStore(
      initial: {
        'provider': 'webdav',
        'endpoint': 'https://dav.jianguoyun.com/dav/',
        'username': 'reader',
        'password': 'app-code',
        'allowInsecureTls': 'true',
      },
    );
    final opened = <Map<String, String>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SyncSetupPage(
          provider: 'webdav',
          store: store,
          openSession: (values) async {
            opened.add(values);
            return _FakeSyncSession(values);
          },
          login: (_) async => null,
        ),
      ),
    );
    expect(find.textContaining('第三方应用密码'), findsOneWidget);
    expect(find.textContaining('公共网盘'), findsOneWidget);
    expect(store.configured, isEmpty);
    expect(opened, isEmpty);
    await tester.tap(find.text('切换到兼容模式'));
    await tester.pumpAndSettle();
    expect(find.text('切换到兼容模式'), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.ensureVisible(find.text('登录并继续'));
    await tester.tap(find.text('登录并继续'));
    await tester.pumpAndSettle();
    expect(opened.single['provider'], 'webdav-compat');
    expect(opened.single['password'], 'app-code');
    expect(opened.single['allowInsecureTls'], 'false');
    expect(find.textContaining('独立的可写文件夹'), findsOneWidget);
    await tester.tap(find.text('使用此目录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('临时文件'), findsOneWidget);
    expect(store.configured, isEmpty);
    await tester.ensureVisible(find.text('保存并启用'));
    await tester.tap(find.text('保存并启用'));
    await tester.pumpAndSettle();
    expect(store.configured.single['provider'], 'webdav-compat');
    expect(
      store.configured.single['endpoint'],
      'https://dav.jianguoyun.com/dav/',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV host hint follows edits and excludes lookalike domains', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SyncSetupPage(
          provider: 'webdav',
          store: _FakeSyncStore(),
          openSession: (values) async => _FakeSyncSession(values),
          login: (_) async => null,
        ),
      ),
    );
    final field = find.byKey(const ValueKey('sync-field-服务器地址'));
    for (final host in [
      'dav.jianguoyun.com.example.org',
      'DAV.JIANGUOYUN.COM.',
      'other.example',
    ]) {
      await tester.enterText(field, 'https://$host/dav/');
      await tester.pumpAndSettle();
      expect(
        find.text('切换到兼容模式'),
        host.startsWith('DAV.') ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('small screen shows save failure without scrolling again', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _DeniedSyncStore();
    await tester.pumpWidget(
      MaterialApp(
        home: SyncSetupPage(
          provider: 'webdav-compat',
          store: store,
          openSession: (values) async => _FakeSyncSession(values),
          login: (_) async => null,
        ),
      ),
    );
    for (final label in ['登录并继续', '使用此目录', '保存并启用']) {
      final button = find.text(label);
      if (button.hitTestable().evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          button,
          110,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    expect(store.configured, isEmpty);
    expect(find.byType(SyncSetupPage), findsOneWidget);
    final error = find.textContaining('目录不可写');
    expect(error.hitTestable(), findsOneWidget);
    expect(tester.getRect(error).bottom, lessThanOrEqualTo(568));
  });

  testWidgets('TLS warning can scroll to the last line on a short screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: SyncSetupPage(
          provider: 'webdav',
          store: _FakeSyncStore(
            initial: {
              'provider': 'webdav',
              'endpoint': 'https://pan.server.lan/fqapp/',
            },
          ),
          openSession: (values) async => _FakeSyncSession(values),
          login: (_) async => null,
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('sync-webdav-allow-insecure-tls'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final scroll = find.descendant(
      of: dialog,
      matching: find.byType(Scrollable),
    );
    final body = find.textContaining('不影响应用内其他网络请求');
    expect(scroll, findsOneWidget);
    await tester.drag(scroll, const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(body).bottom,
      lessThanOrEqualTo(tester.getRect(scroll).bottom + 1),
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  group('WebDAV skip HTTPS certificate verification UI', () {
    testWidgets(
      'defaults off, shows risk confirmation, resets on server host change, '
      'and persists per-server flag through setup',
      (tester) async {
        final store = _FakeSyncStore();
        final openedConfigs = <Map<String, String>>[];
        await tester.pumpWidget(
          MaterialApp(
            home: SyncSetupPage(
              provider: 'webdav',
              store: store,
              openSession: (values) async {
                openedConfigs.add(Map.of(values));
                return _FakeSyncSession(values);
              },
              login: (_) async => null,
            ),
          ),
        );

        final switchFinder = find.byKey(
          const ValueKey('sync-webdav-allow-insecure-tls'),
        );
        expect(switchFinder, findsOneWidget);
        expect(find.text('跳过 HTTPS 证书验证'), findsOneWidget);
        expect(find.textContaining('中间人截获'), findsOneWidget);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

        await tester.enterText(
          find.byKey(const ValueKey('sync-field-服务器地址')),
          'https://pan.server.lan/fqapp/',
        );
        await tester.enterText(
          find.byKey(const ValueKey('sync-field-账号')),
          'reader',
        );
        await tester.enterText(
          find.byKey(const ValueKey('sync-field-密码')),
          'secret',
        );

        // Turning ON shows confirmation dialog; cancelling keeps it OFF.
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(find.text('跳过 HTTPS 证书验证？'), findsOneWidget);
        expect(find.textContaining('pan.server.lan'), findsWidgets);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

        // Confirming enables it.
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('了解风险并开启'));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

        // Changing only the path on the same server keeps it ON.
        await tester.enterText(
          find.byKey(const ValueKey('sync-field-服务器地址')),
          'https://pan.server.lan/fqapp/sub/',
        );
        await tester.pump();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

        // Changing to a different server host resets it back to OFF.
        await tester.enterText(
          find.byKey(const ValueKey('sync-field-服务器地址')),
          'https://dav.example.com/fqapp/',
        );
        await tester.pump();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

        // Switch back to intranet server, re-confirm, connect and save.
        await tester.enterText(
          find.byKey(const ValueKey('sync-field-服务器地址')),
          'https://pan.server.lan/fqapp/',
        );
        await tester.pump();
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('了解风险并开启'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('登录并继续'));
        await tester.pumpAndSettle();
        expect(openedConfigs.single['allowInsecureTls'], 'true');
        expect(find.byType(SyncFolderPicker), findsOneWidget);

        await tester.tap(find.text('使用此目录'));
        await tester.pumpAndSettle();
        expect(find.text('HTTPS 证书验证'), findsOneWidget);
        expect(find.text('已跳过'), findsOneWidget);

        await tester.tap(find.text('保存并启用'));
        await tester.pumpAndSettle();
        expect(store.configured.single['allowInsecureTls'], 'true');
        expect(
          store.configured.single['endpoint'],
          'https://pan.server.lan/fqapp/',
        );
      },
    );

    testWidgets('hides WebDAV TLS bypass switch for non-WebDAV providers', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SyncSetupPage(
            provider: 'ftps',
            store: _FakeSyncStore(),
            openSession: (values) async => _FakeSyncSession(values),
            login: (_) async => null,
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('sync-webdav-allow-insecure-tls')),
        findsNothing,
      );
      expect(find.text('隐式 FTPS'), findsOneWidget);
    });

    testWidgets(
      'SyncFolderPicker lets webdav-compat select the root folder directly',
      (tester) async {
        final session = _FakeSyncSession({
          'provider': 'webdav-compat',
          'endpoint': 'https://pan.server.lan/fqapp/',
          'allowInsecureTls': 'true',
        });
        SyncFolder? picked;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await Navigator.of(context).push<SyncFolder>(
                    MaterialPageRoute(
                      builder: (_) => SyncFolderPicker(session: session),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.textContaining('创建并使用目录'), findsNothing);
        final button = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, '使用此目录'),
        );
        expect(button.onPressed, isNotNull);

        await tester.tap(find.text('使用此目录'));
        await tester.pumpAndSettle();
        expect(picked?.id, 'https://pan.server.lan/fqapp/');
      },
    );

    testWidgets(
      'MultiDeviceSyncPage shows visible reminder only when insecure TLS is on',
      (tester) async {
        final insecureStore = _FakeSyncStore(
          initial: {
            'provider': 'webdav',
            'endpoint': 'https://pan.server.lan/fqapp/',
            'allowInsecureTls': 'true',
            'enabled': 'true',
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MultiDeviceSyncPage(
              key: const ValueKey('insecure'),
              store: insecureStore,
            ),
          ),
        );
        expect(find.textContaining('已跳过 HTTPS 证书验证'), findsOneWidget);

        final strictStore = _FakeSyncStore(
          initial: {
            'provider': 'webdav',
            'endpoint': 'https://dav.example.com/fqapp/',
            'allowInsecureTls': 'false',
            'enabled': 'true',
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MultiDeviceSyncPage(
              key: const ValueKey('strict'),
              store: strictStore,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('已跳过 HTTPS 证书验证'), findsNothing);
      },
    );
  });
}

class _FakeSyncStore extends ChangeNotifier implements SyncSettingsStore {
  _FakeSyncStore({Map<String, String>? initial})
    : _config = Map.of(initial ?? const {});

  Map<String, String> _config;
  final List<Map<String, String>> configured = [];

  @override
  Map<String, String> get config => Map.unmodifiable(_config);

  @override
  Map<String, String> configFor(String provider) =>
      _config['provider'] == provider ? config : const {};

  @override
  bool get enabled => _config['enabled'] == 'true';

  @override
  bool get busy => false;

  @override
  String get status => '同步完成';

  @override
  DateTime? get lastSuccess => null;

  @override
  Future<void> configure(Map<String, String> config) async {
    _config = Map.of(config);
    configured.add(Map.of(config));
    notifyListeners();
  }

  @override
  Future<void> setAutoSync(bool enabled) async {
    _config = {..._config, 'enabled': '$enabled'};
    notifyListeners();
  }

  @override
  Future<void> sync() async {}
}

class _DeniedSyncStore extends _FakeSyncStore {
  @override
  Future<void> configure(Map<String, String> config) async {
    throw const SyncFailure('WebDAV 写入失败（HTTP 403），目录不可写，请选择有写入权限的独立文件夹');
  }
}

class _FakeSyncSession implements SyncSetupSession {
  _FakeSyncSession(Map<String, String> values) : config = Map.of(values);

  @override
  final Map<String, String> config;

  @override
  SyncFolder get root => SyncFolder(
    config['endpoint'] ?? 'https://pan.server.lan/fqapp/',
    '服务器目录',
    path: '/fqapp/',
  );

  @override
  Future<List<SyncFolder>> folders(SyncFolder parent) async => const [];

  @override
  Future<SyncFolder> createFolder(SyncFolder parent, String name) async =>
      SyncFolder('${parent.id}$name/', name, parent: parent.id);

  @override
  Map<String, String> select(SyncFolder folder) => {
    ...config,
    'endpoint': folder.id,
  };

  @override
  void close() {}
}
