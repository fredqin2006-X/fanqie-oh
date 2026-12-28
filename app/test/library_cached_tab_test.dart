import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/cached_library_page.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/pages/library_cached_view.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/tab_swipe_area.dart';
import 'package:fqapp/widgets/home/home_chip.dart';
import 'package:fqapp/widgets/shelf/shelf_kind_filter.dart';

import 'support/fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const secure = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Directory root;
  late _WidgetChapterCache novels;
  late _WidgetCachedLibrary library;
  late HiveAudioDownloadStore audio;

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secure,
      (_) => throw PlatformException(code: 'unavailable'),
    );
    SecureKeyProvider.instance.resetForTest();
    setSingleChapterPrefs({
      'shelfLayout': 'list',
      'reader_show_swipe_guide': false,
    });
    ShelfViewStore.instance.resetForTest();
    root = await Directory.systemTemp.createTemp('library-cached-tab-');
    Hive.init(root.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    novels = _WidgetChapterCache();
    await novels.books();
    audio = HiveAudioDownloadStore(directoryResolver: () async => root);
    await audio.warmUp();
    library = _WidgetCachedLibrary(novels, audio);
    ReaderUnderlineStore.hiveReady = false;
    ReaderBookmarkStore.hiveReady = false;
    DramaFeaturePreferences.instance.enabled.value = true;
  });

  tearDown(() async {
    await ShelfGroupStore.instance.whenIdle();
    await Hive.close();
    await root.delete(recursive: true);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(secure, null);
    SecureKeyProvider.instance.resetForTest();
    ReaderUnderlineStore.hiveReady = true;
    ReaderBookmarkStore.hiveReady = true;
    DramaFeaturePreferences.instance.enabled.value = true;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
    }
    await pumpReaderAndSettle(
      tester,
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<void> seed() async {
    await novels.saveBook(
      CachedBook(
        id: 'cached',
        title: '离线小说',
        chapters: [
          Chapter(itemId: 'missing', title: '第一章', volumeName: ''),
          Chapter(itemId: 'available', title: '第二章', volumeName: ''),
        ],
      ),
    );
    await novels.write(
      bookId: 'cached',
      chapterId: 'available',
      title: '第二章',
      text: '第二章\n这是一段本地缓存的小说正文。',
      pinned: true,
    );
    library.replace(
      CachedLibrarySnapshot([
        CachedContent(
          item: MediaItem(
            id: 'cached',
            title: '离线小说',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
          chapters: novels.memory.catalogs['cached']!.chapters,
          cachedIds: {'available'},
          bytes: 64,
        ),
      ]),
    );
  }

  Widget app({
    required bool classic,
    VoidCallback? browse,
    NavigatorObserver? observer,
  }) => MaterialApp(
    navigatorObservers: [?observer],
    theme: ThemeData(
      extensions: [
        if (classic)
          const AppStyleTokens.classic()
        else
          const AppStyleTokens.archive(),
      ],
    ),
    home: LibraryPage(
      cacheStore: novels,
      cachedLibrary: library,
      readerStore: MemoryReaderStore(),
      onBrowse: browse,
      chapterCountLoader: (_) async => 2,
    ),
  );

  Finder cachedChip(String kind) => find.descendant(
    of: find.byType(LibraryCachedView),
    matching: find.byKey(Key('library-shelf-kind-$kind')),
  );

  CachedContent entry(String kind, String title, int bytes) => CachedContent(
    item: MediaItem(
      id: kind,
      title: title,
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: kind,
    ),
    chapters: [Chapter(itemId: kind, title: '已缓存章节', volumeName: '')],
    cachedIds: {kind},
    bytes: bytes,
  );

  for (final classic in [false, true]) {
    testWidgets(
      '${classic ? 'classic' : 'archive'} exposes a peer tab, empty-link switch, swipe and browse action',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        var browsed = 0;
        await pumpReaderWidget(
          tester,
          app(classic: classic, browse: () => browsed++),
        );
        await settle(tester);
        expect(find.text('书架'), findsWidgets);
        expect(find.text('浏览历史'), findsOneWidget);
        expect(find.text('收藏'), findsOneWidget);
        expect(find.text('已缓存'), findsOneWidget);
        expect(find.text('查看已缓存'), findsOneWidget);
        expect(find.text('查看离线缓存'), findsNothing);
        await tester.tap(find.byKey(const Key('shelf-cached-books-button')));
        await settle(tester);
        expect(find.byType(LibraryCachedView), findsOneWidget);
        expect(find.text('暂无已缓存内容'), findsOneWidget);
        await tester.tap(cachedChip('video'));
        await pumpReaderAndSettle(tester);
        expect(find.text('暂无已缓存的短剧'), findsOneWidget);
        expect(cachedChip('all'), findsOneWidget);
        await tester.tap(cachedChip('all'));
        await pumpReaderAndSettle(tester);
        await tester.tap(find.byKey(const Key('cached-browse-button')));
        expect(browsed, 1);
        await tester.drag(find.byType(TabSwipeArea), const Offset(300, 0));
        await settle(tester);
        expect(find.text('暂无收藏内容'), findsOneWidget);
        await tester.tap(find.text('浏览历史'));
        await settle(tester);
        expect(find.text('未找到相关内容'), findsOneWidget);
        await tester.ensureVisible(find.text('已缓存'));
        await tester.tap(find.text('已缓存'));
        await settle(tester);
        expect(find.text('暂无已缓存内容'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await pumpReaderWidget(tester, const SizedBox.shrink());
      },
    );

    testWidgets(
      '${classic ? 'classic' : 'archive'} filters groups with inline sizes and resets on tab return',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        const groups = {
          'book': '小说',
          'video': '短剧',
          'manju': '漫剧',
          'audio': '听书',
        };
        library.replace(
          CachedLibrarySnapshot([
            for (final kind in groups.keys) entry(kind, '缓存$kind', 25),
          ]),
        );
        await pumpReaderWidget(tester, app(classic: classic));
        await settle(tester);
        await tester.ensureVisible(find.text('已缓存'));
        await tester.tap(find.text('已缓存'));
        await settle(tester);
        final filter = find.descendant(
          of: find.byType(LibraryCachedView),
          matching: find.byType(ShelfKindFilter),
        );
        final chips = find.descendant(
          of: filter,
          matching: find.byType(HomeChip),
        );
        expect(tester.widgetList<HomeChip>(chips).map((chip) => chip.label), [
          '全部',
          '小说',
          '漫画',
          '短剧',
          '漫剧',
          '听书',
        ]);
        expect(tester.widget<HomeChip>(cachedChip('all')).selected, isTrue);
        for (final group in groups.entries) {
          expect(
            find.byKey(ValueKey('cached-${group.key}:${group.key}:')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(ValueKey('cached-${group.key}:${group.key}:')),
              matching: find.textContaining(' · 25 B'),
            ),
            findsOneWidget,
          );
          expect(find.text(group.value), findsNWidgets(2));
        }
        for (final kind in groups.keys) {
          await tester.tap(cachedChip(kind));
          await pumpReaderAndSettle(tester);
          expect(tester.widget<HomeChip>(cachedChip(kind)).selected, isTrue);
          expect(tester.widget<HomeChip>(cachedChip('all')).selected, isFalse);
          for (final group in groups.entries) {
            expect(
              find.byKey(ValueKey('cached-${group.key}:${group.key}:')),
              group.key == kind ? findsOneWidget : findsNothing,
            );
            expect(
              find.text(group.value),
              group.key == kind ? findsNWidgets(2) : findsOneWidget,
            );
          }
          expect(
            find.descendant(
              of: find.byKey(ValueKey('cached-$kind:$kind:')),
              matching: find.textContaining(' · 25 B'),
            ),
            findsOneWidget,
          );
          expect(find.text('1 项 · 25 B'), findsOneWidget);
        }
        await tester.tap(cachedChip('manga'));
        await pumpReaderAndSettle(tester);
        expect(find.text('暂无已缓存的漫画'), findsOneWidget);
        for (final kind in groups.keys) {
          expect(find.byKey(ValueKey('cached-$kind:$kind:')), findsNothing);
        }
        expect(chips, findsNWidgets(6));
        await tester.tap(cachedChip('all'));
        await pumpReaderAndSettle(tester);
        for (final kind in groups.keys) {
          expect(find.byKey(ValueKey('cached-$kind:$kind:')), findsOneWidget);
        }
        await tester.tap(cachedChip('video'));
        await pumpReaderAndSettle(tester);
        await tester.ensureVisible(find.text('浏览历史'));
        await tester.tap(find.text('浏览历史'));
        await settle(tester);
        await tester.ensureVisible(find.text('已缓存'));
        await tester.tap(find.text('已缓存'));
        await settle(tester);
        expect(tester.widget<HomeChip>(cachedChip('all')).selected, isTrue);
        for (final kind in groups.keys) {
          expect(find.byKey(ValueKey('cached-$kind:$kind:')), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'delete confirmation updates entries and inline sizes; store changes refresh the visible tab',
    (tester) async {
      await tester.runAsync(seed);
      library.replace(
        CachedLibrarySnapshot([
          ...library.snapshot.entries,
          entry('audio', '保留的听书', 36),
        ]),
      );
      await pumpReaderWidget(tester, app(classic: false));
      await settle(tester);
      await tester.tap(find.text('已缓存'));
      await settle(tester);
      await tester.tap(cachedChip('book'));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const ValueKey('cached-book:cached:')), findsOneWidget);
      expect(find.text('已缓存 1 章 · 64 B'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('delete-cached-book:cached:')),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('取消'));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const ValueKey('cached-book:cached:')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('delete-cached-book:cached:')),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('删除').last);
      await settle(tester);
      expect(find.byKey(const ValueKey('cached-book:cached:')), findsNothing);
      expect(find.text('已缓存 1 章 · 64 B'), findsNothing);
      expect(find.text('暂无已缓存的小说'), findsOneWidget);
      expect(tester.widget<HomeChip>(cachedChip('book')).selected, isTrue);
      expect(find.text('保留的听书'), findsNothing);
      await tester.tap(cachedChip('all'));
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const ValueKey('cached-audio:audio:')), findsOneWidget);
      expect(find.text('已缓存 1 章 · 36 B'), findsOneWidget);
      await tester.runAsync(seed);
      await settle(tester);
      expect(find.byKey(const ValueKey('cached-book:cached:')), findsOneWidget);
      expect(find.text('已缓存 1 章 · 64 B'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );

  testWidgets('standalone cache manager reports the combined inventory', (
    tester,
  ) async {
    library.replace(
      CachedLibrarySnapshot([
        entry('book', '离线小说', 64),
        entry('audio', '离线听书', 36),
      ]),
    );
    await pumpReaderWidget(
      tester,
      MaterialApp(home: CachedLibraryPage(library: library)),
    );
    await settle(tester);

    expect(find.text('下载管理'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('library-cached-summary')),
      findsOneWidget,
    );
    expect(find.text('全部缓存 · 2 项 · 100 B'), findsOneWidget);
    expect(find.byKey(const ValueKey('cached-book:book:')), findsOneWidget);
    expect(find.byKey(const ValueKey('cached-audio:audio:')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets(
    'novel entry renders cached text at the first available chapter',
    (tester) async {
      await tester.runAsync(seed);
      await pumpReaderWidget(tester, app(classic: false));
      await settle(tester);
      await tester.tap(find.text('已缓存'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('cached-book:cached:')));
      await settle(tester);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.startIndex, 1);
      expect(reader.bookId, 'cached');
      expect(find.textContaining('这是一段本地缓存的小说正文。'), findsWidgets);
      expect(tester.takeException(), isNull);
      await pumpReaderWidget(tester, const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
    },
  );

  for (final kind in ['video', 'manju']) {
    testWidgets('墨水屏下点击 $kind 缓存不重扫，恢复后打开原播放器和对应集号', (tester) async {
      final observer = _CaptureEntry();
      library.replace(
        CachedLibrarySnapshot([
          CachedContent(
            item: MediaItem(
              id: 'series',
              title: '离线剧集',
              cover: '',
              author: '',
              badge: '',
              ep: '',
              kind: kind,
            ),
            chapters: [
              Chapter(itemId: 'missing', title: '第一集', volumeName: ''),
              Chapter(itemId: 'cached', title: '第二集', volumeName: ''),
            ],
            cachedIds: {'cached'},
            bytes: 16,
          ),
        ]),
      );
      await pumpReaderWidget(tester, app(classic: false, observer: observer));
      await settle(tester);
      await tester.tap(find.text('已缓存'));
      await settle(tester);
      addTearDown(() => einkModeNotifier.value = false);
      einkModeNotifier.value = true;
      await settle(tester);
      final scans = library.loads;
      await tester.tap(find.byKey(ValueKey('cached-$kind:series:')));
      await settle(tester);
      expect(observer.entry, isNull);
      expect(library.loads, scans);
      expect(find.text(DramaFeaturePreferences.hiddenReason), findsOneWidget);
      einkModeNotifier.value = false;
      await settle(tester);
      await tester.tap(find.byKey(ValueKey('cached-$kind:series:')));
      await settle(tester);
      final page = observer.entry as PlayerPage;
      expect(page.kind, kind);
      expect(page.startIndex, 1);
      expect(page.eps[page.startIndex].itemId, 'cached');
      expect(page.store, same(library.videos));
      await pumpReaderWidget(tester, const SizedBox.shrink());
    });
  }

  testWidgets(
    'audio opens the original player with local-only source and saved tone',
    (tester) async {
      final file = File('${root.path}/audio.m4a');
      await tester.runAsync(() async {
        await file.writeAsBytes([1, 2, 3, 4]);
        await audio.saveChapter(
          CachedAudioChapter(
            bookId: 'sound',
            itemId: 'cached-audio',
            toneId: 'tone-a',
            title: '第二章',
            index: 1,
            keyHex: '',
            bytes: 4,
            filePath: file.path,
            cachedAt: 1,
          ),
        );
      });
      library.replace(
        CachedLibrarySnapshot([
          CachedContent(
            item: MediaItem(
              id: 'sound',
              title: '离线听书',
              cover: '',
              author: '',
              badge: '',
              ep: '',
              kind: 'audio',
            ),
            chapters: [
              Chapter(itemId: 'missing', title: '第一章', volumeName: ''),
              Chapter(itemId: 'cached-audio', title: '第二章', volumeName: ''),
            ],
            cachedIds: {'cached-audio'},
            bytes: 4,
            toneId: 'tone-a',
          ),
        ]),
      );
      final observer = _CaptureEntry();
      await pumpReaderWidget(tester, app(classic: false, observer: observer));
      await settle(tester);
      await tester.tap(find.text('已缓存'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('cached-audio:sound:tone-a')));
      await settle(tester);
      final page = observer.entry as AudioPage;
      expect(page.startIndex, 1);
      expect(page.initialToneId, 'tone-a');
      expect(page.downloadStore, same(audio));
      expect(await page.voicesLoader!(), isEmpty);
      final source = await tester.runAsync(
        () => page.sourceLoader!('cached-audio', toneId: 'other-tone'),
      );
      expect(source!.toneId, 'tone-a');
      expect(Uri.parse(source.url), file.uri);
      await tester.runAsync(() async {
        await file.writeAsBytes([1]);
        await expectLater(page.sourceLoader!('cached-audio'), throwsStateError);
        await file.delete();
        await expectLater(page.sourceLoader!('cached-audio'), throwsStateError);
        await expectLater(page.sourceLoader!('missing'), throwsStateError);
      });
      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );

  testWidgets('cache tab stays selected when the drama feature is toggled', (
    tester,
  ) async {
    await pumpReaderWidget(tester, app(classic: false));
    await settle(tester);
    await tester.tap(find.text('已缓存'));
    await settle(tester);
    DramaFeaturePreferences.instance.enabled.value = false;
    await settle(tester);
    expect(find.text('收藏'), findsNothing);
    expect(find.text('暂无已缓存内容'), findsOneWidget);
    DramaFeaturePreferences.instance.enabled.value = true;
    await settle(tester);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('暂无已缓存内容'), findsOneWidget);
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });

  testWidgets('kept-alive classic cache tab scans only when visible', (
    tester,
  ) async {
    await pumpReaderWidget(tester, app(classic: true));
    await settle(tester);
    await tester.tap(find.byKey(const Key('shelf-cached-books-button')));
    await settle(tester);
    await tester.ensureVisible(find.text('浏览历史'));
    await tester.tap(find.text('浏览历史'));
    await settle(tester);
    final loads = library.loads;
    library.replace(const CachedLibrarySnapshot([]));
    await settle(tester);
    expect(library.loads, loads);
    await tester.ensureVisible(find.text('已缓存'));
    await tester.tap(find.text('已缓存'));
    await settle(tester);
    expect(library.loads, greaterThan(loads));
    await pumpReaderWidget(tester, const SizedBox.shrink());
  });
}

// Storage reconciliation has real-file coverage in cached_library_test. Keep
// widget navigation in the fake clock, without scheduling disk flushes there.
class _WidgetCachedLibrary extends CachedLibrary {
  _WidgetCachedLibrary(ChapterCacheStore novels, HiveAudioDownloadStore audio)
    : super(novels: novels, audio: audio, videos: MemoryDramaDownloadStore());

  CachedLibrarySnapshot snapshot = const CachedLibrarySnapshot([]);
  int loads = 0;
  final ValueNotifier<int> _changes = ValueNotifier<int>(0);
  @override
  Listenable get changes => _changes;

  void replace(CachedLibrarySnapshot value) {
    snapshot = value;
    _changes.value++;
  }

  @override
  Future<CachedLibrarySnapshot> load() async {
    loads++;
    return snapshot;
  }

  @override
  Future<void> remove(CachedContent entry) async => replace(
    CachedLibrarySnapshot(
      snapshot.entries.where((e) => e.key != entry.key).toList(),
    ),
  );
}

class _WidgetChapterCache extends ChapterCacheStore {
  final memory = MemoryChapterCache();

  @override
  Future<String?> read({required String bookId, required String chapterId}) =>
      memory.read(bookId: bookId, chapterId: chapterId);

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => memory.write(
    bookId: bookId,
    chapterId: chapterId,
    title: title,
    text: text,
    pinned: pinned,
  );

  @override
  Future<void> saveBook(CachedBook book) => memory.saveBook(book);

  @override
  Future<Set<String>> cachedChapterIds(String bookId) =>
      memory.cachedChapterIds(bookId);

  @override
  Future<CachedBook?> cachedBook(String bookId) => memory.cachedBook(bookId);

  @override
  Future<CachedBook?> savedCatalogue(String bookId) =>
      memory.savedCatalogue(bookId);
}

// Capture the route's real destination without starting a native media plugin
// in this navigation fixture. Playback itself has existing player coverage.
class _CaptureEntry extends NavigatorObserver {
  Widget? entry;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null || route is! MaterialPageRoute) return;
    entry = route.builder(navigator!.context);
    scheduleMicrotask(() => navigator!.pop());
  }
}
