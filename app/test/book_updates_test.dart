import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/book_updates.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

final _chapters = [
  Chapter(itemId: '1', title: '第一章', volumeName: ''),
  Chapter(itemId: '2', title: '第二章', volumeName: ''),
  Chapter(itemId: '3', title: '第三章', volumeName: ''),
];
final _book = MediaItem(
  id: 'updated-book',
  title: '连载测试',
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'book',
);

void main() {
  setUp(() => setSingleChapterPrefs({'reader_page_mode': 'scroll'}));

  testWidgets('更新目录按章节 ID 保留当前章节和滚动位置，并保存新目录', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final cache = MemoryChapterCache();
    final history = MemoryReaderStore();
    var chapters = _chapters.take(2).toList();
    late StateSetter update;
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return ReaderPage(
              bookId: _book.id,
              title: _book.title,
              chapters: chapters,
              startIndex: 1,
              readerStore: history,
              chapterCache: cache,
              chapterLoader: (chapter) async =>
                  List.filled(100, '${chapter.title}的测试正文。').join('\n\n'),
            );
          },
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    controller.jumpTo(300);
    await tester.pump();
    update(
      () => chapters = [
        Chapter(itemId: 'preface', title: '序言', volumeName: ''),
        ..._chapters,
      ],
    );
    await pumpReaderAndSettle(tester);
    expect(find.textContaining('第二章的测试正文。'), findsWidgets);
    expect(controller.offset, 300);
    expect(
      (await cache.savedCatalogue(_book.id))!.chapters.map((c) => c.itemId),
      ['preface', '1', '2', '3'],
    );
    await pumpReaderWidget(tester, const SizedBox.shrink());
    await tester.pump();
    expect(history.entry?['chapterId'], '2');
    expect(history.entry?['episode'], 2);
    expect(history.entry?['chapterCount'], 4);
  });

  group('书架更新提示', () {
    late Directory directory;
    setUp(() async {
      // 行级断言用纯列表，避免立体书架把行推到首屏之外。
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'shelfLayout': 'list',
      });
      ShelfViewStore.instance.resetForTest();
      directory = await Directory.systemTemp.createTemp('fqapp-updates-');
      Hive.init(directory.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });
    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    for (final mode in ['list', 'shelf', 'shelfGrid', 'grid']) {
      testWidgets('版式 $mode 显示新增章节，阅读新目录后清除更新提示', (tester) async {
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'shelfLayout': mode,
        });
        ShelfViewStore.instance.resetForTest();
        await tester.runAsync(() async {
          await ShelfStore.instance.add(_book);
          await LibraryStore.instance.addHistory({
            'id': _book.id,
            'kind': 'book',
            'title': _book.title,
            'chapterId': '2',
            'episode': 1,
            'chapterCount': 2,
            'progress': 1.0,
          });
        });
        final cache = MemoryChapterCache();
        await cache.saveBook(
          CachedBook(id: _book.id, title: _book.title, chapters: _chapters),
        );
        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: LibraryPage(
              cacheStore: cache,
              connectivity: () async => (online: false, metered: false),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('更新'), findsWidgets);
        expect(find.text('共2章·已读完'), findsNothing);
        await tester.runAsync(
          () => LibraryStore.instance.addHistory({
            'id': _book.id,
            'kind': 'book',
            'title': _book.title,
            'chapterId': '2',
            'episode': 1,
            'chapterCount': 3,
            'progress': 0.5,
          }),
        );
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('更新'), findsNothing);
        await pumpReaderWidget(tester, const SizedBox.shrink());
      });
    }

    testWidgets('本地缓存发现的新目录先刷新，不等网络探测结束', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(id: _book.id, title: _book.title, chapters: _chapters),
      );
      final probe = Completer<({bool online, bool metered})>();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            // 网络探测挂起：本地扫描已经发现三章，不该陪它一起等。
            connectivity: () => probe.future,
            chapterCountLoader: (_) async => _chapters.length,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(find.text('共2章·已读完'), findsNothing);

      probe.complete((online: false, metered: false));
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
    });

    testWidgets('联网检测新增章节，不等待打开详情页，并在返回前台时重查', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      var count = 2;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => count,
            // 回到前台是否重查由间隔决定；这里验证到期后确实会重查。
            updateCheckInterval: Duration.zero,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('共2章·已读完'), findsOneWidget);
      expect(find.textContaining('更新'), findsNothing);
      count = 3;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(find.text('共2章·已读完'), findsNothing);
    });

    testWidgets('返回前台在最短间隔内不重复检查，下拉刷新强制检查', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      var attempts = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => ++attempts,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(attempts, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(attempts, 1);

      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      final refreshed = refresh.show();
      await pumpReaderAndSettle(tester);
      await refreshed;
      expect(attempts, 2);
    });

    testWidgets('书架点击封面会把后台新目录交给阅读器', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      BookOpenPreferences.instance.resetForTest();
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: _chapters.take(2).toList(),
        ),
      );
      for (final chapter in _chapters) {
        await cache.write(
          bookId: _book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: '${chapter.title}的缓存正文。' * 100,
        );
      }
      final pending = Completer<List<Chapter>>();
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            readerStore: MemoryReaderStore(
              entry: {
                'id': _book.id,
                'kind': 'book',
                'chapterId': '2',
                'episode': 1,
              },
            ),
            connectivity: () async => (online: true, metered: false),
            directoryLoader: (_) => pending.future,
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('shelf-book-book:updated-book')),
      );
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPage>(find.byType(ReaderPage)).chapters,
        hasLength(2),
      );
      pending.complete(_chapters);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPage>(find.byType(ReaderPage)).chapters,
        hasLength(3),
      );
      expect(find.textContaining('第二章的缓存正文'), findsWidgets);
    });

    testWidgets('离线或目录未增加时不误报更新，旧缓存不降低已知总章数', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: [_chapters.first],
        ),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: false, metered: false),
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('更新'), findsNothing);
      expect(find.text('共2章·已读完'), findsOneWidget);
    });

    testWidgets('缺少旧总章数的历史不把已有章节误报为新增', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      await tester.runAsync(
        () => LibraryStore.instance.addHistory({
          'id': _book.id,
          'kind': 'book',
          'title': _book.title,
          'chapterId': '2',
          'episode': 1,
          'progress': 0.5,
        }),
      );
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async => 3,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('更新'), findsNothing);
      expect(find.textContaining('共3章'), findsOneWidget);
    });

    testWidgets('再次检测失败时保留已经发现的更新，不被旧缓存覆盖', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final cache = MemoryChapterCache();
      await cache.saveBook(
        CachedBook(
          id: _book.id,
          title: _book.title,
          chapters: _chapters.take(2).toList(),
        ),
      );
      var attempt = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: cache,
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) async {
              if (++attempt > 1) throw StateError('offline');
              return 3;
            },
            updateCheckInterval: Duration.zero,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
    });

    testWidgets('单本检测失败不妨碍其他书籍更新，也不丢失阅读进度', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          MediaItem(
            id: 'failing',
            title: '检测失败的书',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
        );
      });
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (id) async {
              if (id == 'failing') throw StateError('network unavailable');
              return 3;
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('更新'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-book-book:failing')),
        findsOneWidget,
      );
      expect(LibraryStore.instance.historySnapshot().single['chapterId'], '2');
      expect(tester.takeException(), isNull);
    });

    testWidgets('下拉可重新检查更新，请求返回时已移除的书不会重新加入', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await _seedShelf(tester);
      final pending = Completer<int>();
      var attempt = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            chapterCountLoader: (_) =>
                ++attempt == 1 ? Future.value(2) : pending.future,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      final refresh = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      final completion = refresh.show();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(
        () => ShelfStore.instance.removeKeys([ShelfStore.keyOf(_book)]),
      );
      pending.complete(3);
      await pumpReaderAndSettle(tester);
      await completion;
      expect(find.text(_book.title), findsNothing);
      expect(ShelfStore.instance.records(), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('批量更新探测失败时记日志并自动回退逐本探测，刷新过期封面且保护手动封面', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      });
      AppLog.instance.clear();
      final expiredSecs =
          DateTime.now()
              .toUtc()
              .subtract(const Duration(days: 10))
              .millisecondsSinceEpoch ~/
          1000;
      final freshSecs =
          DateTime.now()
              .toUtc()
              .add(const Duration(days: 60))
              .millisecondsSinceEpoch ~/
          1000;
      final expiredCover =
          'https://p3-reading-sign.fqnovelpic.com/book/updated.heic?x-expires=$expiredSecs&x-signature=old';
      final freshCover =
          'https://p3-reading-sign.fqnovelpic.com/book/updated.heic?x-expires=$freshSecs&x-signature=new';
      const customCover = 'https://user.example/manual-cover.png';

      final refreshedBook = MediaItem(
        id: 'updated-book',
        title: '连载测试',
        cover: expiredCover,
        author: '作者A',
        badge: '',
        ep: '',
        kind: 'book',
      );
      final editedBook = MediaItem(
        id: 'edited-book',
        title: '手动封面书',
        cover: expiredCover,
        author: '作者B',
        badge: '',
        ep: '',
        kind: 'book',
      );
      await tester.runAsync(() async {
        await ShelfStore.instance.add(refreshedBook);
        await ShelfStore.instance.add(editedBook);
        final editedRecord = ShelfStore.instance.recordOf(editedBook)!;
        await ShelfStore.instance.updateRecord(
          editedRecord.copyWith(
            item: MediaItem(
              id: editedBook.id,
              title: editedBook.title,
              cover: customCover,
              author: editedBook.author,
              badge: editedBook.badge,
              ep: editedBook.ep,
              kind: editedBook.kind,
            ),
            editedFields: const {'cover'},
          ),
        );
        await LibraryStore.instance.addHistory({
          'id': refreshedBook.id,
          'kind': 'book',
          'title': refreshedBook.title,
          'chapterId': '2',
          'episode': 1,
          'chapterCount': 2,
          'progress': 1.0,
        });
      });

      var batchCalls = 0;
      final singleIds = <String>[];
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (ids) async {
              batchCalls++;
              throw StateError('parse upstream json: EOF');
            },
            updateSnapshotLoader: (bookId) async {
              singleIds.add(bookId);
              if (bookId == refreshedBook.id) {
                return BookUpdateSnapshot(
                  chapterCount: 5,
                  title: refreshedBook.title,
                  cover: freshCover,
                  author: refreshedBook.author,
                );
              }
              return BookUpdateSnapshot(
                chapterCount: 1,
                title: editedBook.title,
                cover:
                    'https://p3-reading-sign.fqnovelpic.com/book/edited-new.heic?x-expires=$freshSecs',
                author: editedBook.author,
              );
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await pumpReaderAndSettle(tester);

      expect(batchCalls, 1);
      expect(singleIds, containsAll([refreshedBook.id, editedBook.id]));
      expect(find.text('更新'), findsOneWidget);
      expect(
        ShelfStore.instance.recordOf(refreshedBook)!.item.cover,
        freshCover,
      );
      expect(ShelfStore.instance.recordOf(editedBook)!.item.cover, customCover);
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('回退逐本探测'),
        ),
        isTrue,
      );
    });

    testWidgets('批量更新探测返回空映射时记日志并自动回退逐本探测', (tester) async {
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      AppLog.instance.clear();
      await _seedShelf(tester);
      var singleCalls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async => const {},
            updateSnapshotLoader: (id) async {
              singleCalls++;
              return const BookUpdateSnapshot(chapterCount: 4);
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      expect(singleCalls, 1);
      expect(find.text('更新'), findsOneWidget);
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('返回空结果'),
        ),
        isTrue,
      );
    });

    testWidgets('逐本回退单本失败时记日志且不阻塞同批其余书籍更新，多批时短路不再重复调批量接口', (tester) async {
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      });
      AppLog.instance.clear();
      await tester.runAsync(() async {
        // Seed 101 books first so total > 100 spans 2 batch chunks and `_book`
        // (added last) appears at the top of the shelf viewport.
        for (var i = 0; i < 101; i++) {
          await ShelfStore.instance.add(
            MediaItem(
              id: 'bulk-$i',
              title: '批量书 $i',
              cover: 'https://example.com/bulk-$i.jpg',
              author: '作者',
              badge: '',
              ep: '',
              kind: 'book',
            ),
          );
        }
      });
      await _seedShelf(tester);

      var batchCalls = 0;
      var singleCalls = 0;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: LibraryPage(
            cacheStore: MemoryChapterCache(),
            connectivity: () async => (online: true, metered: false),
            updateBatchLoader: (_) async {
              batchCalls++;
              throw StateError('500 upstream EOF');
            },
            updateSnapshotLoader: (id) async {
              singleCalls++;
              if (id == 'bulk-0') throw StateError('single timeout');
              if (id == _book.id) {
                return const BookUpdateSnapshot(chapterCount: 6);
              }
              return const BookUpdateSnapshot(chapterCount: 1);
            },
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      // Advance past the per-64-book local scan yield timer (`Future.delayed(Duration.zero)`).
      for (var i = 0; i < 4; i++) {
        await tester.pump(Duration.zero);
        await pumpReaderAndSettle(tester);
      }

      // Only the first chunk tries batch; the second chunk short-circuits directly.
      expect(batchCalls, 1);
      expect(singleCalls, 102);
      expect(find.text('更新'), findsOneWidget);
      expect(
        AppLog.instance.entries.any(
          (e) =>
              e.level == LogLevel.warn &&
              e.tag == 'shelf' &&
              e.message.contains('单本更新探测失败: bulk-0'),
        ),
        isTrue,
      );
    });
  });
}

Future<void> _seedShelf(WidgetTester tester) => tester.runAsync(() async {
  await ShelfStore.instance.add(_book);
  await LibraryStore.instance.addHistory({
    'id': _book.id,
    'kind': 'book',
    'title': _book.title,
    'chapterId': '2',
    'episode': 1,
    'chapterCount': 2,
    'progress': 1.0,
  });
});
