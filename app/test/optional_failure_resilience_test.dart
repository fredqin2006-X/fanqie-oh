import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/backup_snapshots_page.dart';
import 'package:fqapp/pages/multi_device_sync_page.dart';
import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/ai_reading/ai_backup.dart';
import 'package:fqapp/services/ai_reading/ai_models.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/app_lock_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/backup_snapshot_store.dart';
import 'package:fqapp/services/legado_book_service.dart';
import 'package:fqapp/services/legado_http_client.dart';
import 'package:fqapp/services/legado_js_engine.dart';
import 'package:fqapp/services/legado_reader_bridge.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/sync_capture_work.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/services/sync/sync_transport.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:fqapp/widgets/book_source_switcher.dart';

MediaItem _bookItem(String id, String title) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: '作者',
  badge: '',
  ep: '',
  kind: 'book',
);

const _sampleLegadoSource = LegadoBookSource(
  bookSourceUrl: 'https://resilience.example.test',
  bookSourceName: '容错测试书源',
  enabledCookieJar: true,
  searchUrl: 'https://resilience.example.test/s?q={{key}}',
  ruleSearch: LegadoSearchRule(
    bookList: '.item',
    name: 'a@text',
    bookUrl: 'a@href',
  ),
);

const _sampleLegadoBook = LegadoBookItem(
  sourceUrl: 'https://resilience.example.test',
  sourceName: '容错测试书源',
  bookUrl: 'https://resilience.example.test/book/1',
  name: '测试小说',
  author: '测试作者',
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  late Directory tempDir;

  Future<void> resetHive() async {
    await Hive.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <void>[],
    );
    Hive.init(tempDir.path);
  }

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorageChannel,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('resilience_audit_test_');
    await resetHive();
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await TextReplacementStore.instance.reload();
    ReaderStyleStore.instance.resetForTesting(
      supportDirectoryProvider: () async => tempDir,
    );
    LegadoSourceStore.instance.resetForTest();
    LegadoReaderBridge.preferencesProviderForTest = null;
    MultiDeviceSyncService.instance.resetForTesting();
  });

  tearDown(() async {
    MultiDeviceSyncService.instance.resetForTesting();
    LegadoSourceStore.instance.resetForTest();
    LegadoReaderBridge.preferencesProviderForTest = null;
    ReaderStyleStore.instance.resetForTesting();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorageChannel,
      null,
    );
    SecureKeyProvider.instance.resetForTest();
    await Hive.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <void>[],
    );
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  // #1 [P0]: Incomplete snapshot capture must omit failed optional domains and
  // never wipe existing live data on rollback.
  test(
    '#1 snapshot omits failed optional stores and rollback preserves live data',
    () async {
      await ShelfStore.instance.add(_bookItem('1001', '原书'));
      await ReaderBookmarkStore.instance.add(
        const ReaderBookmark(
          bookId: '1001',
          chapterId: 'ch1',
          title: '第一章',
          text: '书签摘录',
          sourceOffset: 4,
          createdAt: 1000,
        ),
      );
      await ReaderUnderlineStore.instance.addRange(
        const ReaderRangeUnderline(
          bookId: '1001',
          chapterId: 'ch1',
          start: 0,
          end: 6,
          text: '划线摘录',
          createdAt: 1001,
        ),
      );
      final sp = await SharedPreferences.getInstance();
      await sp.setString(themeModeKey, 'dark');
      await sp.setDouble('reader_font_size', 22.0);
      // Corrupt replacement store JSON so loadFailed == true during capture.
      await sp.setString(TextReplacementStore.preferenceKey, '{corrupt');
      await TextReplacementStore.instance.reload();
      expect(TextReplacementStore.instance.loadFailed, isTrue);

      final faultySnapshotStore = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
        bookmarksReader: () async => throw StateError('bookmark box locked'),
        underlinesReader: () async => throw StateError('underline box locked'),
        preferencesProvider: () async => throw StateError('prefs unavailable'),
      );

      final meta = await faultySnapshotStore.capture(reason: '故障注入快照');
      expect(
        meta.omittedDomains,
        containsAll(const [
          'bookmarks',
          'underlines',
          'textReplacements',
          'themes',
          'settings',
        ]),
      );
      expect(meta.summary, contains('未包含：'));

      // Restore live replacement rules and mutate shelf before rolling back.
      await TextReplacementStore.instance.save(
        enabled: true,
        rules: const [
          TextReplacementRule(id: 'r1', pattern: '错', replacement: '对'),
        ],
      );
      await ShelfStore.instance.add(_bookItem('2002', '待回滚新增书'));

      final healthySnapshotStore = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
      );
      await healthySnapshotStore.rollback(meta.id);

      // Core shelf is rolled back, while all omitted optional stores stay intact.
      expect(ShelfStore.instance.records().map((r) => r.item.id), ['1001']);
      expect(await ReaderBookmarkStore.instance.backupSnapshot(), hasLength(1));
      final underlines = await ReaderUnderlineStore.instance.backupSnapshot();
      expect(underlines.selections, hasLength(1));
      expect(TextReplacementStore.instance.snapshot.rules, hasLength(1));
      expect(sp.getString(themeModeKey), 'dark');
      expect(sp.getDouble('reader_font_size'), 22.0);
    },
  );

  // #2 [P1]: Sync must skip unreadable optional domains instead of generating
  // cloud deletion tombstones (null).
  test(
    '#2 sync skips unreadable optional domains without emitting deletion tombstones',
    () async {
      // 2a. Pure diffLocalSyncCapture check with skippedPrefixes.
      final baseline = SyncSnapshot({
        's|book|1001': {'id': '1001', 'kind': 'book', 'title': '原书'},
        'bm|abc': {'bookId': '1001', 'chapterId': 'c1'},
        'tr|r1': {'id': 'r1', 'pattern': 'a', 'replacement': 'b'},
        'trm|enabled': {'enabled': true},
      });
      final partialCurrent = SyncSnapshot({
        's|book|1001': {'id': '1001', 'kind': 'book', 'title': '原书'},
      });
      final diff = await diffLocalSyncCapture(
        partialCurrent,
        baseline,
        null,
        skippedPrefixes: const {'bm|', 'tr|', 'trm|'},
      );
      expect(diff.changes, isEmpty);
      expect(diff.current.values.keys, containsAll(['bm|abc', 'tr|r1']));

      // 2b. Service-level capture fault injection on MultiDeviceSyncService.
      final secretValues = <String, String>{};
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        secureStorageChannel,
        (call) async {
          final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
          final key = args['key'] as String?;
          switch (call.method) {
            case 'read':
              return secretValues[key];
            case 'write':
              if (key != null) secretValues[key] = args['value'] as String;
              return null;
            case 'delete':
              secretValues.remove(key);
              return null;
            default:
              return null;
          }
        },
      );

      await ShelfStore.instance.add(_bookItem('1001', '原书'));
      await ReaderBookmarkStore.instance.add(
        const ReaderBookmark(
          bookId: '1001',
          chapterId: 'ch1',
          title: '第一章',
          text: '书签',
          sourceOffset: 1,
          createdAt: 1000,
        ),
      );
      await TextReplacementStore.instance.save(
        enabled: true,
        rules: const [
          TextReplacementRule(id: 'r1', pattern: '旧', replacement: '新'),
        ],
      );
      final sp = await SharedPreferences.getInstance();
      await sp.setString(themeModeKey, 'dark');
      await sp.setDouble('reader_font_size', 21.0);

      final sync = MultiDeviceSyncService.instance;
      await sync.initialize(force: true);
      await sync.captureForTesting();

      final initialKeys = sync.baselineForTesting.values.keys.toSet();
      expect(initialKeys.any((k) => k.startsWith('bm|')), isTrue);
      expect(initialKeys.any((k) => k.startsWith('tr|')), isTrue);
      expect(initialKeys.any((k) => k.startsWith('th|')), isTrue);
      expect(initialKeys.any((k) => k.startsWith('st|')), isTrue);

      // Now inject failures into optional stores during capture.
      sync.bookmarksReaderForTest = () async =>
          throw StateError('bookmark failure');
      sync.underlinesReaderForTest = () async =>
          throw StateError('underline failure');
      sync.preferencesProviderForTest = () async =>
          throw StateError('prefs failure');
      await sp.setString(TextReplacementStore.preferenceKey, '{broken');
      await TextReplacementStore.instance.reload();

      final changed = await sync.captureForTesting();
      expect(changed, isFalse);
      expect(
        sync.lastSkippedDomains,
        containsAll(const ['书签', '划线', '替换规则', '主题与设置']),
      );
      // No null tombstone should be written to SyncDocument for skipped domains.
      final doc = sync.documentForTesting;
      for (final key in initialKeys) {
        if (key.startsWith('bm|') ||
            key.startsWith('tr|') ||
            key.startsWith('trm|') ||
            key.startsWith('th|') ||
            key.startsWith('st|')) {
          expect(doc.visible.containsKey(key), isTrue);
          expect(sync.baselineForTesting.values.containsKey(key), isTrue);
        }
      }
    },
  );

  // #3 [P1]: Corrupt readConfig.json / failing storage must fall back to
  // default layout preset instead of permanently blocking reading.
  test(
    '#3 ReaderStyleStore falls back to default on corrupt config and recovers on reload',
    () async {
      final configFile = File('${tempDir.path}/readConfig.json');
      await configFile.writeAsString('{invalid-json');
      ReaderStyleStore.instance.resetForTesting(
        supportDirectoryProvider: () async => tempDir,
        preferencesProvider: () async => throw StateError('prefs failed'),
      );

      await ReaderStyleStore.instance.load();
      expect(ReaderStyleStore.instance.warning, isNotNull);
      expect(ReaderStyleStore.instance.presets, isNotEmpty);
      final resolved = await ReaderStyleStore.instance.resolve(
        'book-1',
        const ReaderPreferences(),
      );
      expect(resolved.fontSize, greaterThan(0));

      // Repair config and preferences, then reload -> recovers cleanly.
      await configFile.writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'presets': [
            {
              'id': 'custom',
              'name': '护眼',
              'preferences': const ReaderPreferences(fontSize: 24).toJson(),
            },
          ],
          'books': <String, dynamic>{},
        }),
      );
      ReaderStyleStore.instance.preferencesProviderForTest =
          SharedPreferences.getInstance;
      await ReaderStyleStore.instance.reload();
      expect(ReaderStyleStore.instance.warning, isNull);
      expect(ReaderStyleStore.instance.presets.first.id, 'custom');
      final recovered = await ReaderStyleStore.instance.resolve(
        'book-1',
        const ReaderPreferences(),
      );
      expect(recovered.fontSize, 24);
    },
  );

  // #4 [P2]: Unavailable AI boxes must be caught in preflight before touching
  // shelf/history, and AiStore writes must throw instead of silently no-oping.
  test(
    '#4 AI restore preflight fails before writing shelf and AiStore never silently drops writes',
    () async {
      final now = DateTime(2026, 12, 16);
      final payload = AiBackupPayload(
        feedback: const [],
        prompts: [
          AiPromptRecord(
            promptId: 'p1',
            revision: 1,
            source: 'user',
            text: '保持原意',
            hash: 'abc123',
            createdAt: now,
          ),
        ],
        candidates: const [],
        trials: const [],
        trialResults: const [],
        usage: const [],
        pending: const [],
        createdAt: now,
      );
      final encodedAi = base64Encode(
        gzip.encode(utf8.encode(jsonEncode(payload.toJson()))),
      );
      final backup = LibraryBackup.capture(
        shelf: [ShelfRecord(item: _bookItem('9001', '不应写入'), addedAt: now)],
        history: const [],
        watched: const {},
        aiData: encodedAi,
      );

      // Force AI store unavailable (boxes not open) by closing all boxes and
      // reopening only core stores while keeping AiStore unavailable.
      expect(AiStore.instance.isAvailable, isFalse);

      // Direct AiStore writes must fail closed rather than silently no-op.
      await expectLater(
        AiStore.instance.putPrompt(payload.prompts.first),
        throwsStateError,
      );
      await expectLater(
        AiStore.instance.putPending(
          AiPendingBinding(
            id: 'pend1',
            sourceBookId: 'local_1',
            sourceChapterId: 'c1',
            title: '第一章',
            canonicalHash: 'deadbeef',
            canonicalVersion: 1,
            createdAt: now,
          ),
        ),
        throwsStateError,
      );

      // Prepare directly while AI store is unavailable -> fails in preflight.
      await expectLater(
        AiBackupService.instance.prepareEncoded(encodedAi),
        throwsStateError,
      );

      // Full restore with a non-initializing AI backup service wrapper ensures
      // shelf is untouched when AI preflight rejects unavailable boxes.
      final service = LibraryBackupService(
        snapshotStore: BackupSnapshotStore(
          supportDirectoryProvider: () async => tempDir,
        ),
      );
      // Close Hive boxes right after AI init? Instead make AI boxes unopenable
      // by placing a directory at the prompts box file path so AiStore.init fails.
      final blocker = Directory(
        '${tempDir.path}/${AiStore.promptsBoxName}.hive',
      );
      await blocker.create(recursive: true);

      await expectLater(
        service.restore(backup, captureSnapshot: false),
        throwsStateError,
      );
      // Shelf must NOT have been mutated before AI preflight failed.
      expect(ShelfStore.instance.records(), isEmpty);
    },
  );

  // #5 [P2]: AppLockService must never claim disable/rollback succeeded while
  // a stale `true` marker remains, and must heal stale markers when prefs recover.
  test(
    '#5 AppLockService refuses false disable/rollback on marker write failure and heals stale marker',
    () async {
      final storage = _MemorySecureStorage();
      var failPrefWrites = false;
      final backingStore = _ToggleableFailingPrefsStore(
        shouldFailWrites: () => failPrefWrites,
      );
      SharedPreferencesStorePlatform.instance = backingStore;

      AppLockService makeService() => AppLockService(
        storage: storage,
        verifierForTesting: (passcode, salt) async =>
            crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
      );

      final service = makeService();
      await service.load();
      expect(
        await service.enable(passcode: '123456', confirmation: '123456'),
        AppLockOperationResult.success,
      );
      expect(service.status, AppLockStatus.enabled);

      // Inject marker clear failure during disable().
      failPrefWrites = true;
      final disableRes = await service.disable('123456');
      expect(disableRes, AppLockOperationResult.unavailable);
      // Credential is restored so lock state remains consistent with marker.
      expect(service.status, AppLockStatus.enabled);
      expect(storage.values, isNotEmpty);

      // Enable confirmation mismatch rollback with marker clear failure.
      failPrefWrites = false;
      expect(await service.disable('123456'), AppLockOperationResult.success);
      final dropReadStorage = _DropAfterWriteSecureStorage();
      final rollbackService = AppLockService(
        storage: dropReadStorage,
        verifierForTesting: (passcode, salt) async =>
            crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
      );
      await rollbackService.load();
      backingStore.failOnlyFalseWrites = true;
      expect(
        await rollbackService.enable(
          passcode: '123456',
          confirmation: '123456',
        ),
        AppLockOperationResult.unavailable,
      );
      expect(rollbackService.status, AppLockStatus.unavailable);
      expect(rollbackService.hasPendingMarkerCleanup, isTrue);

      // Missing credential + stale `true` marker fails to clear -> heals on retry.
      // Reload preferences to simulate a fresh launch reading the stale persisted `true`.
      final sp = await SharedPreferences.getInstance();
      await sp.reload();
      expect(sp.getBool('fqapp_app_lock_enabled_v1'), isTrue);
      backingStore.failOnlyFalseWrites = true;
      final missingCredService = AppLockService(
        storage: _MemorySecureStorage(),
        verifierForTesting: (passcode, salt) async =>
            crypto.sha256.convert([...utf8.encode(passcode), ...salt]).bytes,
      );
      await missingCredService.load();
      expect(missingCredService.status, AppLockStatus.disabled);
      expect(missingCredService.hasPendingMarkerCleanup, isTrue);

      backingStore.failOnlyFalseWrites = false;
      await missingCredService.load();
      expect(missingCredService.hasPendingMarkerCleanup, isFalse);
      await sp.reload();
      expect(sp.getBool('fqapp_app_lock_enabled_v1'), isFalse);
    },
  );

  // #6 [P2]: Legado optional session state read failure must degrade cleanly
  // instead of crashing HTTP requests or JS rule execution.
  test(
    '#6 Legado optional session failures degrade cleanly for HTTP and JS',
    () async {
      LegadoSourceStore.instance.preferencesProviderForTest = () async =>
          throw StateError('prefs unavailable');

      final httpClient = LegadoHttpClient(
        client: MockClient(
          (req) async => http.Response(
            '<html>ok</html>',
            200,
            headers: {'set-cookie': 'sid=abc; Path=/'},
          ),
        ),
      );
      final resp = await httpClient.send(
        const LegadoRequestSpec(url: 'https://resilience.example.test/page'),
        source: _sampleLegadoSource,
      );
      expect(resp.statusCode, 200);
      expect(resp.body, '<html>ok</html>');

      final js = LegadoJsEngine(httpClient: httpClient);
      final out = await js.eval(
        'result + "_ok"',
        LegadoJsContext(
          source: _sampleLegadoSource,
          baseUrl: 'https://resilience.example.test/page',
          result: 'hello',
        ),
      );
      expect(out, 'hello_ok');
    },
  );

  // #7 [P2]: Never-configured sync enters MultiDeviceSyncPage cleanly when
  // secure storage fails; previously-configured sync stays fail-closed.
  testWidgets(
    '#7 unconfigured sync degrades gracefully on secure storage failure while configured stays closed',
    (tester) async {
      // Pre-open the Hive box outside FakeAsync so widget initState completes cleanly.
      await tester.runAsync(() => Hive.openBox('multi_device_sync_v1'));

      // 7a. Never-configured install with failing secure storage.
      await tester.pumpWidget(const MaterialApp(home: MultiDeviceSyncPage()));
      await tester.pumpAndSettle();

      expect(MultiDeviceSyncService.instance.ready, isTrue);
      expect(MultiDeviceSyncService.instance.secureStorageAvailable, isFalse);
      expect(find.text('启用自动同步'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sync-recheck-secure-storage')),
        findsOneWidget,
      );
      Object? configureError;
      await tester.runAsync(() async {
        try {
          await MultiDeviceSyncService.instance.configure({
            'provider': 'webdav-compat',
            'endpoint': 'https://dav.example.com/fq/',
            'username': 'u',
            'password': 'p',
            'enabled': 'true',
          });
        } catch (error) {
          configureError = error;
        }
      });
      expect(configureError, isA<SyncFailure>());

      // 7b. Previously-configured install stays fail-closed on secure storage failure.
      MultiDeviceSyncService.instance.resetForTesting();
      SharedPreferences.setMockInitialValues({
        'fqapp_multi_device_sync_configured_v1': true,
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: MultiDeviceSyncPage(key: ValueKey('configured')),
        ),
      );
      await tester.pumpAndSettle();

      expect(MultiDeviceSyncService.instance.ready, isFalse);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('启用自动同步'), findsNothing);
    },
  );

  // #8 [P2]: Backup export explicitly reports omitted text replacements,
  // themes, and portable settings instead of silently dropping them.
  test(
    '#8 backup export reports omitted replacements, themes, and settings',
    () async {
      await ShelfStore.instance.add(_bookItem('1001', '剑来'));
      final sp = await SharedPreferences.getInstance();
      await sp.setString(TextReplacementStore.preferenceKey, '{bad-json');
      await TextReplacementStore.instance.reload();

      final service = LibraryBackupService(
        snapshotStore: BackupSnapshotStore(
          supportDirectoryProvider: () async => tempDir,
        ),
        preferencesProvider: () async => throw StateError('prefs locked'),
      );

      final backup = await service.capture(
        includeAi: false,
        includeReplacements: true,
        includeThemes: true,
        includeSettings: true,
      );
      expect(backup.shelf, hasLength(1));
      expect(service.lastExtrasExportNote, isNotNull);
      expect(service.lastExtrasExportNote, contains('替换规则'));
      expect(service.lastExtrasExportNote, contains('主题配置'));
      expect(service.lastExtrasExportNote, contains('便携设置'));
    },
  );

  // #9 [P3]: Corrupt snapshot index must be reported as an error (not
  // disguised as "暂无历史快照") and must never be overwritten by capture().
  testWidgets(
    '#9 corrupt snapshot index is not disguised as empty and not overwritten',
    (tester) async {
      final store = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
      );
      const corruptContent = '{{{corrupt-index';
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_bookItem('1001', '原书'));
        final first = await store.capture(reason: '初始快照');

        final indexFile = File(
          '${tempDir.path}${Platform.pathSeparator}backup_snapshots${Platform.pathSeparator}index.json',
        );
        await indexFile.writeAsString(corruptContent);

        await expectLater(store.list(), throwsFormatException);
        await expectLater(
          store.capture(reason: '不应覆盖索引'),
          throwsFormatException,
        );
        expect(await indexFile.readAsString(), corruptContent);
        // Original payload remains intact on disk.
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}backup_snapshots${Platform.pathSeparator}${first.id}.json.gz',
          ).exists(),
          isTrue,
        );
      });

      await tester.pumpWidget(
        MaterialApp(home: BackupSnapshotsPage(store: store)),
      );
      for (
        var i = 0;
        i < 20 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }

      expect(find.textContaining('暂无历史快照'), findsNothing);
      expect(find.textContaining('快照索引已损坏'), findsOneWidget);
      expect(find.byKey(const Key('snapshot-reload-retry')), findsOneWidget);
    },
  );

  // #10 [P3]: Legado rememberBook persistence failure must not block detail
  // display or opening ReaderPage.
  testWidgets(
    '#10 Legado rememberBook failure degrades cleanly without blocking reader open',
    (tester) async {
      LegadoReaderBridge.preferencesProviderForTest = () async =>
          throw StateError('prefs write error');

      final remembered = await LegadoReaderBridge.rememberBook(
        _sampleLegadoSource,
        _sampleLegadoBook,
      );
      expect(remembered, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => LegadoReaderBridge.openInMainReader(
                  context,
                  source: _sampleLegadoSource,
                  book: _sampleLegadoBook,
                  chapters: const [
                    LegadoChapterItem(
                      title: '第一章',
                      url: 'https://resilience.example.test/c1',
                      index: 0,
                    ),
                  ],
                ),
                child: const Text('打开正文'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开正文'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.byType(ReaderPage), findsOneWidget);
    },
  );

  // #11 [P3]: LegadoSourceStore.init() failure must not latch `_initialized`,
  // and BookSourceSwitcher still opens with a warning and working retry.
  testWidgets(
    '#11 LegadoSourceStore init retries after failure and switcher sheet still opens',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'fq_legado_book_sources_v1': jsonEncode([_sampleLegadoSource.toJson()]),
      });

      var failPrefs = true;
      LegadoSourceStore.instance.preferencesProviderForTest = () async {
        if (failPrefs) throw StateError('prefs temporary failure');
        return SharedPreferences.getInstance();
      };

      // Unit check: first init fails, second init after recovery loads sources.
      await expectLater(LegadoSourceStore.instance.init(), throwsStateError);
      expect(LegadoSourceStore.instance.sources, isEmpty);

      // Widget check: switcher sheet opens with warning + retry while failing.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: BookSourceSwitcherChip())),
        ),
      );
      await tester.tap(find.text('默认书源'));
      await tester.pumpAndSettle();

      expect(find.text('内置默认（番茄）'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book-source-init-warning')),
        findsOneWidget,
      );
      expect(find.textContaining('社区书源加载失败'), findsOneWidget);

      // Clear fault and tap retry -> Legado source appears and warning clears.
      failPrefs = false;
      await tester.tap(find.byKey(const ValueKey('book-source-init-retry')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('book-source-init-warning')),
        findsNothing,
      );
      expect(find.text('容错测试书源'), findsOneWidget);
    },
  );

  // #12 [P3]: PluginManagerPage must handle ZIP file picker exceptions with
  // understandable feedback and a retry entry.
  testWidgets(
    '#12 PluginManagerPage handles file picker exceptions with message and retry',
    (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PluginManagerPage(
            pickZipFile: ({acceptedTypeGroups = const []}) async {
              attempts++;
              if (attempts == 1) {
                throw MissingPluginException('no file_selector implementation');
              }
              throw PlatformException(
                code: 'PERMISSION_DENIED',
                message: '拒绝访问存储',
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('导入 ZIP'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(attempts, 1);
      expect(find.textContaining('不支持系统文件选择器'), findsWidgets);

      await tester.tap(find.text('重试导入'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(attempts, 2);
      expect(find.textContaining('拒绝访问存储'), findsWidgets);
    },
  );
}

class _MemorySecureStorage implements SecureKeyStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _DropAfterWriteSecureStorage implements SecureKeyStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {
    // Simulates a write that fails verification read-back.
  }

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _ToggleableFailingPrefsStore extends InMemorySharedPreferencesStore {
  _ToggleableFailingPrefsStore({required this.shouldFailWrites})
    : super.empty();

  final bool Function() shouldFailWrites;
  bool failOnlyFalseWrites = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (shouldFailWrites()) return false;
    if (failOnlyFalseWrites && value == false) return false;
    return super.setValue(valueType, key, value);
  }
}
