import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/backup_extras.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/reader_marks_backup.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/models/webdav_sync_document.dart';
import 'package:fqapp/pages/backup_snapshots_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/backup_snapshot_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:fqapp/services/theme_package.dart';

MediaItem _item(String id, String title) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: '作者',
  badge: '',
  ep: '',
  kind: 'book',
);

ThemePackage _themeWithLocalPaths(String id, String name) => ThemePackage(
  id: id,
  name: name,
  baseStyle: AppThemeStyle.study,
  light: const ThemeColors(
    accent: Color(0xFF3E6A72),
    background: Color(0xFFF6F1E6),
    card: Color(0xFFFFFCF6),
    text: Color(0xFF1F2328),
    muted: Color(0xFF6B7280),
  ),
  dark: const ThemeColors(
    accent: Color(0xFF7FA9B0),
    background: Color(0xFF14171A),
    card: Color(0xFF1D2227),
    text: Color(0xFFECEFF4),
    muted: Color(0xFF9AA4B2),
  ),
  radius: 14,
  extensions: const {
    'background': {
      'day': {'path': '/data/user/0/secret_bg.png', 'opacity': 0.8},
    },
    'covers': {
      'shape': 'rounded',
      'defaultCoverPath': '/data/user/0/default_cover.png',
      'albumPaths': ['/data/user/0/a.png'],
    },
    'typography': {
      'customFontPath': '/data/user/0/font.ttf',
      'customFontFamily': 'theme-font-abc',
      'titleScale': 1.1,
    },
    'navigation': {
      'customIcons': {'home': '/data/user/0/icon.png'},
      'launcherIcon': 'default',
    },
  },
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorage = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  late Directory tempDir;

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('p1_4_backup_test_');
    await Hive.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <void>[],
    );
    Hive.init(tempDir.path);
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    await TextReplacementStore.instance.reload();
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorage,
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

  test(
    'Full 6-domain local backup captures, sanitizes secrets/paths, merges idempotently, and auto-snapshots before restore',
    () async {
      final snapshotStore = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
      );
      final service = LibraryBackupService(snapshotStore: snapshotStore);

      // Seed local data across all 6 new domains + forbidden secrets/paths.
      await ShelfStore.instance.add(_item('1001', '剑来'));
      await LibraryStore.instance.accumulateReadTime(
        '1001',
        'book',
        360,
        at: DateTime(2026, 5, 1),
      );
      await LibraryStore.instance.accumulateReadTime(
        'local_123_abc',
        'book',
        999,
        at: DateTime(2026, 5, 1),
      );
      final groupId = await ShelfGroupStore.instance.addGroup('仙侠精选');
      await ShelfGroupStore.instance.assignKeys(['book:1001'], groupId);
      await ReaderBookmarkStore.instance.add(
        const ReaderBookmark(
          bookId: '1001',
          chapterId: 'ch1',
          title: '第一章',
          text: '小镇少年',
          sourceOffset: 12,
          createdAt: 1000,
        ),
      );
      await ReaderUnderlineStore.instance.addRange(
        const ReaderRangeUnderline(
          bookId: '1001',
          chapterId: 'ch1',
          start: 0,
          end: 8,
          text: '剑气长城',
          createdAt: 1001,
        ),
      );
      await TextReplacementStore.instance.save(
        enabled: true,
        rules: [
          TextReplacementRule(
            id: 'r1',
            pattern: '错字',
            replacement: '正字',
            isRegex: false,
            enabled: true,
          ),
        ],
      );
      final sp = await SharedPreferences.getInstance();
      await sp.setString(themeModeKey, 'dark');
      await sp.setBool(oledModeKey, true);
      await sp.setString(AppThemeStyleStore.storageKey, 'study');
      await sp.setString(
        AppThemeStyleStore.libraryKey,
        jsonEncode({
          'version': 1,
          'style': 'study',
          'selectedId': 'pkg-1',
          'themes': [_themeWithLocalPaths('pkg-1', '自定义书斋').toJson()],
        }),
      );
      await sp.setDouble('reader_font_size', 22.0);
      await sp.setDouble('system_tts_rate', 1.5);
      // Forbidden keys that must NEVER be exported.
      await sp.setString('reader_custom_image_path', '/sdcard/private.jpg');
      await sp.setString('system_tts_engine', 'com.example.tts');
      await sp.setString('ai_api_key_secret', 'sk-never-export');

      final exported = await service.capture(
        includeAi: false,
        includeReadingMarks: true,
        includeStats: true,
        includeReplacements: true,
        includeThemes: true,
        includeSettings: true,
      );

      // Verify local_* excluded from stats, secrets/paths stripped.
      expect(exported.readingStats!.days.containsKey('1001'), isTrue);
      expect(exported.readingStats!.days.containsKey('local_123_abc'), isFalse);
      expect(exported.textReplacements!.rules.length, 1);
      expect(exported.themes!.packages.length, 1);
      final encodedStr = utf8.decode(exported.encode());
      expect(encodedStr.contains('/data/user/0/'), isFalse);
      expect(encodedStr.contains('/sdcard/private.jpg'), isFalse);
      expect(encodedStr.contains('sk-never-export'), isFalse);
      expect(encodedStr.contains('com.example.tts'), isFalse);
      expect(exported.settings!.values['reader_font_size'], 22.0);
      expect(exported.settings!.values['system_tts_rate'], 1.5);

      // Now wipe local device to simulate a fresh device with a pre-existing book.
      await ShelfStore.instance.replaceAllForRollback([
        ShelfRecord(item: _item('2002', '本机原书'), addedAt: DateTime(2026, 4, 1)),
      ]);
      await LibraryStore.instance.replaceAllForRollback(
        history: const [],
        watched: const {},
        readTimeDays: const {
          '1001': {'2026-5-1': 120},
        },
        readTimeKinds: const {'1001': 'book'},
      );
      await ShelfGroupStore.instance.replaceOrganizationForRollback(const {});
      await ReaderBookmarkStore.instance.replaceAllForRollback(const []);
      await ReaderUnderlineStore.instance.replaceAllForRollback(
        paragraphs: const [],
        selections: const [],
      );
      await TextReplacementStore.instance.replaceForRollback(
        const TextReplacementsBackup(enabled: false, rules: []),
      );
      await sp.remove('reader_font_size');
      await sp.remove('system_tts_rate');
      await sp.remove(themeModeKey);
      await sp.remove(AppThemeStyleStore.libraryKey);

      // Restore exported backup -> auto-snapshot created BEFORE restore!
      final decoded = LibraryBackup.decode(exported.encode());
      final result = await service.restore(decoded);
      expect(result.shelf, 1);
      expect(result.groups, 1);
      expect(service.lastStatsRestore, 1);
      expect(service.lastReplacementsRestore, 1);
      expect(service.lastReadingMarksRestore, (bookmarks: 1, underlines: 1));
      expect(service.lastAutoSnapshot, isNotNull);

      // Stats merged via max(120, 360) == 360.
      expect(
        LibraryStore.instance.readTimeSnapshot()['1001']?['2026-5-1'],
        360,
      );
      expect(TextReplacementStore.instance.snapshot.rules.length, 1);
      expect(sp.getDouble('reader_font_size'), 22.0);
      expect(themeModeNotifier.value, ThemeMode.dark);
      expect(AppThemeStyleStore.instance.themes.length, 1);

      // Roll back to automatic pre-restore snapshot -> restores exact pre-restore state!
      await snapshotStore.rollback(service.lastAutoSnapshot!.id);
      expect(ShelfStore.instance.records().map((r) => r.item.id), ['2002']);
      expect(
        LibraryStore.instance.readTimeSnapshot()['1001']?['2026-5-1'],
        120,
      );
      expect(TextReplacementStore.instance.snapshot.rules, isEmpty);
      expect(sp.getDouble('reader_font_size'), isNull);
    },
  );

  test(
    'WebDavSyncDocument.merge & SyncSnapshot preserve all 6 domains and canonical round-trip without dropping readingMarks',
    () {
      final docA = WebDavSyncDocument(
        LibraryBackup.capture(
          shelf: [ShelfRecord(item: _item('1', '书A'), addedAt: DateTime(2026))],
          history: const [],
          watched: const {},
          groups: const {
            'version': 1,
            'groups': {
              'ga-1': {'name': '分组A', 'at': 10, 'deleted': false},
            },
            'assignments': {
              'book:1': {'group': 'ga-1', 'at': 10},
            },
          },
          readingMarks: ReaderMarksBackup(
            bookmarks: const [
              ReaderBookmark(
                bookId: '1',
                chapterId: 'c1',
                title: '第一章',
                text: 'A书签',
                sourceOffset: 5,
                createdAt: 100,
              ),
            ],
            paragraphs: const [],
            selections: const [],
          ),
          readingStats: ReadingStatsBackup.capture(
            days: const {
              '1': {'2026-5-2': 200},
            },
            kinds: const {'1': 'book'},
          ),
          textReplacements: TextReplacementsBackup(
            enabled: true,
            rules: [
              TextReplacementRule(
                id: 'trA',
                pattern: '旧词',
                replacement: '新词',
                isRegex: false,
                enabled: true,
              ),
            ],
          ),
          themes: ThemeBackup(
            themeMode: 'dark',
            packages: [_themeWithLocalPaths('tA', '主题A').toJson()],
          ),
          settings: const PortableSettingsBackup(
            values: {'reader_font_size': 20.0},
          ),
        ),
      );
      final docB = WebDavSyncDocument(
        LibraryBackup.capture(
          shelf: [ShelfRecord(item: _item('2', '书B'), addedAt: DateTime(2026))],
          history: const [],
          watched: const {},
          groups: const {
            'version': 1,
            'groups': {
              'gb-1': {'name': '分组B', 'at': 20, 'deleted': false},
            },
            'assignments': {
              'book:2': {'group': 'gb-1', 'at': 20},
            },
          },
          readingMarks: ReaderMarksBackup(
            bookmarks: const [
              ReaderBookmark(
                bookId: '2',
                chapterId: 'c2',
                title: '第二章',
                text: 'B书签',
                sourceOffset: 9,
                createdAt: 200,
              ),
            ],
            paragraphs: const [],
            selections: const [],
          ),
          readingStats: ReadingStatsBackup.capture(
            days: const {
              '1': {'2026-5-2': 500},
            },
            kinds: const {'1': 'book'},
          ),
          textReplacements: TextReplacementsBackup(
            enabled: true,
            rules: [
              TextReplacementRule(
                id: 'trB',
                pattern: '二旧',
                replacement: '二新',
                isRegex: false,
                enabled: true,
              ),
            ],
          ),
          settings: const PortableSettingsBackup(
            values: {'system_tts_rate': 1.8},
          ),
        ),
      );

      final merged = docA.merge(docB);
      expect(merged.backup.readingMarks!.bookmarks.length, 2);
      expect(merged.backup.readingStats!.days['1']?['2026-5-2'], 500);
      expect(
        (merged.backup.groups['groups'] as Map).keys,
        containsAll(['ga-1', 'gb-1']),
      );
      expect(merged.backup.textReplacements!.rules.length, 2);
      expect(merged.backup.themes!.packages.length, 1);
      expect(merged.backup.settings!.values['reader_font_size'], 20.0);
      expect(merged.backup.settings!.values['system_tts_rate'], 1.8);

      // SyncSnapshot canonical round-trip invariant!
      final snap = SyncSnapshot.fromBackup(merged.backup);
      final roundTrip = SyncSnapshot.fromBackup(snap.toBackup());
      expect(syncJson(roundTrip.values), syncJson(snap.values));
    },
  );

  test(
    'BackupSnapshotStore enforces SHA-256 verification and max-10 retention',
    () async {
      final store = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
        maxSnapshots: 3,
      );
      await ShelfStore.instance.add(_item('77', '保留书'));
      final ids = <String>[];
      for (var i = 0; i < 4; i++) {
        final meta = await store.capture(reason: '检查点 $i');
        ids.add(meta.id);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final list = await store.list();
      expect(list.length, 3);
      expect(list.any((m) => m.id == ids.first), isFalse);

      // Tamper with snapshot file -> rollback must reject via SHA-256!
      final target = File(
        '${tempDir.path}${Platform.pathSeparator}backup_snapshots'
        '${Platform.pathSeparator}${list.first.id}.json.gz',
      );
      await target.writeAsBytes([1, 2, 3, 4], flush: true);
      await expectLater(
        store.rollback(list.first.id),
        throwsA(isA<FormatException>()),
      );
    },
  );

  testWidgets(
    'BackupSnapshotsPage creates manual snapshot and rolls back on tap',
    (tester) async {
      final store = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
      );
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('55', '初始书'));
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: BackupSnapshotsPage(store: store),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find
            .byKey(const Key('snapshot-create-now'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }

      await tester.runAsync(
        () => tester.tap(find.byKey(const Key('snapshot-create-now'))),
      );
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.text('手动创建的恢复点快照').evaluate().isNotEmpty &&
            find.text('立即创建恢复点快照').evaluate().isNotEmpty) {
          break;
        }
      }

      final created = await tester.runAsync(() => store.list());
      expect(created, hasLength(1));
      expect(find.text('手动创建的恢复点快照'), findsOneWidget);

      // Mutate shelf, then roll back through UI!
      await tester.runAsync(() async {
        await ShelfStore.instance.add(_item('88', '误导入的书'));
      });
      expect(ShelfStore.instance.records().length, 2);

      await tester.tap(
        find.byKey(Key('snapshot-rollback-${created!.first.id}')),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => tester.tap(find.byKey(const Key('snapshot-rollback-confirm'))),
      );
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (ShelfStore.instance.records().length == 1) break;
      }

      expect(ShelfStore.instance.records().map((r) => r.item.id), ['55']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  test(
    'backup restore and snapshot rollback preserve P1-1 (>50 legado rules), P1-3 (pinned/edited shelf), and P1-5 (portable TTS prefs)',
    () async {
      // Seed P1-3 pinned & edited shelf record.
      final pinnedItem = _item('901', '置顶改名书');
      await ShelfStore.instance.add(pinnedItem);
      await ShelfStore.instance.updateRecord(
        ShelfRecord(
          item: pinnedItem,
          addedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          pinnedAt: 1700000500000,
          note: '精校备注',
          editedFields: const {'title', 'author'},
        ),
      );

      // Seed P1-1: 60 rules (>50) with full Legado fields.
      final sixtyRules = [
        for (var i = 0; i < 60; i++)
          TextReplacementRule(
            id: 'legado_rule_$i',
            name: '规则$i',
            group: i.isEven ? '净化' : '朗读',
            pattern: '旧词$i',
            replacement: '新词$i',
            isRegex: false,
            enabled: true,
            order: i,
            scope: '置顶改名书',
            excludeScope: '排除书',
            scopeTitle: i == 0,
            scopeContent: true,
            scopeTts: i.isOdd,
            crossParagraph: i == 1,
          ),
      ];
      await TextReplacementStore.instance.save(
        enabled: true,
        rules: sixtyRules,
      );

      // Seed P1-5 TTS prefs (portable rate/pitch + device-specific voice).
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble('system_tts_rate', 1.6);
      await sp.setDouble('system_tts_pitch', 1.25);
      await sp.setString('system_tts_voice', 'zh-CN-local-voice');

      final snapshots = BackupSnapshotStore(
        supportDirectoryProvider: () async => tempDir,
      );
      final service = LibraryBackupService(snapshotStore: snapshots);

      // Capture full portable backup (should include all 60 rules, pinned record, portable TTS rate/pitch, NOT voice).
      final exported = await service.capture(
        includeAi: false,
        includeReadingMarks: true,
        includeStats: true,
        includeReplacements: true,
        includeThemes: true,
        includeSettings: true,
      );
      final decoded = LibraryBackup.decode(exported.encode());
      expect(decoded.shelf, hasLength(1));
      expect(decoded.shelf.first.pinnedAt, 1700000500000);
      expect(decoded.shelf.first.note, '精校备注');
      expect(decoded.shelf.first.editedFields, {'title', 'author'});
      expect(decoded.textReplacements?.rules, hasLength(60));
      expect(decoded.textReplacements?.rules[0].scopeTitle, isTrue);
      expect(decoded.textReplacements?.rules[1].crossParagraph, isTrue);
      expect(decoded.textReplacements?.rules[1].scopeTts, isTrue);
      expect(decoded.settings?.values['system_tts_rate'], 1.6);
      expect(decoded.settings?.values['system_tts_pitch'], 1.25);
      expect(decoded.settings?.values.containsKey('system_tts_voice'), isFalse);

      // Capture pre-restore snapshot, then restore a different backup (mutating all stores), then roll back.
      final snapBefore = await snapshots.capture(reason: '共存回滚校验');
      await ShelfStore.instance.clear();
      await TextReplacementStore.instance.save(enabled: false, rules: const []);
      await sp.setDouble('system_tts_rate', 0.8);
      await sp.setDouble('system_tts_pitch', 0.7);

      // Restore decoded backup into empty stores: all 60 rules & pinned shelf must merge cleanly without 50-rule truncation.
      await service.restore(decoded, captureSnapshot: false);
      expect(ShelfStore.instance.records().single.pinnedAt, 1700000500000);
      expect(ShelfStore.instance.records().single.note, '精校备注');
      expect(TextReplacementStore.instance.snapshot.rules, hasLength(60));
      expect(
        TextReplacementStore.instance.snapshot.rules.last.id,
        'legado_rule_59',
      );

      // Mutate again, then roll back via snapshot: pinnedAt, note, editedFields, 60 rules, and TTS rate/pitch must all revert!
      await ShelfStore.instance.add(_item('999', '临时书'));
      await ShelfStore.instance.togglePin(pinnedItem);
      await TextReplacementStore.instance.save(enabled: false, rules: const []);
      await sp.setDouble('system_tts_rate', 2.4);

      await snapshots.rollback(snapBefore.id);
      final rolledRecords = ShelfStore.instance.records();
      expect(rolledRecords, hasLength(1));
      expect(rolledRecords.single.item.id, '901');
      expect(rolledRecords.single.pinnedAt, 1700000500000);
      expect(rolledRecords.single.note, '精校备注');
      expect(rolledRecords.single.editedFields, {'title', 'author'});
      expect(TextReplacementStore.instance.snapshot.rules, hasLength(60));
      expect(TextReplacementStore.instance.snapshot.rules[0].group, '净化');
      expect(
        TextReplacementStore.instance.snapshot.rules[1].crossParagraph,
        isTrue,
      );
      expect(sp.getDouble('system_tts_rate'), 1.6);
      expect(sp.getDouble('system_tts_pitch'), 1.25);
      // Device-specific voice remains untouched by portable rollback.
      expect(sp.getString('system_tts_voice'), 'zh-CN-local-voice');
    },
  );
}
