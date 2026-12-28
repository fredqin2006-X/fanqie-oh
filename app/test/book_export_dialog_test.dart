import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/export_directory_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/txt_text_pipeline.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/book_export_dialog.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/flutter_test_compat.dart';

class _EmptyMediaLibrary extends CachedLibrary {
  @override
  Future<CachedLibrarySnapshot> load() async => const CachedLibrarySnapshot([]);
}

class _TestTxtSink implements TxtSink, ByteTxtSink {
  _TestTxtSink(this.directory, {this.cancel = false});
  final bool cancel;

  final String directory;
  String? savedFileName;
  Uint8List? savedBytes;

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) => saveBytes(
    fileName: fileName,
    bytes: Uint8List.fromList(utf8.encode(text)),
  );

  @override
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (cancel) throw const ExportWriteException('已取消保存', true);
    savedFileName = fileName;
    savedBytes = bytes;
    return ExportTarget(
      path: '$directory/$fileName',
      uri: 'content://export/$fileName',
      isPublic: true,
    );
  }
}

class _TestEpubSink implements EpubSink {
  _TestEpubSink(this.directory);

  final String directory;
  String? savedFileName;
  Uint8List? savedBytes;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    savedFileName = fileName;
    savedBytes = bytes;
    return ExportTarget(
      path: '$directory/$fileName',
      uri: 'content://export/$fileName',
      isPublic: true,
    );
  }
}

class _InMemoryChapterCache implements ChapterCache {
  @override
  int get chapterCapacity => 1000;

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async => const {};

  @override
  Future<CachedBook?> cachedBook(String bookId) async => null;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async => null;

