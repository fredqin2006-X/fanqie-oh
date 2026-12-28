import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/comic_reading_mode.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/comic_reader_page.dart';
import 'package:fqapp/services/comic_page_layout.dart';
import 'package:fqapp/services/comic_download_store.dart';
import 'package:fqapp/services/comic_downloads.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ui.Image portrait;
  late ui.Image landscape;

  setUpAll(() async {
    portrait = await createTestImage(width: 100, height: 200, cache: false);
    landscape = await createTestImage(width: 400, height: 40, cache: false);
  });
  tearDownAll(() {
    portrait.dispose();
    landscape.dispose();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test('page positions survive independent image height and width changes', () {
    final original = ComicPageLayout([100, 200, 300]);
    expect(original.positionAtOffset(150), 1.25);
    expect(original.offsetForPosition(1.25), 150);
    final resized = ComicPageLayout([250, 400, 150]);
    expect(resized.offsetForPosition(1.25), 350);
    expect(resized.positionAtOffset(350), 1.25);
    expect(resized.positionAtOffset(800), 3);
    expect(resized.offsetForPosition(3), 800);
  });

  test('invalid saved positions cannot produce an invalid scroll offset', () {
    final layout = ComicPageLayout([100, 200]);
    expect(layout.offsetForPosition(double.nan), 0);
    expect(layout.offsetForPosition(-4), 0);
    expect(layout.offsetForPosition(200), 300);
    expect(layout.positionAtOffset(-1), 0);
    expect(ComicPageLayout([]).positionAtOffset(50), 0);
    expect(() => ComicPageLayout([double.infinity]), throwsArgumentError);
  });

  // P2-2：默认漫画图提供方必须是内存缓存（NetworkImage + fit 的
  // ResizeImage），绝不能是带磁盘持久化的 CachedNetworkImageProvider，
  // 否则含 per-launch capability 的 URL 会随缓存落盘。
  test('default comic provider is memory-only with the old decode bound', () {
    final provider = defaultComicImageProvider(
      const ComicImage(
        url: 'http://127.0.0.1:9/_session/cap-1/src/p.jpg',
        headers: {'x-test': '1'},
      ),
    );
    expect(provider, isA<ResizeImage>());
    final resized = provider as ResizeImage;
    expect(resized.width, 2048);
    expect(resized.height, 8192);
    expect(resized.policy, ResizeImagePolicy.fit);
    expect(resized.imageProvider, isA<NetworkImage>());
    final network = resized.imageProvider as NetworkImage;
    expect(network.url, 'http://127.0.0.1:9/_session/cap-1/src/p.jpg');
    expect(network.headers, {'x-test': '1'});
    final noHeaders =
        defaultComicImageProvider(
              const ComicImage(
                url: 'http://127.0.0.1:9/_session/cap-1/src/p.jpg',
              ),
            )
            as ResizeImage;
    expect((noHeaders.imageProvider as NetworkImage).headers, isNull);
  });

  testWidgets(
    'offline reader opens saved chapter images without calling network',
    (tester) async {
      final root = await tester.runAsync(
        () => Directory.systemTemp.createTemp('comic-offline-reader-'),
      );
      expect(root, isNotNull);
      final localItem = MediaItem(
        id: 'offline-comic',
        title: '已下载漫画',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'manga',
        source: 'plugin-offline',
      );
      final chapter = Chapter(
        itemId: 'offline-chapter',
        title: '已下载章节',
        volumeName: '',
      );
      final writer = ComicDownloadStore(directoryResolver: () async => root!);
      await tester.runAsync(() async {
        await writer.saveCatalogue(localItem, [chapter]);
        final pages = await writer.chapter(localItem, chapter.itemId);
        await pages.prepare(1, chapter.version);
        await pages.put(0, _onePixelPng);
      });
      final downloads = ComicDownloads(
        store: ComicDownloadStore(directoryResolver: () async => root!),
        imageLoader: (_, _, _) async =>
            throw StateError('network must not run'),
      );

      var networkCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderPage(
            bookId: localItem.id,
            title: localItem.title,
            chapters: [chapter],
            startIndex: 0,
            readerStore: _ComicStore(),
            cache: MemoryChapterCache(),
            shelfItem: localItem,
            downloads: downloads,
            offlineOnly: true,
            chapterLoader: (_) async {
              networkCalls++;
              throw StateError('network must not run');
            },
            imageProviderFactory: _providerFor(portrait),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(networkCalls, 0);
      expect(
        find.byKey(const ValueKey('comic_reader_download_button')),
        findsOneWidget,
      );
      expect(find.text('已下载章节'), findsOneWidget);
      expect(find.text('离线缓存不可用或本章尚未下载'), findsNothing);
      expect(tester.takeException(), isNull);
      await _leave(tester);
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 8 && await root!.exists(); attempt++) {
          try {
            await root.delete(recursive: true);
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      });
    },
  );

  testWidgets('default provider fetches capability URLs and displays them', (
    tester,
  ) async {
    final requested = <Uri>[];
    final previous = HttpOverrides.current;
    HttpOverrides.global = _FakeImageHttpOverrides(requested);
    addTearDown(() => HttpOverrides.global = previous);
    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderPage(
          bookId: 'comic-test',
          title: '漫画',
          chapters: _chapters,
          startIndex: 0,
          readerStore: _ComicStore(),
          // 不能落到默认 ChapterCacheStore：它要在 fake-async 下等真实密钥
          // 存储，超时定时器会活到测试结束（A17）。
          cache: MemoryChapterCache(),
          chapterLoader: (chapter) async => [
            const ComicImage(
              url: 'http://127.0.0.1:9/_session/cap-launch-1/src/page-1.jpg',
            ),
          ],
        ),
      ),
    );
    // 图片编解码走真实异步：fake-async 的 pumpAndSettle 等不到它
    // （且占位里的 CircularProgressIndicator 会让 pumpAndSettle 超时），
    // 必须用 runAsync 放行真实解码。
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(requested, hasLength(1));
    expect(requested.single.path, contains('/_session/cap-launch-1/'));
    expect(find.text('正在加载第 1 页'), findsNothing);
    expect(find.text('第 1 页加载失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('images are lazy and displayed progress has manga page units', (
    tester,
  ) async {
    final store = _ComicStore();
    final requested = <String>{};
    final providers = <String, ImageProvider<Object>>{};
    await tester.pumpWidget(
      _app(
        store: store,
        loader: (chapter) async => _images(chapter, count: 30),
        provider: (image) {
          requested.add(image.url);
          return providers.putIfAbsent(
            image.url,
            () => _TestImageProvider(Future.value(portrait)),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一章'), findsOneWidget);
    expect(requested.length, lessThan(10));
    final record = store.records['manga:comic-test']!;
    expect(record['kind'], 'manga');
    expect(record['contentId'], 'comic-test');
    expect(record['positionUnit'], 'comic-page');
    expect(record['maxScroll'], 30.0);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('short pages at the start do not limit the strip extent', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        loader: (chapter) async => [
          for (var index = 0; index < 10; index++)
            ComicImage(
              url: 'https://images.test/${chapter.itemId}/wide/$index.png',
              width: 400,
              height: 40,
            ),
          ..._images(chapter, count: 20),
        ],
        provider: (image) => _TestImageProvider(
          Future.value(image.url.contains('/wide/') ? landscape : portrait),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strip = find.byKey(const ValueKey('comic-reader-pages'));
    final pageHeights = 10 * 96 + 20 * 1600;
    expect(
      _scroll(tester).position.maxScrollExtent,
      closeTo(pageHeights - tester.getSize(strip).height, .01),
    );
    await _leave(tester);
  });

  testWidgets(
    'resuming a page waits for images and preserves its fractional position',
    (tester) async {
      final store = _ComicStore()
        ..records['manga:comic-test'] = _saved(position: 2.3);
      await tester.pumpWidget(
        _app(
          store: store,
          loader: (chapter) async => _images(chapter, dimensions: false),
          provider: _providerFor(portrait),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        store.records['manga:comic-test']!['position'],
        closeTo(2.3, .001),
      );
      expect(find.text('第 3 / 6 页'), findsOneWidget);
      final before = _scroll(tester).offset;
      await tester.binding.setSurfaceSize(const Size(400, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();
      expect(_scroll(tester).offset, lessThan(before));
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        store.records['manga:comic-test']!['position'],
        closeTo(2.3, .001),
      );
      expect(tester.takeException(), isNull);
      await _leave(tester);
    },
  );

  testWidgets('scrolling stores the current page and reopening restores it', (
    tester,
  ) async {
    final store = _ComicStore();
    final provider = _providerFor(portrait);
    await tester.pumpWidget(_app(store: store, provider: provider));
    await tester.pumpAndSettle();
    _scroll(
      tester,
    ).jumpTo(2400); // 800-wide pages are 1600 high: page 2, halfway.
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(store.records['manga:comic-test']!['position'], closeTo(1.5, .001));
    await _leave(tester);
    await tester.pumpWidget(_app(store: store, provider: provider));
    await tester.pumpAndSettle();
    expect(_scroll(tester).offset, closeTo(2400, 1));
    expect(find.text('第 2 / 6 页'), findsOneWidget);
    await _leave(tester);
  });

  for (final fling in [false, true]) {
    testWidgets('late strip image sizes preserve scrolling (fling: $fling)', (
      tester,
    ) async {
      final firstImage = Completer<ui.Image>();
      final providers = <String, ImageProvider<Object>>{};
      await tester.pumpWidget(
        _app(
          store: _ComicStore(),
          loader: (chapter) async => _images(chapter, dimensions: false),
          provider: (image) => providers.putIfAbsent(
            image.url,
            () => _TestImageProvider(
              image.url.endsWith('/0.png')
                  ? firstImage.future
                  : Future.value(portrait),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final scroll = _scroll(tester);
      TestGesture? drag;
      if (fling) {
        await tester.flingFrom(
          const Offset(100, 450),
          const Offset(0, -180),
          1600,
        );
      } else {
        drag = await tester.startGesture(const Offset(100, 450));
        await drag.moveBy(const Offset(0, -100));
        await drag.moveBy(const Offset(0, -150));
      }
      await tester.pump();
      expect(scroll.offset, greaterThan(0));
      expect(scroll.position.isScrollingNotifier.value, isTrue);
      final beforeResize = scroll.offset;

      firstImage.complete(portrait);
      await tester.pump();
      await tester.pump();
      expect(scroll.position.isScrollingNotifier.value, isTrue);
      if (drag != null) {
        // The actual page is 1600 px high, up from the 1200 px placeholder.
        expect(scroll.offset, closeTo(beforeResize * 4 / 3, .01));
      }

      final afterResize = scroll.offset;
      await drag?.moveBy(const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(scroll.offset, greaterThan(afterResize));
      await drag?.up();
      await tester.pumpAndSettle();
      await _leave(tester);
    });
  }

  testWidgets(
    'a pending exit write completes before a reopened reader restores',
    (tester) async {
      final store = _ComicStore();
      final provider = _providerFor(portrait);
      await tester.pumpWidget(_app(store: store, provider: provider));
      await tester.pumpAndSettle();
      _scroll(tester).jumpTo(2200);
      await tester.pumpAndSettle();
      final delayed = Completer<void>();
      store.writeDelay = delayed.future;
      await _leave(tester);
      store.writeDelay = null;
      await tester.pumpWidget(_app(store: store, provider: provider));
      await tester.pump();
      expect(find.byKey(const ValueKey('comic-reader-pages')), findsNothing);
      delayed.complete();
      await tester.pumpAndSettle();
      expect(_scroll(tester).offset, closeTo(2200, 1));
      await _leave(tester);
    },
  );

  testWidgets('paged mode restores the saved page and saves page progress', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'comic_reader_mode.comic-test': ComicReadingMode.pageLeftToRight.name,
    });
    final store = _ComicStore()
      ..records['manga:comic-test'] = _saved(position: 2.3);
    await tester.pumpWidget(
      _app(store: store, provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PageView>(
            find.byKey(const ValueKey('comic-reader-paged-view')),
          )
          .controller!
          .page,
      closeTo(2, .001),
    );
    expect(find.text('第 3 / 6 页'), findsOneWidget);

    // A page change must move the durable position like a scroll does.
    await tester.drag(
      find.byKey(const ValueKey('comic-reader-paged-view')),
      const Offset(-500, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('第 4 / 6 页'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(store.records['manga:comic-test']!['position'], closeTo(3, .001));
    expect(tester.takeException(), isNull);
    await _leave(tester);

    // The page recorded in paged mode is where the reader resumes.
    await tester.pumpWidget(
      _app(store: store, provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    expect(_pageView(tester).controller!.page, 3);
    expect(find.text('第 4 / 6 页'), findsOneWidget);
    await _leave(tester);
  });

  testWidgets('switching between strip and paged modes keeps the page', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(store: _ComicStore(), provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    _scroll(tester).jumpTo(2400); // 800-wide, 1600-high pages: page 2.
    await tester.pumpAndSettle();
    expect(find.text('第 2 / 6 页'), findsOneWidget);

    await _pickComicMode(tester, ComicReadingMode.pageLeftToRight);
    expect(
      tester
          .widget<PageView>(
            find.byKey(const ValueKey('comic-reader-paged-view')),
          )
          .controller!
          .page,
      closeTo(1, .001),
    );
    expect(find.text('第 2 / 6 页'), findsOneWidget);

    await _pickComicMode(tester, ComicReadingMode.strip);
    expect(find.byKey(const ValueKey('comic-reader-pages')), findsOneWidget);
    expect(_scroll(tester).offset, closeTo(1600, 1));
    expect(find.text('第 2 / 6 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('strip gaps add space only between pages and preserve progress', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        provider: _providerFor(portrait),
        chapters: [_chapters.first],
      ),
    );
    await tester.pumpAndSettle();
    final strip = find.byKey(const ValueKey('comic-reader-pages'));
    final scroll = _scroll(tester);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final originalExtent = scroll.position.maxScrollExtent;
    _scroll(tester).jumpTo(2400);
    await tester.pumpAndSettle();

    await _pickComicMode(tester, ComicReadingMode.stripWithGaps);
    expect(_scroll(tester).offset, closeTo(2412, 1));
    expect(find.text('第 2 / 6 页'), findsOneWidget);
    _scroll(tester).jumpTo(1600);
    await tester.pumpAndSettle();
    final secondImage = find.byKey(const ValueKey('comic-image-1-1'));
    expect(
      tester.getTopLeft(secondImage).dy - tester.getTopLeft(strip).dy,
      closeTo(8, .01),
    );
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      scroll.position.maxScrollExtent,
      closeTo(originalExtent + 5 * 8, .01),
    );
    await _leave(tester);
  });

  testWidgets(
    'Android comic settings share the novel orientation without changing bars',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        ReaderMenuSettings.preferenceKey: jsonEncode({
          'screenOrientation': '1',
        }),
      });
      const channel = MethodChannel('fqapp/reader');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      Iterable<int?> orientations() => calls
          .where((call) => call.method == 'setReaderOrientation')
          .map((call) => call.arguments['orientation'] as int?);

      await tester.pumpWidget(
        _app(store: _ComicStore(), provider: _providerFor(portrait)),
      );
      await tester.pumpAndSettle();
      expect(orientations(), [1]);
      final navigator = Navigator.of(
        tester.element(find.byType(ComicReaderPage)),
      );
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
      await tester.pumpAndSettle();
      expect(orientations().last, isNull);
      await const ReaderMenuSettings().withAutoRotate(true).save();
      navigator.pop();
      await tester.pump();
      expect(orientations().last, isNull);
      await tester.pumpAndSettle();
      expect(orientations().last, 0);

      await tester.tap(find.byTooltip('阅读设置'));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('reader-auto-rotate'));
      expect(find.text('自动旋转'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(orientations().last, 0);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(orientations().last, 1);
      expect((await ReaderMenuSettings.load()).text('screenOrientation'), '1');
      navigator.pop();
      await tester.pumpAndSettle();
      expect(orientations().last, 1);
      await _leave(tester);
      expect(
        calls.last.method == 'stop' || orientations().last == null,
        isTrue,
      );
      expect(calls.map((call) => call.method), isNot(contains('setImmersive')));
      expect(calls.first.arguments['session'], isNotEmpty);
      expect(
        calls.map((call) => call.arguments['session']).toSet(),
        hasLength(1),
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('comics inherit the global mode until they save an override', (
    tester,
  ) async {
    final store = _ComicStore();
    final provider = _providerFor(portrait);
    final paged = find.byKey(const ValueKey('comic-reader-paged-view'));
    await tester.pumpWidget(_app(store: store, provider: provider));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comic-reader-pages')), findsOneWidget);

    await _pickGlobalMode(tester, ComicReadingMode.pageRightToLeft);
    expect(_pageView(tester).reverse, isTrue);
    expect(_pageView(tester).scrollDirection, Axis.horizontal);
    await tester.drag(paged, const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(_pageView(tester).controller!.page, 1);

    await _pickComicMode(tester, ComicReadingMode.pageVertical);
    expect(_pageView(tester).scrollDirection, Axis.vertical);
    expect(_pageView(tester).controller!.page, 1);
    await tester.drag(paged, const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(_pageView(tester).controller!.page, 2);
    await _leave(tester);

    await tester.pumpWidget(
      _app(store: store, provider: provider, bookId: 'other-comic'),
    );
    await tester.pumpAndSettle();
    expect(_pageView(tester).reverse, isTrue);
    await _leave(tester);

    await tester.pumpWidget(_app(store: store, provider: provider));
    await tester.pumpAndSettle();
    expect(_pageView(tester).scrollDirection, Axis.vertical);
    expect(_pageView(tester).controller!.page, 2);
    await _pickGlobalMode(tester, ComicReadingMode.stripWithGaps);
    expect(_pageView(tester).scrollDirection, Axis.vertical);
    await _pickComicMode(tester, ComicReadingMode.inherit);
    expect(_scroll(tester).offset, closeTo(2 * 1608, 1));
    await _leave(tester);

    await tester.pumpWidget(_app(store: store, provider: provider));
    await tester.pumpAndSettle();
    expect(_scroll(tester).offset, closeTo(2 * 1608, 1));
    await _leave(tester);
  });

  testWidgets('paged mode records progress and time after a chapter change', (
    tester,
  ) async {
    final store = _ComicStore();
    await tester.pumpWidget(
      _app(store: store, provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    await _pickComicMode(tester, ComicReadingMode.pageLeftToRight);
    await tester.tap(find.byTooltip('下一章'));
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsOneWidget);
    final readSeconds = store.readSeconds;
    // Reading time uses the wall clock, so give the new session a real second.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(store.readSeconds - readSeconds, greaterThanOrEqualTo(1));
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-2');
    expect(tester.takeException(), isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _leave(tester);
  });

  for (final mode in [ComicReadingMode.strip, ComicReadingMode.stripWithGaps]) {
    testWidgets('${mode.name} joins chapters and resumes by chapter page', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'comic_reader_default_reading_mode': mode.name,
      });
      final store = _ComicStore();
      final requested = <String>[];
      final next = Completer<List<ComicImage>>();
      final provider = _providerFor(portrait);
      final pageExtent = 1600 + mode.pageGap;
      Future<List<ComicImage>> load(Chapter chapter) async {
        requested.add(chapter.itemId);
        return chapter.itemId == 'chapter-2'
            ? next.future
            : _images(chapter, count: 3);
      }

      await tester.pumpWidget(
        _app(store: store, provider: provider, loader: load),
      );
      await tester.pumpAndSettle();
      expect(requested, ['chapter-1']);

      final scroll = _scroll(tester);
      scroll.jumpTo(2 * pageExtent);
      await tester.pumpAndSettle();
      expect(requested, ['chapter-1', 'chapter-2']);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('正在加载下一章…'), findsOneWidget);
      expect(find.text('第一章'), findsOneWidget);
      final beforeAppend = scroll.offset;

      next.complete(_images(_chapters[1], count: 3));
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(beforeAppend, 1));
      expect(requested, ['chapter-1', 'chapter-2']);

      scroll.jumpTo(3.2 * pageExtent);
      await tester.pumpAndSettle();
      expect(find.text('第二章'), findsOneWidget);
      expect(find.text('第 1 / 3 页'), findsOneWidget);
      final record = store.records['manga:comic-test']!;
      expect(record['chapterId'], 'chapter-2');
      expect(record['position'], closeTo(.2, .001));
      expect(record['maxScroll'], 3);
      await _leave(tester);

      await tester.pumpWidget(
        _app(
          store: store,
          provider: provider,
          loader: load,
          startIndex: record['episode'] as int,
        ),
      );
      await tester.pumpAndSettle();
      expect(_scroll(tester).offset, closeTo(.2 * pageExtent, 1));

      _scroll(tester).jumpTo(2 * pageExtent);
      await tester.pumpAndSettle();
      expect(requested, ['chapter-1', 'chapter-2', 'chapter-2', 'chapter-3']);
      _scroll(tester).jumpTo(3 * pageExtent);
      await tester.pumpAndSettle();
      expect(find.text('第三章'), findsOneWidget);
      expect(find.text('第 1 / 3 页'), findsOneWidget);
      await _leave(tester);
    });
  }

  testWidgets('a single-page chapter can be scrolled into the next chapter', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        chapters: _chapters.take(2).toList(),
        loader: (chapter) async => _images(chapter, count: 1),
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = _scroll(tester);
    expect(scroll.offset, 0);
    expect(find.text('第一章'), findsOneWidget);
    scroll.jumpTo(1600);
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsOneWidget);
    expect(find.text('第 1 / 1 页'), findsOneWidget);
    expect(find.text('正在加载下一章…'), findsNothing);
    await _leave(tester);
  });

  for (final (mode, swipe) in [
    (ComicReadingMode.pageLeftToRight, const Offset(-500, 0)),
    (ComicReadingMode.pageRightToLeft, const Offset(500, 0)),
    (ComicReadingMode.pageVertical, const Offset(0, -350)),
  ]) {
    testWidgets('a forward swipe joins chapters in ${mode.name}', (
      tester,
    ) async {
      final store = _ComicStore();
      final next = Completer<List<ComicImage>>();
      await tester.pumpWidget(
        _app(
          store: store,
          chapters: _chapters.take(2).toList(),
          provider: _providerFor(portrait),
          loader: (chapter) async => chapter.itemId == 'chapter-2'
              ? next.future
              : _images(chapter, count: 3),
        ),
      );
      await tester.pumpAndSettle();
      await _pickComicMode(tester, mode);
      final viewport = find.byKey(const ValueKey('comic-reader-paged-view'));
      _pageView(tester).controller!.jumpToPage(2);
      await tester.pumpAndSettle();
      await tester.drag(viewport, swipe);
      await tester.pumpAndSettle();
      expect(_pageView(tester).controller!.page, 3);
      expect(find.text('正在加载下一章…'), findsOneWidget);
      expect(store.records['manga:comic-test']!['chapterId'], 'chapter-1');

      next.complete(_images(_chapters[1], count: 3));
      await tester.pumpAndSettle();
      expect(_pageView(tester).controller!.page, 3);
      expect(find.text('第二章'), findsOneWidget);
      expect(find.text('第 1 / 3 页'), findsOneWidget);
      final record = store.records['manga:comic-test']!;
      expect(record['chapterId'], 'chapter-2');
      expect(record['position'], 0);
      expect(_pageView(tester).childrenDelegate.estimatedChildCount, 6);
      await _leave(tester);
    });
  }

  testWidgets('an automatic chapter load can be retried inline', (
    tester,
  ) async {
    final store = _ComicStore();
    var attempts = 0;
    await tester.pumpWidget(
      _app(
        store: store,
        provider: _providerFor(portrait),
        loader: (chapter) async {
          if (chapter.itemId == 'chapter-2' && ++attempts == 1) {
            throw StateError('offline');
          }
          return _images(chapter, count: 3);
        },
      ),
    );
    await tester.pumpAndSettle();
    final scroll = _scroll(tester);
    scroll.jumpTo(3200);
    await tester.pumpAndSettle();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('下一章加载失败'), findsOneWidget);
    expect(find.text('重新加载本章'), findsNothing);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-1');
    await tester.tap(find.text('重试下一章'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('下一章加载失败'), findsNothing);
    expect(scroll.position.maxScrollExtent, greaterThan(4800));
    await _leave(tester);
  });

  testWidgets('a directory jump ignores an earlier automatic chapter load', (
    tester,
  ) async {
    final store = _ComicStore();
    final next = Completer<List<ComicImage>>();
    final requested = <String>[];
    await tester.pumpWidget(
      _app(
        store: store,
        provider: _providerFor(portrait),
        loader: (chapter) async {
          requested.add(chapter.itemId);
          return chapter.itemId == 'chapter-2'
              ? next.future
              : _images(chapter, count: 3);
        },
      ),
    );
    await tester.pumpAndSettle();
    _scroll(tester).jumpTo(3200);
    await tester.pumpAndSettle();
    expect(requested, ['chapter-1', 'chapter-2']);
    await tester.tap(find.byTooltip('目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第三章'));
    await tester.pumpAndSettle();
    next.complete(_images(_chapters[1], count: 3));
    await tester.pumpAndSettle();
    expect(requested, ['chapter-1', 'chapter-2', 'chapter-3']);
    expect(find.text('第三章'), findsOneWidget);
    expect(find.text('第 1 / 3 页'), findsOneWidget);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-3');
    await _leave(tester);
  });

  for (final state in [
    'pending chapter',
    'failed chapter',
    'pending image',
    'failed image',
  ]) {
    testWidgets('leaving a $state preserves the last displayed history', (
      tester,
    ) async {
      final saved = _saved(chapterId: 'chapter-2', position: 1.2);
      final store = _ComicStore()..records['manga:comic-test'] = Map.of(saved);
      final chapter = Completer<List<ComicImage>>();
      final image = Completer<ui.Image>();
      final pendingProvider = _TestImageProvider(image.future);
      await tester.pumpWidget(
        _app(
          store: store,
          loader: state.endsWith('chapter') ? (_) => chapter.future : null,
          provider: state.endsWith('image')
              ? (_) => pendingProvider
              : _providerFor(portrait),
        ),
      );
      await tester.pump();
      if (state == 'failed chapter') {
        chapter.completeError(StateError('chapter unavailable'));
      }
      if (state == 'failed image') {
        image.completeError(StateError('image unavailable'));
      }
      await tester.pump();
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await _leave(tester);
      if (!chapter.isCompleted) chapter.complete(_images(_chapters.first));
      if (!image.isCompleted) image.complete(portrait);
      await tester.pumpAndSettle();
      expect(store.records['manga:comic-test'], saved);
      expect(tester.takeException(), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  }

  testWidgets('a failed next chapter retains the previous visible page', (
    tester,
  ) async {
    final store = _ComicStore();
    await tester.pumpWidget(
      _app(
        store: store,
        loader: (chapter) async {
          if (chapter.itemId == 'chapter-2') {
            throw StateError('chapter unavailable');
          }
          return _images(chapter);
        },
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    _scroll(tester).jumpTo(1800);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一章'));
    await tester.pumpAndSettle();
    // The raw loader error (StateError('chapter unavailable')) must not reach
    // the screen; the mapped user-facing text proves the error view rendered.
    expect(find.text('加载失败，请稍后重试'), findsOneWidget);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-1');
    expect(
      store.records['manga:comic-test']!['position'],
      closeTo(1.125, .001),
    );
    await _leave(tester);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-1');
  });

  testWidgets('later chapter selection wins over an earlier pending request', (
    tester,
  ) async {
    final store = _ComicStore();
    final pending = Completer<List<ComicImage>>();
    await tester.pumpWidget(
      _app(
        store: store,
        loader: (chapter) => chapter.itemId == 'chapter-2'
            ? pending.future
            : Future.value(_images(chapter)),
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一章'));
    await tester.pump();
    await tester.tap(find.byTooltip('下一章'));
    await tester.pumpAndSettle();
    pending.complete(_images(_chapters[1]));
    await tester.pumpAndSettle();
    expect(find.text('第三章'), findsOneWidget);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-3');
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('directory and previous chapter controls work', (tester) async {
    final store = _ComicStore();
    await tester.pumpWidget(
      _app(store: store, provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第三章'));
    await tester.pumpAndSettle();
    expect(find.text('第三章'), findsOneWidget);
    await tester.tap(find.byTooltip('上一章'));
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsOneWidget);
    expect(store.records['manga:comic-test']!['chapterId'], 'chapter-2');
    await _leave(tester);
  });

  testWidgets('a failed chapter can be retried', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        loader: (chapter) async {
          if (++attempts == 1) throw StateError('temporarily unavailable');
          return _images(chapter);
        },
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新加载本章'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byKey(const ValueKey('comic-reader-pages')), findsOneWidget);
    await _leave(tester);
  });

  testWidgets(
    'a short failed image is retryable on a narrow large-text screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(280, 560));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var attempts = 0;
      await tester.pumpWidget(
        _app(
          store: _ComicStore(),
          scale: 2.3,
          chapters: [_chapters.first],
          loader: (_) async => const [
            ComicImage(
              url: 'https://images.test/wide.png',
              width: 400,
              height: 40,
            ),
          ],
          provider: (_) => _TestImageProvider(
            ++attempts == 1
                ? Future.error(StateError('image unavailable'))
                : Future.value(landscape),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 1 页加载失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('重试图片'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试图片'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('第 1 页加载失败'), findsNothing);
      expect(tester.takeException(), isNull);
      await _leave(tester);
    },
  );

  testWidgets('an image opens a viewer that responds to a pinch gesture', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(store: _ComicStore(), provider: _providerFor(portrait)),
    );
    await tester.pumpAndSettle();
    final imageTop = tester.getTopLeft(find.byType(Image).first);
    await tester.tapAt(imageTop + const Offset(80, 80));
    await tester.pumpAndSettle();
    final viewer = find.byKey(const ValueKey('comic-image-zoom'));
    expect(viewer, findsOneWidget);
    final center = tester.getCenter(viewer);
    final left = await tester.startGesture(
      center + const Offset(-30, 0),
      pointer: 1,
    );
    final right = await tester.startGesture(
      center + const Offset(30, 0),
      pointer: 2,
    );
    await tester.pump();
    await left.moveTo(center + const Offset(-90, 0));
    await right.moveTo(center + const Offset(90, 0));
    await tester.pump();
    final transforms = tester.widgetList<Transform>(
      find.descendant(of: viewer, matching: find.byType(Transform)),
    );
    expect(
      transforms.any(
        (transform) => transform.transform.getMaxScaleOnAxis() > 1,
      ),
      isTrue,
    );
    await left.up();
    await right.up();
    await tester.tap(find.byTooltip('关闭大图'));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('empty chapters and out-of-range start indices are safe', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        chapters: const [],
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无可阅读章节'), findsOneWidget);
    await _leave(tester);
    await tester.pumpWidget(
      _app(
        store: _ComicStore(),
        startIndex: 99,
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第三章'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('storage failure leaves images and chapter navigation usable', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        store: _ComicStore()..failWrites = true,
        provider: _providerFor(portrait),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一章'));
    await tester.pumpAndSettle();
    expect(find.text('第二章'), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-reader-pages')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });
}

final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章', volumeName: ''),
  Chapter(itemId: 'chapter-2', title: '第二章', volumeName: ''),
  Chapter(itemId: 'chapter-3', title: '第三章', volumeName: ''),
];

List<ComicImage> _images(
  Chapter chapter, {
  int count = 6,
  bool dimensions = true,
}) => List.generate(
  count,
  (index) => ComicImage(
    url: 'https://images.test/${chapter.itemId}/$index.png',
    width: dimensions ? 100 : null,
    height: dimensions ? 200 : null,
  ),
);

Map<String, dynamic> _saved({
  String chapterId = 'chapter-1',
  double position = 0,
}) => {
  'id': 'manga:comic-test',
  'contentId': 'comic-test',
  'kind': 'manga',
  'chapterId': chapterId,
  'episode': chapterId == 'chapter-1' ? 0 : 1,
  'position': position,
  'maxScroll': 6.0,
  'positionUnit': 'comic-page',
  'progress': .25,
  'title': '漫画',
};

ComicImageProviderFactory _providerFor(ui.Image image) {
  final providers = <String, ImageProvider<Object>>{};
  return (comic) => providers.putIfAbsent(
    comic.url,
    () => _TestImageProvider(Future.value(image)),
  );
}

Widget _app({
  required ReaderStore store,
  required ComicImageProviderFactory provider,
  ComicChapterLoader? loader,
  List<Chapter>? chapters,
  String bookId = 'comic-test',
  int startIndex = 0,
  double scale = 1,
}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: ComicReaderPage(
    bookId: bookId,
    title: '漫画',
    chapters: chapters ?? _chapters,
    startIndex: startIndex,
    readerStore: store,
    // 同上：测试不应打开真实的加密目录缓存。
    cache: MemoryChapterCache(),
    chapterLoader: loader ?? (chapter) async => _images(chapter),
    imageProviderFactory: provider,
  ),
);

ScrollController _scroll(WidgetTester tester) => tester
    .widget<CustomScrollView>(find.byKey(const ValueKey('comic-reader-pages')))
    .controller!;

PageView _pageView(WidgetTester tester) => tester.widget<PageView>(
  find.byKey(const ValueKey('comic-reader-paged-view')),
);

Future<void> _pickComicMode(WidgetTester tester, ComicReadingMode mode) async {
  await tester.tap(find.byTooltip('阅读模式'));
  await tester.pumpAndSettle();
  await _tapMode(tester, mode);
}

Future<void> _pickGlobalMode(WidgetTester tester, ComicReadingMode mode) async {
  await tester.tap(find.byTooltip('阅读设置'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('默认阅读模式'));
  await tester.pumpAndSettle();
  await _tapMode(tester, mode);
}

Future<void> _tapMode(WidgetTester tester, ComicReadingMode mode) async {
  final option = find.text(mode.label);
  await tester.ensureVisible(option);
  await tester.tap(option);
  await tester.pumpAndSettle();
}

Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

class _TestImageProvider extends ImageProvider<_TestImageProvider> {
  final Future<ui.Image> future;
  _TestImageProvider(this.future);

  @override
  Future<_TestImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _TestImageProvider key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    future.then((image) => ImageInfo(image: image.clone())),
  );
}

class _ComicStore implements ReaderStore {
  final records = <String, Map<String, dynamic>>{};
  double readSeconds = 0;
  Future<void>? writeDelay;
  bool failWrites = false;

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async =>
      records[id] == null ? null : Map.of(records[id]!);

  @override
  Future<void> addHistory(Map<String, dynamic> entry) async {
    final copy = Map<String, dynamic>.from(entry);
    await writeDelay;
    if (failWrites) throw StateError('storage unavailable');
    records[copy['id'] as String] = copy;
  }

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {
    await writeDelay;
    if (failWrites) throw StateError('storage unavailable');
    if (records[id] case final entry?) {
      records[id] = {
        ...entry,
        'episode': episode,
        'progress': progress,
        'chapterId': ?chapterId,
        'position': ?position,
        'maxScroll': ?maxScroll,
      };
    }
  }

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {
    readSeconds += seconds;
  }

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async => <String>{};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {}

  @override
  Future<void> forgetWatchedEpisodes(String id) async {}
}

/// Minimal in-memory HTTP stack for the default comic provider test:
/// answers every image request with a valid 1x1 PNG so `NetworkImage`
/// can decode without touching the network or any disk cache.
class _FakeImageHttpOverrides extends HttpOverrides {
  _FakeImageHttpOverrides(this.requested);

  final List<Uri> requested;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FakeImageHttpClient(requested);
}

class _FakeImageHttpClient implements HttpClient {
  _FakeImageHttpClient(this.requested);

  final List<Uri> requested;
  bool _autoUncompress = true;

  @override
  bool get autoUncompress => _autoUncompress;

  @override
  set autoUncompress(bool value) => _autoUncompress = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested.add(url);
    return _FakeImageHttpRequest();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null; // Unused members: null is fine (e.g. compressionState means uncompressed).
}

class _FakeImageHttpRequest implements HttpClientRequest {
  final _headers = _FakeImageHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() async =>
      _FakeImageHttpResponse(_onePixelPng);

  @override
  dynamic noSuchMethod(Invocation invocation) => null; // Unused members: null is fine (e.g. compressionState means uncompressed).
}

class _FakeImageHttpHeaders implements HttpHeaders {
  final _values = <String, List<String>>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values.putIfAbsent(name, () => []).add(value.toString());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null; // Unused members: null is fine (e.g. compressionState means uncompressed).
}

class _FakeImageHttpResponse implements HttpClientResponse {
  _FakeImageHttpResponse(this._bytes);

  final Uint8List _bytes;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _bytes.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(_bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError ?? false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null; // Unused members: null is fine (e.g. compressionState means uncompressed).
}

/// A valid 1x1 transparent PNG.
final _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);
