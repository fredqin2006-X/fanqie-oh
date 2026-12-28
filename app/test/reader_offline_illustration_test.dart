import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_illustration_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/detail_download_preferences.dart';
import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/poster_cache.dart';

import 'package:fqapp/widgets/missing_illustration_chapters.dart';
import 'package:fqapp/widgets/reader/reader_downloaded_illustration.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _url = 'https://images.example.test/a.png?variant=original';
const _renewed = '$_url&x-expires=1&x-signature=rotated';
const _png64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
    'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
    'AAAAAElFTkSuQmCC';
final _book = CachedBook(
  id: 'book',
  title: '测试书',
  chapters: [Chapter(itemId: 'chapter', title: '正文', volumeName: '')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  late ChapterCacheStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fqapp-offline-illustration-');
    Hive.init(dir.path);

    store = ChapterCacheStore();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  ChapterDownload batch() => ChapterDownload(
    cache: store,
    book: _book,
    loader: (_) async => ChapterContent(
      blocks: const [
        ChapterParagraph('测试正文'),
        ChapterImage(url: _url),
      ],
    ).toCacheText(),
  );

  testWidgets('downloaded illustration renders after reopening while offline', (
    tester,
  ) async {
    final png = base64Decode(_png64);
    var requests = 0;
    final download = batch();
    await tester.runAsync(() async {
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () => MockClient((request) async {
          expect(request.url.toString(), _url);
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      expect(download.value.incompleteImages, 0);
      expect(requests, 1);
      await Hive.close();
      store = ChapterCacheStore();
      expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
      expect(
        await store.offlineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png?variant=other',
        ),
        isNull,
      );
    });

    var offlineAttempts = 0;
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _Disconnected(() => offlineAttempts++);
    addTearDown(() => HttpOverrides.global = previousOverrides);
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 260,
              child: ReaderDownloadedIllustration(
                image: const ChapterImage(url: _renewed),
                scope: (cache: store, bookId: 'book', chapterId: 'chapter'),
              ),
            ),
          ),
        ),
      ),
    );
    await _expectPainted(tester, find.byType(RawImage));
    await tester.tap(find.byType(ReaderDownloadedIllustration));
    await tester.pumpAndSettle();
    final viewer = find.byKey(const ValueKey('reader-illustration-viewer'));
    expect(viewer, findsOneWidget);
    await _expectPainted(
      tester,
      find.descendant(of: viewer, matching: find.byType(RawImage)),
    );
    expect(offlineAttempts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Hive.close().timeout(const Duration(seconds: 10)),
    );
    download.dispose();
  });

  test('startup migration preserves downloaded image bytes', () async {
    const boxName = 'chapter_offline_images_v1';
    const encryptedName = '${boxName}_enc';
    final png = base64Decode(_png64);
    await store.write(
      bookId: 'book',
      chapterId: 'chapter',
      title: '正文',
      text: '章节',
      pinned: true,
    );
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isTrue,
    );
    final imageKey = Hive.lazyBox<Uint8List>(boxName).keys.single;
    await Hive.close();
    await Hive.deleteBoxFromDisk(boxName);

    final key = List<int>.generate(32, (i) => i);
    final encrypted = await Hive.openLazyBox<Uint8List>(
      encryptedName,
      encryptionCipher: HiveAesCipher(key),
    );
    await encrypted.put(imageKey, png);
    await encrypted.close();
    final storage = InMemorySecureKeyStorage();
    await storage.write(SecureKeyProvider.hiveBoxKeyName, base64Encode(key));
    await LegacyEncryptedHiveMigration.run(
      keys: SecureKeyProvider(storage: storage),
    );

    store = ChapterCacheStore();
    expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
    expect(await Hive.boxExists(encryptedName), isFalse);
  });

  test(
    'invalid responses retain text and leave the illustration retryable',
    () async {
      final download = batch();
      addTearDown(download.dispose);
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () =>
            MockClient((_) async => http.Response('<html>expired</html>', 200)),
      );
      expect(download.value.completed, 1);
      expect(download.value.incompleteImages, 1);
      expect(await store.read(bookId: 'book', chapterId: 'chapter'), isNotNull);
      expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    },
  );

  test(
    'retry processes only missing images and skips cleared chapters',
    () async {
      final chapters = [
        for (final id in ['complete', 'partial', 'removed'])
          Chapter(itemId: id, title: id, volumeName: ''),
      ];
      final fetchedChapters = <String>[];
      final requests = <String>[];
      final png = base64Decode(_png64);
      final download = ChapterDownload(
        cache: store,
        book: CachedBook(id: 'book', title: '测试书', chapters: chapters),
        loader: (chapter) async {
          fetchedChapters.add(chapter.itemId);
          return ChapterContent(
            blocks: [
              const ChapterParagraph('测试正文'),
              ChapterImage(
                url: 'https://images.example.test/${chapter.itemId}.png',
              ),
              if (chapter.itemId == 'partial')
                const ChapterImage(
                  url: 'https://images.example.test/missing.png',
                ),
            ],
          ).toCacheText();
        },
      );
      addTearDown(download.dispose);
      http.Response image(http.Request request, {required bool retrying}) {
        requests.add(request.url.path);
        if (request.url.path == '/removed.png' ||
            (!retrying && request.url.path == '/missing.png')) {
          return http.Response('unavailable', 404);
        }
        return http.Response.bytes(
          png,
          200,
          headers: {'content-type': 'image/png'},
        );
      }

      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 3, includeIllustrations: true),
        () => MockClient((request) async => image(request, retrying: false)),
      );
      expect(download.value.missingIllustrationChapters.map((c) => c.itemId), [
        'partial',
        'removed',
      ]);
      expect(
        fetchedChapters,
        unorderedEquals(['complete', 'partial', 'removed']),
      );
      expect(requests, [
        '/complete.png',
        '/partial.png',
        '/missing.png',
        '/removed.png',
      ]);

      requests.clear();
      fetchedChapters.clear();
      await http.runWithClient(
        download.retryMissingIllustrations,
        () => MockClient((request) async => image(request, retrying: true)),
      );
      expect(download.value.missingIllustrationChapters.map((c) => c.itemId), [
        'removed',
      ]);
      expect(requests, ['/missing.png', '/removed.png']);
      expect(fetchedChapters, isEmpty);
      expect(await store.read(bookId: 'book', chapterId: 'partial'), isNotNull);
      expect(
        await store.offlineIllustration(
          'book',
          'partial',
          'https://images.example.test/missing.png',
        ),
        png,
      );

      await store.clear(bookId: 'book');
      requests.clear();
      await http.runWithClient(
        download.retryMissingIllustrations,
        () => MockClient((request) async => image(request, retrying: true)),
      );
      expect(await store.cachedChapterIds('book'), isEmpty);
      expect(download.value.missingIllustrationChapters, isEmpty);
      expect(requests, isEmpty);
      expect(fetchedChapters, isEmpty);
    },
  );

  test('clearing one book removes only its offline illustrations', () async {
    final png = base64Decode(_png64);
    for (final book in ['book', 'other']) {
      await store.write(
        bookId: book,
        chapterId: 'chapter',
        title: '正文',
        text: '章节',
        pinned: true,
      );
      expect(
        await store.saveOfflineIllustration(book, 'chapter', _url, png),
        isTrue,
      );
    }
    await store.clear(bookId: 'book');
    expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isFalse,
    );
    expect(await store.offlineIllustration('other', 'chapter', _url), png);
  });

  test(
    'downloadChapterIllustration times out when send hangs before abort attaches',
    () async {
      final hanging = _HangingSendClient();
      addTearDown(hanging.close);
      await expectLater(
        downloadChapterIllustration(
          hanging,
          _url,
          timeout: const Duration(milliseconds: 120),
        ),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'downloadChapterIllustration times out on a real stalled body stream',
    () async {
      final savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = savedOverrides);

      final stall = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!stall.isCompleted) stall.complete();
        await server.close(force: true);
      });
      server.listen((request) async {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add([0x89, 0x50, 0x4e, 0x47]);
        await request.response.flush();
        await stall.future;
      });

      final client = http.Client();
      addTearDown(client.close);
      await expectLater(
        downloadChapterIllustration(
          client,
          'http://127.0.0.1:${server.port}/stalled.png',
          timeout: const Duration(seconds: 2),
          chunkTimeout: const Duration(milliseconds: 150),
        ),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'offline illustrations are counted separately from text stats and respect total budget',
    () async {
      final budgeted = ChapterCacheStore(maxOfflineImageBytes: 200);
      await budgeted.write(
        bookId: 'book',
        chapterId: 'chapter',
        title: '正文',
        text: '章节正文',
        pinned: true,
      );
      final textOnlyBytes = (await budgeted.stats(bookId: 'book')).byteCount;
      expect(textOnlyBytes, greaterThan(0));

      final imgA = Uint8List.fromList(List.filled(80, 1));
      final imgB = Uint8List.fromList(List.filled(150, 2));
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png',
          imgA,
        ),
        isTrue,
      );
      expect((await budgeted.stats(bookId: 'book')).byteCount, textOnlyBytes);
      expect((await budgeted.books()).single.stats.byteCount, textOnlyBytes);
      expect(
        (await budgeted.verifiedBooks()).single.stats.byteCount,
        textOnlyBytes,
      );

      // 插图字节不计入 stats，单独由 offlineIllustrationBytes 提供。
      expect(await budgeted.offlineIllustrationBytes(['book']), {'book': 80});

      // 80 + 150 > 200 budget -> rejected without overwriting existing bytes.
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/b.png',
          imgB,
        ),
        isFalse,
      );
      expect((await budgeted.stats(bookId: 'book')).byteCount, textOnlyBytes);

      expect(await budgeted.offlineIllustrationBytes(['book']), {'book': 80});

      expect(
        await budgeted.removeOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png',
        ),
        isTrue,
      );
      expect((await budgeted.stats(bookId: 'book')).byteCount, textOnlyBytes);
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/b.png',
          imgB,
        ),
        isTrue,
      );
      expect((await budgeted.stats(bookId: 'book')).byteCount, textOnlyBytes);
      expect(await budgeted.offlineIllustrationBytes(['book']), {'book': 150});
    },
  );

  test(
    'Windows missing HEIF decoder reports explicit extension hint on batch download',
    () async {
      const heicChannel = MethodChannel('fqapp/heic_images');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(heicChannel, (_) async {
        throw MissingPluginException('missing heif');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(heicChannel, null));

      final heifBytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // 'ftyp'
        0x68, 0x65, 0x69, 0x63, // 'heic'
        0x00, 0x00, 0x00, 0x00,
        0x6d, 0x69, 0x66, 0x31, // 'mif1'
        0x00, 0x00, 0x00, 0x00,
      ]);
      final download = ChapterDownload(
        cache: store,
        book: _book,
        loader: (_) async => ChapterContent(
          blocks: const [
            ChapterParagraph('测试正文'),
            ChapterImage(url: 'https://images.example.test/c.heic'),
          ],
        ).toCacheText(),
      );
      addTearDown(download.dispose);

      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () => MockClient((_) async => http.Response.bytes(heifBytes, 200)),
      );
      expect(download.value.completed, 1);
      expect(download.value.incompleteImages, 1);
      expect(download.value.message, contains('Microsoft Store'));
      expect(download.value.message, contains('HEIF'));
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'reopened whole-book sheet shows and retries missing illustrations',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      DetailDownloadPreferences.instance.resetForTest();
      addTearDown(DetailDownloadPreferences.instance.resetForTest);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 900);
      addTearDown(tester.view.reset);
      final png = base64Decode(_png64);
      final requests = <String>[];

      Future<void> openDetail() => tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            home: DetailPage(
              item: MediaItem(
                id: 'book',
                title: '离线插图测试',
                cover: '',
                author: '',
                badge: '',
                ep: '',
                kind: 'book',
              ),
              chapterCache: store,
              readerStore: MemoryReaderStore(),
              detailLoader: (id, {String tab = '小说'}) async => {},
              directoryLoader: (id, {String tab = '小说'}) async => [
                _book.chapters,
              ],
              chapterLoader: (_) async => ChapterContent(
                blocks: const [
                  ChapterParagraph('正文内容'),
                  ChapterImage(url: _url),
                ],
              ).toCacheText(),
            ),
          ),
        ),
      );

      Future<void> tapWithImageResponse(Finder button, int status) async {
        await tester.runAsync(() async {
          await http.runWithClient(
            () => tester.tap(button),
            () => MockClient((request) async {
              requests.add(request.url.toString());
              return http.Response.bytes(
                png,
                status,
                headers: {'content-type': 'image/png'},
              );
            }),
          );
        });
      }

      final downloadButton = find.byKey(const Key('detail_action_下载'));
      await openDetail();
      await tester.pumpAndSettle();
      await tester.tap(downloadButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('detail_download_with_illustrations')),
        findsNothing,
      );
      expect(find.text('整本下载（含插图）'), findsNothing);
      await tapWithImageResponse(
        find.byKey(const Key('detail_download_all')),
        404,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('detail_download_include_illustrations')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('detail_download_confirm_submit')));
      await tester.pump();
      await _waitFor(tester, () {
        final batch = WholeBookDownload.active;
        return batch != null &&
            !batch.value.running &&
            batch.value.missingIllustrationChapters.isNotEmpty;
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await openDetail();
      await tester.pumpAndSettle();
      await tester.tap(downloadButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看缺图章节（1）'));
      await tester.pumpAndSettle();
      final missing = find.byType(MissingIllustrationChapters);
      expect(
        find.descendant(of: missing, matching: find.text('正文')),
        findsOneWidget,
      );
      final retry = find.text('补下载缺图');
      await tester.ensureVisible(retry);
      await tapWithImageResponse(retry, 200);
      await _waitFor(tester, () => WholeBookDownload.active == null);
      final image = await tester.runAsync(
        () => store.offlineIllustration('book', 'chapter', _url),
      );
      expect(image, png);
      expect(requests, [_url, _url]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(Hive.close);
    },
  );

  for (final fullscreen in [false, true]) {
    final location = fullscreen ? 'fullscreen' : 'inline';
    testWidgets(
      'retrying a corrupt offline illustration drops it and fetches in $location',
      (tester) async {
        const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
        final messenger = tester.binding.defaultBinaryMessenger;
        final cacheRoot = Directory.systemTemp.createTempSync(
          'fqapp-offline-fallback-',
        );
        messenger.setMockMethodCallHandler(
          pathProvider,
          (_) async => cacheRoot.path,
        );
        addTearDown(() async {
          messenger.setMockMethodCallHandler(pathProvider, null);
          await cacheRoot.delete(recursive: true);
        });

        // CachedNetworkImageProvider keys omit the cache manager. Give each
        // route case its own URL so a previous case's decoded frame cannot
        // bypass this case's transport or make its recovery assertion pass.
        final sourceUrl = '$_url&recovery=$location';
        final renewedUrl = '$sourceUrl&x-expires=1&x-signature=rotated';
        final png = base64Decode(_png64);
        final broken = Uint8List.sublistView(png, 0, 11);
        var requests = 0;
        final transport = MockClient((request) async {
          expect(request.url.toString(), renewedUrl);
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        });
        addTearDown(transport.close);

        final cache = await tester.runAsync(() async {
          await store.write(
            bookId: 'book',
            chapterId: 'chapter',
            title: '正文',
            text: '章节',
            pinned: true,
          );
          expect(
            await store.saveOfflineIllustration(
              'book',
              'chapter',
              sourceUrl,
              broken,
            ),
            isTrue,
          );
          return PosterCache.withConfig(
            Config(
              'offline_fallback_images',
              repo: JsonCacheInfoRepository(
                path: '${cacheRoot.path}/index.json',
              ),
              fileService: HttpFileService(httpClient: transport),
            ),
          );
        });
        expect(cache, isNotNull);

        try {
          await tester.runAsync(
            () => tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: SizedBox(
                    width: 320,
                    height: 260,
                    child: ReaderDownloadedIllustration(
                      image: ChapterImage(url: renewedUrl),
                      scope: (
                        cache: store,
                        bookId: 'book',
                        chapterId: 'chapter',
                      ),
                      cacheManager: cache,
                    ),
                  ),
                ),
              ),
            ),
          );

          final retry = find.text('重试插图');
          final watch = Stopwatch()..start();
          while (retry.evaluate().isEmpty &&
              watch.elapsed < const Duration(seconds: 5)) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
          expect(retry, findsOneWidget);
          expect(requests, 0);

          if (fullscreen) {
            await tester.runAsync(() => tester.tap(find.text('插图加载失败')));
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('reader-illustration-viewer')),
              findsOneWidget,
            );
          }
          final retryButton = find.text('重试插图');
          await tester.runAsync(() => tester.tap(retryButton.last));
          final recoveredImage = fullscreen
              ? find.descendant(
                  of: find.byKey(const ValueKey('reader-illustration-viewer')),
                  matching: find.byType(RawImage),
                )
              : find.byType(RawImage);
          watch.reset();
          while (!tester
                  .widgetList<RawImage>(recoveredImage)
                  .any((raw) => raw.image != null) &&
              watch.elapsed < const Duration(seconds: 5)) {
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              // Pump in the real async zone so flutter_cache_manager's 10s
              // cleanup timer never lands in FakeAsync.
              await tester.pump();
            });
          }
          expect(
            tester
                .widgetList<RawImage>(recoveredImage)
                .any((raw) => raw.image != null),
            isTrue,
            reason:
                'requests=$requests, sources=${tester.widgetList<ReaderIllustration>(find.byType(ReaderIllustration)).map((w) => w.providerFactory == null ? "network" : "injected").toList()}, messages=${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
          );
          expect(requests, 1);
          expect(
            await tester.runAsync(
              () => store.offlineIllustration('book', 'chapter', renewedUrl),
            ),
            isNull,
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(
            () => cache!.dispose().timeout(const Duration(seconds: 10)),
          );
        }
      },
    );
  }

  for (final changeScope in [false, true]) {
    testWidgets(
      'old retry preserves a new offline image (scope=$changeScope)',
      (tester) async {
        // Create the completers in the real async zone: completing one while
        // runAsync awaits a FakeAsync-owned future would otherwise deadlock.
        final delayed = (await tester.runAsync(
          () async => _DelayedRemovalCache(),
        ))!;
        store = delayed;
        final png = base64Decode(_png64);
        final broken = Uint8List.sublistView(png, 0, 11);
        final nextChapter = changeScope ? 'next-chapter' : 'chapter';
        final nextUrl = changeScope
            ? _url
            : 'https://images.example.test/next.png';
        await tester.runAsync(() async {
          for (final chapter in {'chapter', nextChapter}) {
            await store.write(
              bookId: 'book',
              chapterId: chapter,
              title: chapter,
              text: '正文',
              pinned: true,
            );
          }
          await store.saveOfflineIllustration('book', 'chapter', _url, broken);
          await store.saveOfflineIllustration(
            'book',
            nextChapter,
            nextUrl,
            png,
          );
        });

        Future<void> showImage(String chapter, String url) => tester.runAsync(
          () => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 320,
                  height: 260,
                  child: ReaderDownloadedIllustration(
                    key: const ValueKey('reused-offline-image'),
                    image: ChapterImage(url: url),
                    scope: (cache: store, bookId: 'book', chapterId: chapter),
                  ),
                ),
              ),
            ),
          ),
        );

        try {
          await showImage('chapter', _url);
          await _waitFor(tester, () => find.text('重试插图').evaluate().isNotEmpty);
          await tester.runAsync(() => tester.tap(find.text('重试插图')));
          expect(delayed.removalStarted.isCompleted, isTrue);
          await showImage(nextChapter, nextUrl);
          await _expectPainted(tester, find.byType(RawImage));
          await tester.runAsync(() async {
            delayed.releaseRemoval.complete();
            await delayed.removalFinished.future.timeout(
              const Duration(seconds: 10),
            );
          });
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(
            tester
                .widget<ReaderIllustration>(find.byType(ReaderIllustration))
                .providerFactory,
            isNotNull,
          );
          expect(
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .any((raw) => raw.image != null),
            isTrue,
            reason:
                'The previous retry must not discard the current offline frame',
          );
          expect(
            await tester.runAsync(
              () => store.offlineIllustration('book', nextChapter, nextUrl),
            ),
            png,
          );
        } finally {
          await tester.runAsync(() async {
            if (!delayed.releaseRemoval.isCompleted) {
              delayed.releaseRemoval.complete();
            }
            if (delayed.removalStarted.isCompleted) {
              await delayed.removalFinished.future.timeout(
                const Duration(seconds: 10),
              );
            }
          });
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  }

  testWidgets(
    'offline Windows HEIF keeps cached bytes and reports HEIF diagnostics',
    (tester) async {
      const heicChannel = MethodChannel('fqapp/heic_images');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(heicChannel, (_) async {
        throw MissingPluginException('missing heif');
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(heicChannel, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final heifBytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // 'ftyp'
        0x68, 0x65, 0x69, 0x63, // 'heic'
        0x00, 0x00, 0x00, 0x00,
        0x6d, 0x69, 0x66, 0x31, // 'mif1'
        0x00, 0x00, 0x00, 0x00,
      ]);
      const heifUrl = 'https://images.example.test/offline.heic?x-expires=1';
      await tester.runAsync(() async {
        await store.write(
          bookId: 'book',
          chapterId: 'chapter',
          title: '正文',
          text: '章节',
          pinned: true,
        );
        expect(
          await store.saveOfflineIllustration(
            'book',
            'chapter',
            heifUrl,
            heifBytes,
          ),
          isTrue,
        );
      });

      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                height: 260,
                child: ReaderDownloadedIllustration(
                  image: const ChapterImage(url: heifUrl),
                  scope: (cache: store, bookId: 'book', chapterId: 'chapter'),
                ),
              ),
            ),
          ),
        ),
      );

      final retry = find.text('重试插图');
      final watch = Stopwatch()..start();
      while (retry.evaluate().isEmpty &&
          watch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(retry, findsOneWidget);

      await tester.runAsync(() => tester.tap(find.text('复制诊断')));
      watch.reset();
      while (find.text('已复制诊断').evaluate().isEmpty &&
          watch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(copied, contains('阶段：HEIF 解码'));
      expect(copied, contains('加载路径：Windows HEIF 通道'));
      expect(copied, contains('缓存：由图片提供器管理'));

      await tester.runAsync(() => tester.tap(retry));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(
        await tester.runAsync(
          () => store.offlineIllustration('book', 'chapter', heifUrl),
        ),
        heifBytes,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isWindows,
  );
}

class _DelayedRemovalCache extends ChapterCacheStore {
  final removalStarted = Completer<void>();
  final releaseRemoval = Completer<void>();
  final removalFinished = Completer<void>();

  @override
  Future<bool> removeOfflineIllustration(
    String bookId,
    String chapterId,
    String url,
  ) async {
    removalStarted.complete();
    await releaseRemoval.future;
    try {
      return await super.removeOfflineIllustration(bookId, chapterId, url);
    } finally {
      removalFinished.complete();
    }
  }
}

class _HangingSendClient extends http.BaseClient {
  final Completer<http.StreamedResponse> _never =
      Completer<http.StreamedResponse>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _never.future;
}

Future<void> _expectPainted(WidgetTester tester, Finder image) => _waitFor(
  tester,
  () => tester.widgetList<RawImage>(image).any((raw) => raw.image != null),
  reason: 'Expected a decoded frame in the offline reader',
);

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  String? reason,
}) async {
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue, reason: reason);
}

class _Disconnected extends HttpOverrides {
  _Disconnected(this.onAttempt);
  final void Function() onAttempt;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    onAttempt();
    throw const SocketException('offline');
  }
}
