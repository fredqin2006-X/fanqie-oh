import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/reader_marks_backup.dart';
import 'package:fqapp/pages/library_backup_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/ai_reading/ai_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';

/// 备份页的分组文案：预览计数、恢复完成文案、帮助文案与分组不可用提示。
///
/// 页面本身由另一个工作流改外观；这里只钉住分组相关的逻辑与文案。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final library = LibraryStore.instance;
  final shelf = ShelfStore.instance;
  final groups = ShelfGroupStore.instance;
  final bookmarks = ReaderBookmarkStore.instance;
  final underlines = ReaderUnderlineStore.instance;
  const channel = MethodChannel('fqapp/library_backup');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('fqapp-backup-page-');
    Hive.init(directory.path);
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
    await library.init();
    await shelf.init();
    await groups.init();
  });

  tearDown(() async {
    await groups.whenIdle();
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // Temp directory cleanup is noise.
    }
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const LibraryBackupPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  void mockChannel(WidgetTester tester, {Uint8List? open, bool saved = true}) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'openBackup':
          return open;
        case 'saveBackup':
          return saved;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  /// Taps a row whose handler performs real Hive/isolate work, then pumps until
  /// [expected] appears. Widget tests run in a fake-async zone, so the real
  /// work has to happen inside `runAsync`.
  Future<void> tapAndWait(
    WidgetTester tester,
    Finder target,
    Finder expected,
  ) async {
    await tester.runAsync(() async {
      await tester.tap(target);
    });
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (expected.evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();
  }

  testWidgets('preview shows the group and assignment counts', (tester) async {
    mockChannel(tester, open: _groupedBackupBytes());
    await pumpPage(tester);

    await tapAndWait(tester, find.text('从备份文件恢复'), find.text('分组'));

    expect(find.text('分组'), findsOneWidget);
    expect(find.text('归属'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.textContaining('只补充缺失的收藏、进度与分组'), findsOneWidget);
    expect(find.textContaining('预计新增'), findsNothing);
  });

  testWidgets('preview counts only new reading marks without writing them', (
    tester,
  ) async {
    const savedBookmark = ReaderBookmark(
      bookId: 'book',
      chapterId: 'chapter',
      title: '本机书签',
      text: '本机片段',
      sourceOffset: 4,
      createdAt: 1,
    );
    const savedSelection = ReaderRangeUnderline(
      bookId: 'book',
      chapterId: 'chapter',
      start: 2,
      end: 5,
      text: '原有选区',
      createdAt: 1,
    );
    await tester.runAsync(() async {
      await bookmarks.add(savedBookmark);
      await underlines.addRange(savedSelection);
    });
    final backup = LibraryBackup.capture(
      shelf: [],
      history: [],
      watched: {},
      readingMarks: ReaderMarksBackup(
        bookmarks: const [
          savedBookmark,
          ReaderBookmark(
            bookId: 'book',
            chapterId: 'chapter',
            title: '备份中的另一处书签',
            text: '新书签',
            sourceOffset: 13,
            createdAt: 2,
          ),
        ],
        paragraphs: const [
          ReaderUnderline(
            bookId: 'book',
            chapterId: 'chapter',
            blockIndex: 1,
            text: '新段落',
            createdAt: 2,
          ),
        ],
        selections: const [
          savedSelection,
          ReaderRangeUnderline(
            bookId: 'book',
            chapterId: 'chapter',
            start: 9,
            end: 13,
            text: '新选区',
            createdAt: 2,
          ),
        ],
      ),
    );
    mockChannel(tester, open: backup.encode());
    await pumpPage(tester);
    final openBackup = find.text('从备份文件恢复');
    final estimate = find.textContaining('预计新增 1 个书签、2 条划线');
    await tapAndWait(tester, openBackup, estimate);
    expect(estimate, findsOneWidget);
    await tester.runAsync(() async {
      expect(await bookmarks.backupSnapshot(), hasLength(1));
      final snapshot = await underlines.backupSnapshot();
      expect(snapshot.paragraphs, isEmpty);
      expect(snapshot.selections, hasLength(1));
    });

    final completed = find.textContaining('恢复完成：');
    await tapAndWait(tester, find.text('确认恢复到本机'), completed);
    expect(find.textContaining('新增 1 个书签、2 条划线。'), findsOneWidget);

    await tester.ensureVisible(openBackup);
    final noNewMarks = find.textContaining('预计新增 0 个书签、0 条划线');
    await tapAndWait(tester, openBackup, noNewMarks);
    expect(noNewMarks, findsOneWidget);
  });

  testWidgets('restore completion message includes group counts', (
    tester,
  ) async {
    mockChannel(tester, open: _groupedBackupBytes());
    await pumpPage(tester);

    await tapAndWait(tester, find.text('从备份文件恢复'), find.text('分组'));
    await tapAndWait(tester, find.text('确认恢复到本机'), find.textContaining('个分组（'));

    expect(find.textContaining('2 个分组（3 条分类归属）'), findsOneWidget);
  });

  testWidgets('help copy mentions shelf groups', (tester) async {
    mockChannel(tester);
    await pumpPage(tester);

    // The help card sits below the fold; the list builds lazily.
    await tester.scrollUntilVisible(
      find.text('备份包含哪些内容？'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('备份包含哪些内容？'));
    await tester.pumpAndSettle();

    expect(find.textContaining('书架分组'), findsOneWidget);
  });

  testWidgets('per-book export explains unavailable AI storage', (
    tester,
  ) async {
    await tester.runAsync(() async {
      // Missing secure keys no longer disable plaintext AI storage. Block the
      // actual box file to retain coverage of the unavailable-storage state.
      await Directory(
        '${directory.path}/${AiStore.formalBoxName}.hive',
      ).create();
      await AiStore.instance.init();
    });
    expect(AiStore.instance.isAvailable, isFalse);
    await pumpPage(tester);
    await tester.ensureVisible(find.text('按书导出 AI 资产'));
    await tester.tap(find.text('按书导出 AI 资产'));
    await tester.pumpAndSettle();

    expect(find.textContaining(AiStore.instance.status!), findsOneWidget);
    expect(find.text('本机还没有可导出的 AI 资产'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export warns when the group store is unavailable', (
    tester,
  ) async {
    mockChannel(tester);
    await tester.runAsync(
      () => Hive.box<dynamic>(ShelfGroupStore.boxName).close(),
    );
    expect(groups.isReady, isFalse);
    await pumpPage(tester);

    await tapAndWait(
      tester,
      find.text('导出备份'),
      find.textContaining('本次备份不含书架分组'),
    );

    expect(find.textContaining('本次备份不含书架分组'), findsOneWidget);
  });
}

/// 2 个分组、3 条归属、1 条收藏、1 条进度。
Uint8List _groupedBackupBytes() {
  final backup = LibraryBackup.capture(
    shelf: [
      ShelfRecord(
        item: MediaItem(
          id: '1',
          title: '作品',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'book',
        ),
        addedAt: DateTime(2020),
      ),
    ],
    history: [
      {'id': '1', 'kind': 'book'},
    ],
    watched: {},
    groups: {
      'version': 1,
      'groups': {
        'g1-a': {'name': '想读', 'at': 1, 'deleted': false},
        'g2-b': {'name': '在读', 'at': 2, 'deleted': false},
      },
      'assignments': {
        'book:1': {'group': 'g1-a', 'at': 1},
        'book:2': {'group': 'g1-a', 'at': 2},
        'book:3': {'group': 'g2-b', 'at': 3},
      },
    },
  );
  return backup.encode();
}