  @override
  Future<void> saveBook(CachedBook book) async {}

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async => null;

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const downloadsChannel = MethodChannel('fqapp/downloads');
  final sampleBook = MediaItem(
    id: 'book-export-1',
    title: '剑来测试版',
    cover: '',
    author: '烽火测试',
    badge: '',
    ep: '',
    kind: 'book',
  );
  final sampleChapters = [
    Chapter(itemId: 'c1', title: '第一章 惊蛰', volumeName: ''),
    Chapter(itemId: 'c2', title: '第二章 远游', volumeName: ''),
    Chapter(itemId: 'c3', title: '第三章 破阵', volumeName: ''),
    Chapter(itemId: 'c4', title: '第四章 归山', volumeName: ''),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ExportDirectoryPreferences.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(downloadsChannel, (call) async {
          switch (call.method) {
            case 'getDefaultExportDirectory':
              return '/storage/emulated/0/Download';
            case 'pickExportDirectory':
              return {
                'uri': 'content://tree/MyNovels',
                'displayPath': '/storage/emulated/0/Documents/MyNovels',
              };
            case 'releaseExportDirectory':
              return true;
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(downloadsChannel, null);
    ExportDirectoryPreferences.instance.resetForTest();
  });

  Future<void> startBatch(
    WidgetTester tester,
    List<BatchExportBook> books,
    BookExportFlowHooks hooks, {
    bool epub = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBatchBookExportFlow(
                context,
                books: books,
                preferCached: true,
                hooks: hooks,
              ),
              child: const Text('批量导出'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('批量导出'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('export_range_custom')), findsNothing);
    if (epub) {
      await tester.tap(find.byKey(const Key('export_format_epub')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const Key('export_start_button')));
    await tester.pumpAndSettle();
  }

  for (final epub in [false, true]) {
    testWidgets('${epub ? 'EPUB' : 'TXT'} 批量仅导出缓存，跳过失败目录并为同名书分配独立文件', (
      tester,
    ) async {
      final reads = <String>[];
      final sinks = <_TestTxtSink>[];
      final epubSinks = <_TestEpubSink>[];
      await startBatch(
        tester,
        [
          for (final id in ['a', 'bad', 'b'])
            (
              title: '同名书',
              hasCache: () async => true,
              loadCatalog: (_) async {
                if (id == 'bad') throw StateError('目录失效');
                return BookExportCatalog(
                  readerId: id,
                  title: '同名书',
                  author: '',
                  cover: '',
                  chapters: sampleChapters,
                  cachedChapterIds: const {'c2'},
                  isLocal: false,
                  offlineFallback: false,
                  chapterLoader: (chapter, _) async {
                    reads.add('$id/${chapter.itemId}');
                    return '<p>这是测试正文。</p>';
                  },
                );
              },
            ),
        ],
        BookExportFlowHooks(
          epubSinkFactory: (_) {
            final sink = _TestEpubSink('/tmp');
            epubSinks.add(sink);
            return sink;
          },
          txtSinkFactory: (_) {
            final sink = _TestTxtSink('/tmp');
            sinks.add(sink);
            return sink;
          },
        ),
        epub: epub,
      );
      expect(reads, ['a/c2', 'b/c2']);
      final names = epub
          ? epubSinks.map((e) => e.savedFileName)
          : sinks.map((e) => e.savedFileName);
      expect(names.toSet().length, 2);
      expect(names, everyElement(endsWith(epub ? '.epub' : '.txt')));
      expect(find.text('成功 2 本 · 失败 1 本'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
    });
  }
  testWidgets('取消系统单本保存只取消当前作品，继续处理后面的书', (tester) async {
    var writes = 0;
    await startBatch(
      tester,
      [
        for (final name in ['甲', '乙'])
          (
            title: name,
            hasCache: () async => true,
            loadCatalog: (_) async => BookExportCatalog(
              readerId: name,
              title: name,
              author: '',
              cover: '',
              chapters: sampleChapters,
              cachedChapterIds: const {'c1'},
              isLocal: false,
              offlineFallback: false,
              chapterLoader: (_, _) async => '测试的小说正文。',
            ),
          ),
      ],
      BookExportFlowHooks(
        txtSinkFactory: (_) => _TestTxtSink('/tmp', cancel: writes++ == 0),
      ),
    );
    expect(writes, 2);
    expect(find.text('成功 1 本 · 失败 0 本 · 已取消 1 本'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
  });

  testWidgets('读取目录时取消批量导出不会启动下一本', (tester) async {
    final pending = Completer<BookExportCatalog>();
    var calls = 0;
    await startBatch(tester, [
      for (final name in ['甲', '乙'])
        (
          title: name,
          hasCache: () async => true,
          loadCatalog: (_) {
            calls++;
            return pending.future;
          },
        ),
    ], const BookExportFlowHooks());
    await tester.tap(find.text('取消批量导出'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('已停止导出'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'config sheet supports format switch, custom range validation, directory change/remember, progress & failed chapters result',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      _TestEpubSink? lastEpubSink;
      ExportTarget? openedTarget;
      BookExportFormat? openedFormat;
      final chapterCompleter = Completer<void>();

      final hooks = BookExportFlowHooks(
        supportsCustomDirectory: true,
        defaultDirectoryLoader: () async => '/storage/emulated/0/Download',
        catalogLoader: () async => BookExportCatalog(
          readerId: sampleBook.id,
          title: sampleBook.title,
          author: sampleBook.author,
          cover: '',
          chapters: sampleChapters,
          cachedChapterIds: const {'c1', 'c2'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (chapter, _) async {
            if (chapter.itemId == 'c3') {
              await chapterCompleter.future;
              throw StateError('源站返回 503');
            }
            return '<p>${chapter.title} 正文内容。</p>';
          },
        ),
        epubSinkFactory: (directory) {
          final dir = directory.uri == 'content://tree/MyNovels'
              ? '/storage/emulated/0/Documents/MyNovels'
              : '/storage/emulated/0/Download';
          return lastEpubSink = _TestEpubSink(dir);
        },
        txtSinkFactory: (_) => _TestTxtSink('/storage/emulated/0/Download'),
        coverLoader: (_) async => null,
        fileOpener: (target, format) async {
          openedTarget = target;
          openedFormat = format;
          return const OpenExportedFileResult(
            status: OpenExportedFileStatus.opened,
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showBookExportFlow(
                    context,
                    item: sampleBook,
                    hooks: hooks,
                  ),
                  child: const Text('打开导出'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开导出'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('book_export_config_sheet')), findsOneWidget);
      expect(find.text('/storage/emulated/0/Download'), findsOneWidget);

      // 1. Switch format to EPUB.
      await tester.tap(find.byKey(const Key('export_format_epub')));
      await tester.pumpAndSettle();

      // 2. Pick custom directory and verify display updates + remembers in preferences.
      await tester.ensureVisible(
        find.byKey(const Key('export_pick_directory')),
      );
      await tester.tap(find.byKey(const Key('export_pick_directory')));
      await tester.pumpAndSettle();
      expect(
        find.text('/storage/emulated/0/Documents/MyNovels'),
        findsOneWidget,
      );
      expect(
        ExportDirectoryPreferences.instance.value.uri,
        'content://tree/MyNovels',
      );

      // 3. Select custom range and verify invalid range error.
      await tester.ensureVisible(find.byKey(const Key('export_range_custom')));
      await tester.tap(find.byKey(const Key('export_range_custom')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('export_range_start')), '4');
      await tester.enterText(find.byKey(const Key('export_range_end')), '2');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export_range_error')), findsOneWidget);

      // Fix range to 2..4 (c2 cached, c3 fails, c4 auto-fetched).
      await tester.enterText(find.byKey(const Key('export_range_start')), '2');
      await tester.enterText(find.byKey(const Key('export_range_end')), '4');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export_range_error')), findsNothing);

      // 4. Start export and observe live progress dialog.
      await tester.ensureVisible(find.byKey(const Key('export_start_button')));
      await tester.tap(find.byKey(const Key('export_start_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byKey(const Key('book_export_progress_dialog')),
        findsOneWidget,
      );

      // Let chapter 3 finish failing and export complete.
      chapterCompleter.complete();
      await tester.pumpAndSettle();

      // 5. Verify result dialog displays full path, failed chapter, and open action.
      expect(
        find.byKey(const Key('book_export_result_dialog')),
        findsOneWidget,
      );
      expect(
        find.text('/storage/emulated/0/Documents/MyNovels/剑来测试版_第2-4章.epub'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('export_failed_chapters')), findsOneWidget);
      expect(find.textContaining('第 3 章'), findsOneWidget);
      expect(find.textContaining('第三章 破阵'), findsOneWidget);
      expect(lastEpubSink?.savedFileName, '剑来测试版_第2-4章.epub');

      await tester.tap(find.byKey(const Key('export_open_file')));
      await tester.pumpAndSettle();
      expect(
        openedTarget?.path,
        '/storage/emulated/0/Documents/MyNovels/剑来测试版_第2-4章.epub',
      );
      expect(openedTarget?.uri, 'content://export/剑来测试版_第2-4章.epub');
      expect(openedFormat, BookExportFormat.epub);
    },
  );

  testWidgets(
    'detail page exposes export entry in classic app bar and download sheet',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final styleStore = AppThemeStyleStore()..value = AppThemeStyle.classic;
      await tester.pumpWidget(
        AppUiScope(
          store: styleStore,
          child: MaterialApp(
            home: DetailPage(
              item: sampleBook,
              chapterCache: _InMemoryChapterCache(),
              detailLoader: (id, {String tab = '小说'}) async => {
                'book_name': sampleBook.title,
                'author': sampleBook.author,
              },
              directoryLoader: (id, {String tab = '小说'}) async => [
                sampleChapters,
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('detail_action_export')), findsOneWidget);

      await tester.tap(find.byKey(const Key('detail_action_下载')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('detail_export_book')), findsOneWidget);
    },
  );

  test('全本刷新连载目录，缓存范围保留本地目录，刷新失败标记离线回退', () async {
    var loads = 0;
    Future<BookExportCatalog> resolve(bool refresh, {bool offline = false}) =>
        BookExportSourceResolver.loadCatalog(
          item: sampleBook,
          initialChapters: sampleChapters.take(2).toList(),
          initialCachedChapterIds: const {'c1'},
          refreshDirectory: refresh,
          directoryLoader: () async {
            loads++;
            if (offline) throw StateError('offline');
            return sampleChapters;
          },
        );
    expect((await resolve(false)).chapters, hasLength(2));
    expect(loads, 0);
    final updated = await resolve(true);
    expect(updated.chapters, hasLength(4));
    expect(updated.offlineFallback, isFalse);
    final offline = await resolve(true, offline: true);
    expect(offline.chapters, hasLength(2));
    expect(offline.offlineFallback, isTrue);
    expect(loads, 2);
  });

  group('bookshelf export entries', () {
    const secureStorage = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    late Directory hiveDir;
    late bool prevUnderlineReady;

    setUp(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            secureStorage,
            (_) => throw PlatformException(code: 'unavailable'),
          );
      SecureKeyProvider.instance.resetForTest();
      prevUnderlineReady = ReaderUnderlineStore.hiveReady;
      ReaderUnderlineStore.hiveReady = false;
      hiveDir = await Directory.systemTemp.createTemp('book-export-shelf-');
      Hive.init(hiveDir.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ShelfStore.instance.clear();
      await ShelfStore.instance.toggle(sampleBook);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorage, null);
      SecureKeyProvider.instance.resetForTest();
      ReaderUnderlineStore.hiveReady = prevUnderlineReady;
      await Hive.close().timeout(
        const Duration(seconds: 5),
        onTimeout: () => const <void>[],
      );
      try {
        await hiveDir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets('书架支持单项媒体和跨类型批量导出', (tester) async {
      await tester.runAsync(() async {
        for (final kind in ['manga', 'video', 'manju', 'audio']) {
          await ShelfStore.instance.add(
            sampleBook.copyWith(id: kind, title: kind, kind: kind),
          );
        }
      });
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: LibraryPage(cachedLibrary: _EmptyMediaLibrary()),
        ),
      );
      await tester.pumpAndSettle();
      final audio = find.byKey(const ValueKey('shelf-grid-audio:audio'));
      await tester.longPress(audio);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-export-action')));
      await tester.pumpAndSettle();
      expect(find.text('导出《audio》'), findsOneWidget);
      expect(find.text('暂无可导出内容'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('export_start_button')))
            .onPressed,
        isNull,
      );
      expect(find.text('音视频文件'), findsOneWidget);
      expect(find.text('TXT'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.longPress(audio);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-select-all')));
      await tester.pumpAndSettle();
      expect(find.text('已选择 5 项'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shelf-export-action')));
      await tester.pumpAndSettle();
      expect(find.text('可导出 1 项 · 将跳过 4 项'), findsOneWidget);
      expect(find.text('开始导出（1 项）'), findsOneWidget);
      expect(find.text('漫画格式'), findsOneWidget);
      expect(find.text('音视频文件'), findsOneWidget);
      expect(find.text('小说格式'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('书架全选后可打开批量导出，取消设置保留选择', (tester) async {
      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          sampleBook.copyWith(id: 'other', title: '第二本'),
        );
      });
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: const LibraryPage(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey('shelf-grid-book:book-export-1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-select-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-export-action')));
      await tester.pumpAndSettle();
      expect(find.text('开始导出（2 本）'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('已选择 2 本'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'bookshelf long-press exposes export button and quick actions support online novels',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final editing = <bool>[];
        final styleStore = AppThemeStyleStore()..value = AppThemeStyle.classic;
        await tester.pumpWidget(
          AppUiScope(
            store: styleStore,
            child: MaterialApp(
              home: LibraryPage(onEditingChanged: editing.add),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final bookTile = find.text('剑来测试版').first;
        expect(bookTile, findsOneWidget);

        await tester.longPress(bookTile);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(editing, [true]);
        expect(find.text('取消全选'), findsOneWidget);
        final actions = [
          for (final action in [
            'pin',
            'edit-info',
            'export',
            'move-category',
            'remove',
          ])
            tester.getRect(find.byKey(Key('shelf-$action-action'))),
        ];
        for (final rect in actions) {
          expect(rect.top, actions.first.top);
          expect(rect.width, closeTo(actions.first.width, .1));
          expect(rect.width, greaterThanOrEqualTo(48));
        }
        await tester.tap(find.byKey(const Key('shelf-edit-done')));
        await tester.pump();
        expect(editing, [true, false]);

        // Unmount LibraryPage before switching widget tree so Hive listeners detach cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // Also verify quick action sheet distinguishes novel and audio exports.
        ShelfQuickAction? chosen;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextButton(
                      onPressed: () async {
                        chosen = await showShelfBookQuickActions(
                          context,
                          item: sampleBook,
                          pinned: false,
                        );
                      },
                      child: const Text('novel-actions'),
                    ),
                    TextButton(
                      onPressed: () async {
                        await showShelfBookQuickActions(
                          context,
                          item: MediaItem(
                            id: 'audio-1',
                            title: '有声书',
                            cover: '',
                            author: '',
                            badge: '',
                            ep: '',
                            kind: 'audio',
                          ),
                          pinned: false,
                        );
                      },
                      child: const Text('audio-actions'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('novel-actions'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shelf-quick-export-epub')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shelf-quick-export-epub')));
        await tester.pumpAndSettle();
        expect(chosen, ShelfQuickAction.exportEpub);

        await tester.tap(find.text('audio-actions'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shelf-quick-export-epub')), findsNothing);
        expect(
          find.byKey(const Key('shelf-quick-export-media')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'cancelling mid-export via export_cancel_button dismisses progress dialog with SnackBar and skips result dialog',
      (tester) async {
        final hungChapter = Completer<String>();
        final catalog = BookExportCatalog(
          readerId: 'cancel-ui',
          title: '中断导出测试',
          author: '作者',
          cover: '',
          chapters: [
            Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
            Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
          ],
          cachedChapterIds: const {},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) => hungChapter.future,
        );

        BookExportResult? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      result = await showBookExportFlow(
                        context,
                        item: sampleBook,
                        hooks: BookExportFlowHooks(
                          catalogLoader: () async => catalog,
                          txtSinkFactory: (_) =>
                              _TestTxtSink('/storage/emulated/0/Download'),
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_start_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byKey(const Key('book_export_progress_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('export_cancel_button')));
        await tester.pumpAndSettle();

        expect(result?.cancelled, isTrue);
        expect(
          find.byKey(const Key('book_export_result_dialog')),
          findsNothing,
        );
        expect(find.textContaining('已取消导出'), findsOneWidget);
        // Complete the abandoned loader so its .timeout() timer settles cleanly.
        hungChapter.complete('');
        await tester.pump();
      },
    );

    testWidgets(
      'TXT advanced toggle selects GBK and export_reset_directory restores default folder',
      (tester) async {
        await ExportDirectoryPreferences.instance.setCustomDirectory(
          uri: 'content://custom/novels',
          displayPath: '/storage/emulated/0/Documents/Novels',
        );
        final catalog = BookExportCatalog(
          readerId: 'gbk-ui',
          title: '高级设置测试',
          author: '作者',
          cover: '',
          chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '')],
          cachedChapterIds: const {'c1'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) async => '中文正文',
        );

        ExportDirectorySelection? usedDir;
        BookExportResult? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      result = await showBookExportFlow(
                        context,
                        item: sampleBook,
                        hooks: BookExportFlowHooks(
                          catalogLoader: () async => catalog,
                          txtSinkFactory: (dir) {
                            usedDir = dir;
                            return _TestTxtSink(
                              dir.displayPath ?? '/storage/emulated/0/Download',
                            );
                          },
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        // Reset custom directory back to default Download.
        expect(find.byKey(const Key('export_reset_directory')), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('export_reset_directory')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_reset_directory')));
        await tester.pumpAndSettle();
        expect(ExportDirectoryPreferences.instance.value.isCustom, isFalse);

        // Expand TXT advanced options and choose GBK.
        await tester.ensureVisible(
          find.byKey(const Key('export_txt_advanced_toggle')),
        );
        await tester.tap(find.byKey(const Key('export_txt_advanced_toggle')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('GBK'));
        await tester.tap(find.text('GBK'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('export_start_button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('book_export_result_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('export_result_close')));
        await tester.pumpAndSettle();

        expect(result?.succeeded, isTrue);
        expect(result?.txtEncoding, TxtEncoding.gbk);
        expect(usedDir?.isCustom, isFalse);
      },
    );

    testWidgets(
      'DetailPage Archive mode shows header export button at wide width and keeps download sheet entry at narrow width',
      (tester) async {
        final styleStore = AppThemeStyleStore()..value = AppThemeStyle.archive;

        // Wide width (>= 420): Archive header exposes detail_action_export directly.
        await tester.binding.setSurfaceSize(const Size(480, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          AppUiScope(
            store: styleStore,
            child: MaterialApp(
              home: DetailPage(
                item: sampleBook,
                chapterCache: _InMemoryChapterCache(),
                detailLoader: (id, {String tab = '小说'}) async => {
                  'book_name': sampleBook.title,
                  'author': sampleBook.author,
                },
                directoryLoader: (id, {String tab = '小说'}) async => [
                  sampleChapters,
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('detail_action_export')), findsOneWidget);

        // Narrow width (< 420): header omits button to prevent overflow,
        // while download sheet retains both confirm-dialog download and export.
        await tester.binding.setSurfaceSize(const Size(360, 800));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('detail_action_export')), findsNothing);

        await tester.tap(find.byKey(const Key('detail_action_下载')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('detail_download_sheet')), findsOneWidget);
        expect(find.byKey(const Key('detail_download_all')), findsOneWidget);
        expect(
          find.byKey(const Key('detail_download_with_illustrations')),
          findsNothing,
        );
        expect(find.byKey(const Key('detail_export_book')), findsOneWidget);

        await tester.tap(find.byKey(const Key('detail_download_all')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('detail_download_confirm_dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('detail_download_confirm_cancel')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('detail_action_下载')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('detail_export_book')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('detail_download_sheet')), findsNothing);
        expect(
          find.byKey(const Key('detail_download_confirm_dialog')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('book_export_config_sheet')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'DetailPage desktop download button opens sheet with both confirm-dialog download and export entry',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.binding.setSurfaceSize(const Size(1366, 768));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final styleStore = AppThemeStyleStore()..value = AppThemeStyle.archive;
        await tester.pumpWidget(
          AppUiScope(
            store: styleStore,
            child: MaterialApp(
              home: DetailPage(
                item: sampleBook,
                chapterCache: _InMemoryChapterCache(),
                detailLoader: (id, {String tab = '小说'}) async => {
                  'book_name': sampleBook.title,
                  'author': sampleBook.author,
                },
                directoryLoader: (id, {String tab = '小说'}) async => [
                  sampleChapters,
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final desktopDownloadButton = find
            .byKey(const Key('detail_download_button_desktop'))
            .first;
        await tester.tap(desktopDownloadButton);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('detail_download_sheet')), findsOneWidget);
        expect(find.byKey(const Key('detail_download_all')), findsOneWidget);
        expect(
          find.byKey(const Key('detail_download_with_illustrations')),
          findsNothing,
        );
        expect(find.byKey(const Key('detail_export_book')), findsOneWidget);

        await tester.tap(find.byKey(const Key('detail_download_all')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('detail_download_confirm_dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('detail_download_confirm_cancel')),
        );
        await tester.pumpAndSettle();

        await tester.tap(desktopDownloadButton);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('detail_export_book')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('book_export_config_sheet')),
          findsOneWidget,
        );
      },
    );
  });
}
