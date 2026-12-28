import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/comic_download_store.dart';
import 'package:fqapp/services/comic_downloads.dart';
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ComicDownloadStore store;

  final item = MediaItem(
    id: 'same-id',
    title: '漫画',
    cover: '',
    author: '',
    badge: '',
    ep: '',
    kind: 'manga',
    source: 'plugin-a',
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('comic-downloads-');
    store = ComicDownloadStore(directoryResolver: () async => root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> waitFor(FutureOr<bool> Function() condition) async {
    final stopwatch = Stopwatch()..start();
    while (!await condition()) {
      if (stopwatch.elapsed > const Duration(seconds: 3)) {
        throw StateError('Timed out waiting for comic download state');
      }
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
  }

  ComicDownloads downloads({
    required ComicImageLoader imageLoader,
    bool checkHeaders = false,
  }) => ComicDownloads(
    store: store,
    imageLoader: imageLoader,
    clientFactory: () => MockClient((request) async {
      if (checkHeaders) expect(request.headers['x-capability'], 'memory-only');
      return MockClient.pngResponse(request: request);
    }),
  );

  test(
    'persists verified page files, catalogue order, and source-scoped books',
    () async {
      final chapter = Chapter(
        itemId: 'chapter-1',
        title: '第一话',
        volumeName: '',
      );
      await store.saveCatalogue(item, [chapter]);
      final pages = await store.chapter(item, chapter.itemId);
      await pages.prepare(1, 'chapter-version');
      await pages.put(0, MockClient.pngResponse().bodyBytes);

      final reopened = await store.chapter(item, chapter.itemId);
      expect(reopened.complete, isTrue);
      expect(reopened.bytes, greaterThan(0));
      expect(reopened.images.single.localPath, endsWith('0.img'));
      expect((await store.summary(item))?.completed, {chapter.itemId});

      final otherSource = item.copyWith(source: 'plugin-b');
      expect(await store.summary(otherSource), isNull);
      final persistent = await root
          .list(recursive: true)
          .where((entry) => entry is File && entry.path.endsWith('.json'))
          .cast<File>()
          .map((file) => file.readAsString())
          .toList();
      final text = persistent.join('\n');
      expect(text, isNot(contains('http://')));
      expect(text, isNot(contains('x-capability')));
    },
  );

  test(
    'batches pages, retries failures, and keeps URL credentials out of disk',
    () async {
      final chapter = Chapter(
        itemId: 'chapter-2',
        title: '第二话',
        volumeName: '',
      );
      var attempts = 0;
      final engine = downloads(
        checkHeaders: true,
        imageLoader: (_, _, _) async {
          attempts++;
          if (attempts == 1) throw StateError('temporary network failure');
          return const [
            ComicImage(
              url:
                  'https://example.test/_session/private/page.png?signature=secret',
              headers: {'x-capability': 'memory-only'},
            ),
            ComicImage(
              url:
                  'https://example.test/_session/private/page-2.png?signature=secret',
              headers: {'x-capability': 'memory-only'},
            ),
          ];
        },
      );
      await engine.enqueue(item, [chapter]);
      await waitFor(
        () => engine.value.single.status == ComicDownloadStatus.failed,
      );
      expect(engine.value.single.error, contains('temporary network failure'));

      engine.resume(item, chapter);
      await waitFor(
        () => engine.value.single.status == ComicDownloadStatus.completed,
      );
      expect(engine.value.single.completedPages, 2);
      expect((await store.summary(item))?.completed, {chapter.itemId});

      final persistentFiles = await root
          .list(recursive: true)
          .where((entry) => entry is File && entry.path.endsWith('.json'))
          .cast<File>()
          .map((file) => file.readAsString())
          .toList();
      final persistentText = persistentFiles.join('\n');
      expect(persistentText, isNot(contains('_session')));
      expect(persistentText, isNot(contains('signature')));
      expect(persistentText, isNot(contains('x-capability')));
    },
  );

  test(
    'pausing preserves completed pages and resumes remaining pages',
    () async {
      final chapter = Chapter(
        itemId: 'chapter-3',
        title: '第三话',
        volumeName: '',
      );
      final secondPageStarted = Completer<void>();
      final secondPageGate = Completer<void>();
      var attempts = 0;
      var secondPageRequests = 0;
      final engine = ComicDownloads(
        store: store,
        imageLoader: (_, _, _) async {
          attempts++;
          return const [
            ComicImage(url: 'https://example.test/1.png'),
            ComicImage(url: 'https://example.test/2.png'),
          ];
        },
        clientFactory: () => MockClient((request) async {
          if (request.url.path.endsWith('2.png')) {
            secondPageRequests++;
            if (secondPageRequests == 1) {
              secondPageStarted.complete();
              await secondPageGate.future;
            }
          }
          return MockClient.pngResponse(request: request);
        }),
      );
      await engine.enqueue(item, [chapter]);
      await secondPageStarted.future;
      engine.pause(item, chapter);
      secondPageGate.complete();
      await waitFor(
        () => engine.value.single.status == ComicDownloadStatus.paused,
      );
      final pausedPages = await store.chapter(item, chapter.itemId);
      expect(pausedPages.has(0), isTrue);
      expect(pausedPages.has(1), isFalse);

      engine.resume(item, chapter);
      await waitFor(
        () => engine.value.single.status == ComicDownloadStatus.completed,
      );
      expect(attempts, 2);
      expect(secondPageRequests, 2);
      final completedPages = await store.chapter(item, chapter.itemId);
      expect(completedPages.has(0), isTrue);
      expect(completedPages.complete, isTrue);
    },
  );

  test('clearing cancels image lookup and prevents cache writeback', () async {
    final chapter = Chapter(itemId: 'chapter-4', title: '第四话', volumeName: '');
    final lookupStarted = Completer<void>();
    final engine = downloads(
      imageLoader: (_, _, request) {
        lookupStarted.complete();
        return request.whenCancelled.then((_) => throw StateError('cancelled'));
      },
    );
    await engine.enqueue(item, [chapter]);
    await waitFor(
      () => engine.value.single.status == ComicDownloadStatus.downloading,
    );
    await lookupStarted.future;

    final clearing = engine.removeBookAndWait(item);
    await clearing;

    expect(await store.summary(item), isNull);
    expect(engine.value, isEmpty);
  });

  test('cancel interrupts an in-flight chapter lookup', () async {
    final chapter = Chapter(itemId: 'chapter-5', title: '第五话', volumeName: '');
    final lookupStarted = Completer<void>();
    final engine = downloads(
      imageLoader: (_, _, request) {
        lookupStarted.complete();
        return request.whenCancelled.then((_) => throw StateError('cancelled'));
      },
    );
    await engine.enqueue(item, [chapter]);
    await lookupStarted.future;

    await engine.cancelAndWait(item, chapter);

    expect(engine.value, isEmpty);
    expect(await store.summary(item), isNull);
  });
}
