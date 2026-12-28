import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/pages/ai_reading/settings/ai_book_proofread_page.dart';
import 'package:fqapp/pages/ai_reading/settings/ai_book_settings_page.dart';
import 'package:fqapp/services/ai_reading/ai_book_proofread.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_floating_routes.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_chapter_order.dart';
import 'package:fqapp/services/reader_history.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/detail/detail_states.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

Finder _key(String key) => find.byKey(Key(key));

Future<void> _tap(WidgetTester tester, String key) async {
  final button = _key(key);
  if (button.hitTestable().evaluate().isEmpty) {
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
  }
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _toggleShelf(WidgetTester tester, String message) async {
  final button = _key('detail_shelf_button');
  expect(button.hitTestable(), findsOneWidget);
  await tester.tap(button);
  // Hive updates the in-memory shelf before its write completes. Wait for
  // the completion message before advancing the SnackBar's own timer.
  final notice = find.widgetWithText(SnackBar, message);
  for (var i = 0; i < 100 && notice.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(notice, findsOneWidget);
  await tester.pumpAndSettle();
  await tester.pump(tester.widget<SnackBar>(notice).duration);
  await tester.pumpAndSettle();
  expect(notice, findsNothing);
}

Map<String, dynamic> _toc(int size) => {
  'data': {
    'path': 'h5',
    'chapters': [
      for (var i = 0; i < size; i++)
        {'chapterId': 'c$i', 'title': '章节 ${i + 1}'},
    ],
  },
};

ShuqiDetailPage _page({
  int size = 3,
  int? resume,
  String intro = '书旗简介',
  MemoryChapterCache? cache,
  Future<Map<String, dynamic>> Function(String)? toc,
  ChapterTextLoader? loader,
}) => ShuqiDetailPage(
  bookId: '42',
  bookLoader: (_) async => {
    'data': {'bookId': '42', 'name': '测试书', 'author': '笔名', 'intro': intro},
  },
  tocLoader: toc ?? (_) async => _toc(size),
  chapterLoader: loader ?? (chapter) async => '这是书旗正文 ${chapter.itemId}。',
  chapterCache: cache ?? MemoryChapterCache(),
  searchLoader: (name) async => {
    'data': [
      {'bookId': '55', 'name': '匹配的书', 'author': name},
      {'bookId': '68', 'name': '不匹配的书', 'author': '其他'},
    ],
  },
  readerStore: MemoryReaderStore(
    entry: resume == null
        ? null
        : {
            'id': 'shuqi:42',
            'source': 'shuqi',
            'kind': 'book',
            'contentId': '42',
            'chapterId': 'c$resume',
            'episode': resume,
            'progress': (resume + .5) / size,
          },
  ),
);

Future<AppThemeStyleStore> _mount(
  WidgetTester tester,
  Widget page, {
  AppThemeStyle style = AppThemeStyle.classic,
  double width = 412,
}) async {
  final store = AppThemeStyleStore();
  addTearDown(store.dispose);
  await store.select(style);
  await tester.binding.setSurfaceSize(Size(width, 890));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    AppUiHost(store: store, home: page, brightness: Brightness.dark),
  );
  await tester.pumpAndSettle();
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  tearDownAll(disposeReaderPortTestConfiguration);
  setUp(() async {
    setSingleChapterPrefs({});
    dir = await Directory.systemTemp.createTemp('shuqi-actions-');
    Hive.init(dir.path);
    await ShelfStore.instance.init();
  });
  tearDown(() async {
    WholeBookDownload.resetForTest();
    await Hive.close();

    try {
      if (dir.existsSync()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上后台写盘可能还占着文件；残留在系统临时目录里无妨。
      if (!Platform.isWindows) rethrow;
    }
  });
  for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
    testWidgets(
      '$style shelf works without a directory and stays source scoped',
      (tester) async {
        await prepareReaderPortTestConfiguration(tester);
        final store = await _mount(
          tester,
          _page(toc: (_) async => throw StateError('offline')),
          style: style,
        );
        await _toggleShelf(tester, '已加入书架');
        expect(
          ShelfStore.instance.contains('book', '42', source: 'shuqi'),
          isTrue,
        );
        expect(ShelfStore.instance.contains('book', '42'), isFalse);
        await store.select(
          style == AppThemeStyle.classic
              ? AppThemeStyle.archive
              : AppThemeStyle.classic,
        );
        await tester.pumpAndSettle();
        if (style == AppThemeStyle.classic) {
          expect(find.text('已加书架'), findsOneWidget);
        } else {
          expect(
            tester
                .widget<DetailShelfPill>(find.byType(DetailShelfPill))
                .inShelf,
            isTrue,
          );
        }
        await _toggleShelf(tester, '已移出书架');
        expect(
          ShelfStore.instance.contains('book', '42', source: 'shuqi'),
          isFalse,
        );
      },
    );
    testWidgets('$style reverse, locate a deep chapter, keep a lazy list', (
      tester,
    ) async {
      await _mount(tester, _page(size: 2635, resume: 1432), style: style);
      expect(find.textContaining('已读 54%'), findsOneWidget);
      expect(_key('shuqi-chapter-1432'), findsNothing);
      await _tap(tester, 'shuqi-order');
      expect(_key('shuqi-chapter-2634'), findsOneWidget);
      await _tap(tester, 'shuqi-locate');
      expect(_key('shuqi-chapter-1432').hitTestable(), findsOneWidget);
      expect(find.text('读到这里'), findsOneWidget);
    });
    testWidgets(
      '$style narrow display, synopsis, id, author name and AI actions',
      (tester) async {
        await prepareReaderPortTestConfiguration(tester);
        await _mount(
          tester,
          _page(intro: '长篇介绍' * 80),
          style: style,
          width: 320,
        );
        await _tap(tester, 'detail_description_toggle');
        expect(find.text('收起'), findsOneWidget);
        expect(
          tester.widget<SelectableText>(_key('detail_id_text')).data,
          '42',
        );
        await _tap(tester, 'shuqi-author');
        expect(find.text('匹配的书'), findsOneWidget);
        expect(find.text('不匹配的书'), findsNothing);
        Navigator.pop(tester.element(find.text('匹配的书')));
        await tester.pumpAndSettle();
        await _tap(tester, 'shuqi-more');
        expect(_key('detail_action_export'), findsOneWidget);
        await _tap(tester, 'detail_action_ai');
        final page = tester.widget<AiBookSettingsPage>(
          find.byType(AiBookSettingsPage),
        );
        expect(page.bookId, 'shuqi:42');
        expect(page.chapters!.first.itemId, 'c0');
        expect(page.shelfItem?.source, 'shuqi');
        expect(page.shelfItem?.id, '42');
        expect(page.shelfItem?.author, '笔名');
      },
    );
  }
  testWidgets(
    'reverse display preserves search ordinal and reader source index',
    (tester) async {
      await prepareReaderPortTestConfiguration(tester);
      await _mount(tester, _page(size: 80));
      await _tap(tester, 'shuqi-order');
      await _tap(tester, 'shuqi-search');
      await tester.enterText(_key('detail_directory_search'), '37');
      await tester.pumpAndSettle();
      await tester.tap(find.text('章节 37').last);
      await pumpReaderAndSettle(tester);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.startIndex, 36);
      expect(reader.chapters[36].itemId, 'c36');
      expect(reader.listenOnOpen, isFalse);
    },
  );
  testWidgets(
    'refresh refetches directory and preserves the saved chapter id',
    (tester) async {
      var requests = 0;
      await _mount(
        tester,
        _page(resume: 1, toc: (_) async => _toc(++requests + 2)),
      );
      await tester.drag(_key('shuqi-detail-scroll'), const Offset(0, 490));
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(find.text('共 4 章'), findsOneWidget);
      expect(find.text('读到这里'), findsOneWidget);
    },
  );
  testWidgets(
    'whole download pins Shuqi bodies and TTS reads the next cached chapter offline',
    (tester) async {
      final cache = MemoryChapterCache();
      final loaded = <String>[];
      await _mount(
        tester,
        _page(
          cache: cache,
          loader: (c) async {
            loaded.add(c.itemId);
            return '离线正文 ${c.itemId}。';
          },
        ),
      );
      await _tap(tester, 'detail_action_下载');
      await tester.tap(find.text('整本下载'));
      await tester.pumpAndSettle();
      expect(loaded, isEmpty);
      await _tap(tester, 'detail_download_confirm_submit');
      final download = WholeBookDownload.taskForBook('shuqi:42')!;
      expect(download.value.isCompleted, isTrue);
      expect(loaded, unorderedEquals(['c0', 'c1', 'c2']));
      expect(cache.pinned['shuqi:42'], {'c0', 'c1', 'c2'});
      expect(cache.content['42'], isNull);
      final tts = SystemTtsBook(
        bookId: download.book.id,
        title: '测试书',
        chapters: download.book.chapters,
        startIndex: 0,
        initialContent: ChapterContent.fromPlainText('开头'),
        cache: cache,
        localOnly: true,
        textLoader: (_) async => throw StateError('should not fetch online'),
      );
      expect((await tts.load(1)).toCacheText(), contains('离线正文 c1'));
    },
  );
  testWidgets(
    'a second whole download reuses all plain Shuqi chapters offline',
    (tester) async {
      final cache = MemoryChapterCache();
      final calls = <String>[];
      var offline = false;
      await _mount(
        tester,
        _page(
          cache: cache,
          loader: (c) async {
            calls.add(c.itemId);
            if (offline) throw StateError('offline');
            return '正文 ${c.itemId}。';
          },
        ),
      );
      Future<ChapterDownloadState> download() async {
        await _tap(tester, 'detail_action_下载');
        await tester.tap(find.text('整本下载'));
        await tester.pumpAndSettle();
        await _tap(tester, 'detail_download_confirm_submit');
        return WholeBookDownload.taskForBook('shuqi:42')!.value;
      }

      final first = await download();
      expect(first.isCompleted, isTrue);
      offline = true;
      final second = await download();
      expect(calls, unorderedEquals(['c0', 'c1', 'c2']));
      expect(first.incompleteImages, 0);
      expect(second.isCompleted, isTrue);
      expect(second.completed, 3);
      expect(second.incompleteImages, 0);
      expect(
        cache.content['shuqi:42']!.values
            .map(ChapterContent.fromCacheText)
            .every((c) => c.illustrationsChecked),
        isTrue,
      );
    },
  );

  testWidgets('structured Shuqi downloads keep paragraph ids and timing', (
    tester,
  ) async {
    final cache = MemoryChapterCache();
    final body = ChapterContent(
      blocks: const [ChapterParagraph('书旗正文。', paraIndex: 7, startMs: 350)],
    ).toCacheText();
    await _mount(
      tester,
      _page(size: 1, cache: cache, loader: (_) async => body),
    );
    await _tap(tester, 'detail_action_下载');
    await tester.tap(find.text('整本下载'));
    await tester.pumpAndSettle();
    await _tap(tester, 'detail_download_confirm_submit');
    final content = ChapterContent.fromCacheText(
      cache.content['shuqi:42']!['c0']!,
    );
    final paragraph = content.blocks.single as ChapterParagraph;
    expect(paragraph.text, '书旗正文。');
    expect(paragraph.paraIndex, 7);
    expect(paragraph.startMs, 350);
  });

  testWidgets(
    'reverse reader progress uses effective index while locate targets the source id',
    (tester) async {
      final order = ReaderChapterOrder.instance;
      await order.setReversed('shuqi:42', true);
      addTearDown(() => order.setReversed('shuqi:42', false));
      final page = _page(size: 100, resume: 99);
      (page.readerStore as MemoryReaderStore).entry!.addAll({
        'episode': 0,
        'progress': 0.0,
        'chapterCount': 100,
      });
      await _mount(tester, page);
      expect(find.textContaining('已读 0%'), findsOneWidget);
      await _tap(tester, 'shuqi-order');
      expect(find.textContaining('已读 0%'), findsOneWidget);
      await _tap(tester, 'shuqi-locate');
      expect(_key('shuqi-chapter-99').hitTestable(), findsOneWidget);
    },
  );

  for (final resume in <int?>[null, 90]) {
    testWidgets(
      'reverse download pins the next 50 in reading order, source index $resume',
      (tester) async {
        final order = ReaderChapterOrder.instance;
        await order.setReversed('shuqi:42', true);
        addTearDown(() => order.setReversed('shuqi:42', false));
        final cache = MemoryChapterCache();
        final page = _page(size: 100, resume: resume, cache: cache);
        if (resume != null) {
          (page.readerStore as MemoryReaderStore).entry!.addAll({
            'episode': 9,
            'progress': .09,
            'chapterCount': 100,
          });
        }
        await _mount(tester, page);
        final source = resume ?? 99;
        await _tap(tester, 'detail_action_下载');
        await tester.tap(find.text('从第 ${source + 1} 章起下载 50 章'));
        await tester.pumpAndSettle();
        expect(cache.pinned['shuqi:42'], {
          for (var i = 0; i < 50; i++) 'c${source - i}',
        });
        expect(cache.catalogs['shuqi:42']!.chapters.first.itemId, 'c0');
        expect(cache.catalogs['shuqi:42']!.chapters.last.itemId, 'c99');
      },
    );
  }

  for (final direct in [true, false]) {
    testWidgets(
      'author result honors discover direct reader preference $direct',
      (tester) async {
        final prefs = BookOpenPreferences.instance;
        addTearDown(prefs.resetForTest);
        await prefs.setDiscoverDirectReader(direct);
        await _mount(tester, _page());
        await _tap(tester, 'shuqi-author');
        await tester.tap(find.text('匹配的书'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        final target = tester.widget<ShuqiDetailPage>(
          find.byType(ShuqiDetailPage),
        );
        expect(target.bookId, '55');
        expect(target.autoOpenReader, direct);
      },
    );
  }

  testWidgets('listen starts system narration once from saved chapter', (
    tester,
  ) async {
    await prepareReaderPortTestConfiguration(tester);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final name in ['system_tts', 'system_tts_events', 'native_player']) {
      final channel = MethodChannel('fqapp/$name');
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (name == 'system_tts') calls.add(call);
        if (call.method == 'initialize') return 4000;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final nav = GlobalKey<NavigatorState>();
    final routes = AudioFloatingRoutes(defaultBottomInset: 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        navigatorObservers: [routes],
        builder: (_, child) => AudioFloatingRouteScope(
          routes: routes,
          child: AudioPlaybackScope(navigatorKey: nav, child: child!),
        ),
        home: _page(resume: 1),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_key('detail_action_听书'));
    for (var i = 0; i < 100 && !calls.any((c) => c.method == 'speak'); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).startIndex, 1);
    expect(calls.where((c) => c.method == 'initialize'), hasLength(1));
    expect(
      calls.where((c) => c.method == 'speak').map((c) => c.arguments).join(),
      contains('章节 2'),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    routes.dispose();
  });
  testWidgets(
    'partial download uses the resume id, retries failures and reuses completed chapters',
    (tester) async {
      var fail = true;
      final calls = <String>[];
      final cache = MemoryChapterCache();
      await _mount(
        tester,
        _page(
          size: 100,
          resume: 12,
          cache: cache,
          loader: (c) async {
            calls.add(c.itemId);
            if (fail && c.itemId == 'c14') throw StateError('offline');
            return '离线正文 ${c.itemId}。';
          },
        ),
        style: AppThemeStyle.archive,
        width: 350,
      );
      await _tap(tester, 'shuqi-order');
      await _tap(tester, 'shuqi-more');
      await _tap(tester, 'detail_action_下载');
      await tester.tap(find.text('从第 13 章起下载 50 章'));
      await tester.pumpAndSettle();
      final task = WholeBookDownload.taskForBook('shuqi:42')!;
      expect(task.value.failed, isTrue);
      expect(cache.pinned['shuqi:42'], {'c12', 'c13'});
      fail = false;
      await WholeBookDownload.retry('shuqi:42');
      await tester.pumpAndSettle();
      expect(task.value.isCompleted, isTrue);
      expect(calls.where((id) => id == 'c12'), hasLength(1));
      expect(cache.pinned['shuqi:42'], {for (var i = 12; i < 62; i++) 'c$i'});
    },
  );
  testWidgets(
    'reader shelf changes are visible after returning to the details',
    (tester) async {
      await prepareReaderPortTestConfiguration(tester);
      await _mount(tester, _page());
      await tester.tap(_key('shuqi-read-button'));
      await pumpReaderAndSettle(tester);
      if (_key('reader-shelf-button').hitTestable().evaluate().isEmpty) {
        await tester.tapAt(tester.getCenter(_key('reader-page-surface')));
        await pumpReaderAndSettle(tester);
      }
      await tester.tap(_key('reader-shelf-button'));
      for (var i = 0; i < 30 && find.text('已加书架').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('已加书架'), findsOneWidget);
      Navigator.pop(tester.element(find.byType(ReaderPage)));
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<DetailShelfPill>(find.byType(DetailShelfPill)).inShelf,
        isTrue,
      );
      expect(find.text('继续阅读'), findsOneWidget);
    },
  );
  for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
    testWidgets(
      '$style large type at 320dp keeps the shelf and current row usable',
      (tester) async {
        final store = AppThemeStyleStore();
        addTearDown(store.dispose);
        await store.select(style);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 780);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.8)),
                child: _page(size: 100, resume: 35),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(_key('detail_shelf_button').hitTestable(), findsOneWidget);
        // The archive header floats over the viewport's leading edge.
        await Scrollable.ensureVisible(
          tester.element(_key('shuqi-locate')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        expect(_key('shuqi-locate').hitTestable(), findsOneWidget);
        await _tap(tester, 'shuqi-locate');
        expect(_key('shuqi-chapter-35').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'AI fallback directory, background proofreader and result reader use Shuqi',
    (tester) async {
      await prepareReaderPortTestConfiguration(tester);
      const cover = 'https://img.example/real.jpg';
      await completeReaderIo(tester, () async {
        await LibraryStore.instance.init();
        await LibraryStore.instance.addHistory({
          'id': 'shuqi:42',
          'kind': 'book',
          'title': '测试书',
          'bookId': 'shuqi:42',
          'source': 'shuqi',
          'contentId': '42',
          'cover': cover,
          'chapterId': 'c0',
          'episode': 0,
        });
      });
      final api = _ShuqiApi();
      final runner = AiBookProofread.shared(
        bookId: 'shuqi:42',
        chapters: const [],
        loader: (_) async => throw StateError('loader was not replaced'),
      );
      addTearDown(AiBookProofread.resetShared);
      await _mount(
        tester,
        AiBookProofreadPage(
          bookId: 'shuqi:42',
          title: '测试书',
          api: api,
          aiReadyOverride: true,
          cache: MemoryChapterCache(),
          priorLoader: (_) async =>
              const AiProofreadPriorHistory(cachedChapterIds: {'c1'}),
        ),
      );
      expect(api.calls, ['toc:42']);
      expect(await runner.loader(runner.chapters[1]), '正文 c1。');
      expect(api.calls, ['toc:42', 'chapter:42:c1']);
      await _tap(tester, 'ai_proofread_entry_c1');
      await tester.tap(_key('ai_proofread_open_reader'));
      await pumpReaderAndSettle(tester);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.localOnly, isTrue);
      expect(reader.bookId, 'shuqi:42');
      expect(reader.chapters[reader.startIndex].itemId, 'c1');
      expect(
        api.calls.where((call) => call == 'chapter:42:c1').length,
        greaterThanOrEqualTo(2),
      );
      Navigator.pop(tester.element(find.byType(ReaderPage)));
      await pumpReaderAndSettle(tester);
      // The final save crosses both the widget clock and Hive's real I/O.
      Map<String, dynamic>? saved;
      await completeReaderIo(tester, () async {
        saved = await ReaderHistory(LibraryStore.instance).load('shuqi:42');
      });
      expect(saved?['chapterId'], 'c1');
      expect(saved?['cover'], cover);
      expect(reader.cover, cover);
    },
  );
}

class _ShuqiApi implements ApiClient {
  final calls = <String>[];
  @override
  Future<Map<String, dynamic>> shuqiToc(String bookId) async {
    calls.add('toc:$bookId');
    return _toc(3);
  }

  @override
  Future<Map<String, dynamic>> shuqiChapter(
    String bookId,
    String chapterId,
  ) async {
    calls.add('chapter:$bookId:$chapterId');
    return {
      'data': {'content': '正文 $chapterId。'},
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected source: ${invocation.memberName}');
}
