import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/comic_download_store.dart';
import 'package:fqapp/services/comic_downloads.dart';
import 'package:fqapp/services/download_manager.dart';
import 'package:fqapp/services/download_resume_store.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/drama_downloader.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:hive_ce/hive.dart';

import 'support/fakes.dart';
import 'support/temp_dir.dart';

String _okChapter(String body) => ChapterContent.fromPlainText(
  body,
  illustrationsChecked: true,
).toCacheText();

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  tearDown(WholeBookDownload.resetForTest);

  group('ChapterDownload pause/resume/retry/cancel', () {
    test(
      'pause stops batch cleanly and resume finishes remaining chapters',
      () async {
        final cache = MemoryChapterCache();
        final chapters = [
          for (var i = 0; i < 4; i++)
            Chapter(itemId: 'c$i', title: '第${i + 1}章', volumeName: ''),
        ];
        final book = CachedBook(
          id: 'book-pr',
          title: '暂停恢复测试',
          chapters: chapters,
        );
        final gates = [for (var i = 0; i < 4; i++) Completer<String>()];
        final requested = <String>[];

        final download = ChapterDownload(
          cache: cache,
          book: book,
          loader: (chapter) {
            requested.add(chapter.itemId);
            final index = chapters.indexWhere(
              (c) => c.itemId == chapter.itemId,
            );
            return gates[index].future;
          },
        );

        final firstRun = download.start(startIndex: 0, count: 4, pin: true);
        gates[0].complete(_okChapter('第一章正文'));
        await _waitUntil(() => download.value.completed == 1);

        download.pause();

        expect(download.value.status, ChapterDownloadStatus.paused);
        expect(download.value.running, isFalse);
        expect(download.value.paused, isTrue);
        expect(download.value.completed, 1);
        expect(download.value.total, 4);
        expect(await cache.cachedChapterIds('book-pr'), {'c0'});

        // Complete pending gates from the old prefetch window — must not advance
        // state while paused, and allows firstRun to exit cleanly.
        gates[1].complete(_okChapter('第二章正文'));
        gates[2].complete(_okChapter('第三章正文'));
        gates[3].complete(_okChapter('第四章正文'));
        await firstRun;
        expect(download.value.completed, 1);
        expect(download.value.status, ChapterDownloadStatus.paused);

        // Resume continues from chapter index 1 without re-fetching c0.
        requested.clear();
        await download.resume();

        expect(download.value.status, ChapterDownloadStatus.completed);
        expect(download.value.isCompleted, isTrue);
        expect(download.value.completed, 4);
        expect(download.value.total, 4);
        expect(requested, isNot(contains('c0')));
        expect(await cache.cachedChapterIds('book-pr'), {
          'c0',
          'c1',
          'c2',
          'c3',
        });
      },
    );

    test(
      'failure records errorReason and retry recovers from failed chapter',
      () async {
        final cache = MemoryChapterCache();
        final chapters = [
          for (var i = 0; i < 3; i++)
            Chapter(itemId: 'f$i', title: '第${i + 1}章', volumeName: ''),
        ];
        final book = CachedBook(
          id: 'book-fail',
          title: '失败重试测试',
          chapters: chapters,
        );
        var failSecond = true;

        final download = ChapterDownload(
          cache: cache,
          book: book,
          loader: (chapter) async {
            if (chapter.itemId == 'f1' && failSecond) {
              throw TimeoutException('request timed out');
            }
            return _okChapter('正文 ${chapter.itemId}');
          },
        );

        await download.start(startIndex: 0, count: 3, pin: true);

        expect(download.value.status, ChapterDownloadStatus.failed);
        expect(download.value.failed, isTrue);
        expect(download.value.completed, 1);
        expect(download.value.total, 3);
        expect(download.value.errorReason, '请求超时');
        expect(download.value.message, contains('请求超时'));
        expect(await cache.cachedChapterIds('book-fail'), {'f0'});

        failSecond = false;
        await download.retry();

        expect(download.value.status, ChapterDownloadStatus.completed);
        expect(download.value.completed, 3);
        expect(download.value.total, 3);
        expect(download.value.errorReason, isNull);
        expect(await cache.cachedChapterIds('book-fail'), {'f0', 'f1', 'f2'});
      },
    );

    test(
      'WholeBookDownload exposes observable tasks and preserves completed/failed after release',
      () async {
        final cache = MemoryChapterCache();
        final chapters = [
          Chapter(itemId: 'w0', title: '第一章', volumeName: ''),
          Chapter(itemId: 'w1', title: '第二章', volumeName: ''),
        ];
        var notifications = 0;
        void onChange() => notifications++;
        WholeBookDownload.changes.addListener(onChange);
        addTearDown(() => WholeBookDownload.changes.removeListener(onChange));

        final batch = WholeBookDownload.start(
          cache: cache,
          book: CachedBook(id: 'wb-1', title: '整本任务', chapters: chapters),
          loader: (chapter) async => _okChapter('内容 ${chapter.itemId}'),
          startIndex: 0,
          count: 2,
        );

        await _waitUntil(() => batch.value.isCompleted);
        WholeBookDownload.release(batch);

        // Compatibility: active is cleared on release, while tasks retains the
        // completed record for the download management screen.
        expect(WholeBookDownload.active, isNull);
        expect(WholeBookDownload.tasks, hasLength(1));
        expect(WholeBookDownload.tasks.first.book.id, 'wb-1');
        expect(WholeBookDownload.tasks.first.value.isCompleted, isTrue);
        expect(notifications, greaterThan(0));

        WholeBookDownload.dismiss('wb-1');
        expect(WholeBookDownload.tasks, isEmpty);
      },
    );
  });

  group('DownloadManager aggregation and actions', () {
    test(
      'groups multi-unit tasks, excludes auto drama preload, sorts by status, and delegates actions',
      () async {
        final root = await Directory.systemTemp.createTemp('download-mgr-');
        Hive.init(root.path);
        // Registered first so LIFO addTearDown runs Hive.close() and temp-dir
        // removal only after every downloader has stopped and settled.
        addTearDown(() async {
          await Hive.close();
          await deleteTempDir(root);
        });

        final comicStore = ComicDownloadStore(
          directoryResolver: () async => root,
        );
        final comicGate = Completer<List<ComicImage>>();
        final comicDownloads = ComicDownloads(
          store: comicStore,
          imageLoader: (item, chapter, request) => comicGate.future,
        );
        addTearDown(() async {
          if (!comicGate.isCompleted) comicGate.complete(const []);
          await comicDownloads.clearAllAndWait();
        });
        final mangaItem = MediaItem(
          id: 'm1',
          title: '测试漫画',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'manga',
        );
        await comicDownloads.enqueue(mangaItem, [
          Chapter(itemId: 'mc1', title: '第1话', volumeName: ''),
          Chapter(itemId: 'mc2', title: '第2话', volumeName: ''),
        ]);

        final audioStore = HiveAudioDownloadStore(
          directoryResolver: () async => root,
        );
        await audioStore.warmUp();
        final audioDownloader = AudioDownloader(
          store: audioStore,
          resumeStore: DownloadResumeStore.memory(),
          resolve: (bookId, itemId, toneId) =>
              Future<AudioSource>.error(StateError('音频接口失败')),
        );
        addTearDown(() async {
          await audioDownloader.clearAllAndWait(removeStore: () async {});
        });
        await audioDownloader.enqueue(
          book: CachedAudioBook(
            bookId: 'a1',
            title: '测试听书',
            cover: '',
            toneId: 't1',
            chapters: [Chapter(itemId: 'ac1', title: '第1章', volumeName: '')],
          ),
          chapters: [Chapter(itemId: 'ac1', title: '第1章', volumeName: '')],
        );
        await _waitUntil(
          () =>
              audioDownloader.value.isNotEmpty &&
              audioDownloader.value.first.status == AudioDownloadStatus.failed,
        );

        final dramaStore = HiveDramaDownloadStore(
          directoryResolver: () async => root,
        );
        await dramaStore.warmUp();
        final dramaGate = Completer<EpisodeSource>();
        final dramaDownloader = DramaDownloader(
          store: dramaStore,
          resumeStore: DownloadResumeStore.memory(),
          resolve: (episode) => dramaGate.future,
        );
        addTearDown(() async {
          for (final snapshot in dramaDownloader.value) {
            unawaited(dramaDownloader.discard(snapshot.itemId));
          }
          if (!dramaGate.isCompleted) {
            dramaGate.future.ignore();
            dramaGate.completeError(StateError('test teardown'));
          }
          await dramaDownloader.clearAllAndWait(removeStore: () async {});
        });
        // Auto preload task should be hidden from manual download management.
        await dramaDownloader.enqueue(
          drama: CachedDrama(
            id: 'd-auto',
            title: '自动预缓存短剧',
            cover: '',
            kind: 'video',
            episodes: [
              Chapter(itemId: 'de-auto', title: '第1集', volumeName: ''),
            ],
          ),
          episodes: [Chapter(itemId: 'de-auto', title: '第1集', volumeName: '')],
          auto: true,
        );

        final novelCache = MemoryChapterCache();
        final novelDone = ChapterDownload(
          cache: novelCache,
          book: CachedBook(
            id: 'n1',
            title: '已完成小说',
            chapters: [Chapter(itemId: 'nc1', title: '第1章', volumeName: '')],
          ),
          loader: (chapter) async => _okChapter('正文'),
        );
        addTearDown(novelDone.cancelAndWait);
        await novelDone.start(startIndex: 0, count: 1, pin: true);

        final novelChanges = ValueNotifier<int>(0);
        final novelList = [novelDone];
        final manager = DownloadManager(
          audioDownloader: audioDownloader,
          dramaDownloader: dramaDownloader,
          comics: comicDownloads,
          includeGlobalNovels: false,
          novelTasks: () => novelList,
          novelChanges: novelChanges,
          onDismissNovel: (id) {
            novelList.removeWhere((d) => d.book.id == id);
            novelChanges.value++;
          },
          onClearFinishedNovels: () {
            novelList.clear();
            novelChanges.value++;
          },
        );

        final tasks = manager.tasks;
        // Auto-preloaded drama is excluded.
        expect(tasks.map((t) => t.id), [
          'manga:m1:fanqie',
          'audio:a1:t1',
          'book:n1',
        ]);
        // Sorted: downloading -> failed -> completed.
        expect(tasks[0].status, DownloadTaskStatus.downloading);
        expect(tasks[0].totalUnits, 2);
        expect(tasks[0].unitLabel, '话');
        expect(tasks[0].canPause, isTrue);
        expect(tasks[0].canCancel, isTrue);

        expect(tasks[1].status, DownloadTaskStatus.failed);
        expect(tasks[1].title, '测试听书');
        expect(tasks[1].subtitleMeta, '音色 t1');
        expect(tasks[1].errorMessage, contains('音频接口失败'));
        expect(tasks[1].canRetry, isTrue);

        expect(tasks[2].status, DownloadTaskStatus.completed);
        expect(tasks[2].title, '已完成小说');
        expect(tasks[2].canDismiss, isTrue);

        // Pause comic task.
        manager.pause(tasks[0]);
        final afterPause = manager.tasks.firstWhere(
          (t) => t.id == 'manga:m1:fanqie',
        );
        expect(afterPause.status, DownloadTaskStatus.paused);
        expect(afterPause.canResume, isTrue);

        // Cancel comic task removes pending items (resolve in-flight fake loader).
        comicGate.complete(const []);
        await manager.cancel(afterPause);
        expect(manager.tasks.any((t) => t.id == 'manga:m1:fanqie'), isFalse);

        // Clear finished removes failed audio & completed novel without deleting stores.
        manager.clearFinished();
        expect(manager.tasks, isEmpty);
      },
    );

    test(
      'cancelling a comic book stops in-flight chapters without starting queued ones',
      () async {
        final root = await Directory.systemTemp.createTemp('download-mgr-');
        Hive.init(root.path);
        addTearDown(() async {
          await Hive.close();
          await deleteTempDir(root);
        });

        final started = <String>[];
        final gates = {
          'c1': Completer<List<ComicImage>>(),
          'c2': Completer<List<ComicImage>>(),
          'c3': Completer<List<ComicImage>>(),
        };
        final comics = ComicDownloads(
          store: ComicDownloadStore(directoryResolver: () async => root),
          imageLoader: (item, chapter, request) {
            started.add(chapter.itemId);
            return gates[chapter.itemId]!.future;
          },
        );
        addTearDown(() async {
          for (final gate in gates.values) {
            if (!gate.isCompleted) gate.complete(const []);
          }
          await comics.clearAllAndWait();
        });

        final item = MediaItem(
          id: 'm-queue',
          title: '排队取消测试漫画',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'manga',
        );
        await comics.enqueue(item, [
          Chapter(itemId: 'c1', title: '第1话', volumeName: ''),
          Chapter(itemId: 'c2', title: '第2话', volumeName: ''),
          Chapter(itemId: 'c3', title: '第3话', volumeName: ''),
        ]);
        await _waitUntil(() => started.length == 2);

        final cancelFuture = comics.cancelPendingBook(item);
        gates['c1']!.complete(const []);
        gates['c2']!.complete(const []);
        await cancelFuture;

        expect(started, ['c1', 'c2']);
        expect(comics.value, isEmpty);
      },
    );
  });
}
