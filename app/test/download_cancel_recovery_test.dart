import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/download_manager.dart';
import 'package:fqapp/services/download_resume_store.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/drama_downloader.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:hive_ce/hive.dart';

import 'support/temp_dir.dart';

// Hold the commit after the last byte arrives, before the file is registered.
class _Journal extends DownloadResumeStore {
  _Journal() : super.memory();
  String? hold;
  DownloadResumeStage holdStage = DownloadResumeStage.ready;
  final blocked = Completer<void>();
  final release = Completer<void>();
  final settled = Completer<void>();

  @override
  Future<void> write(DownloadResumeEntry entry) async {
    if (entry.key.itemId == hold &&
        entry.stage == holdStage &&
        !blocked.isCompleted) {
      blocked.complete();
      await release.future;
    }
    await super.write(entry);
  }

  @override
  Future<void> remove(DownloadKey key) async {
    await super.remove(key);
    if (key.itemId == hold && !settled.isCompleted) settled.complete();
  }

  Future<void> whileBlocked(Future<void> Function() operation) async {
    await blocked.future.timeout(const Duration(seconds: 5));
    final result = operation();
    try {
      await Future.any([
        result,
        Future<void>.delayed(const Duration(milliseconds: 250)),
      ]);
    } finally {
      release.complete();
    }
    await result;
    await settled.future.timeout(const Duration(seconds: 5));
  }
}

class _Audio extends HiveAudioDownloadStore {
  _Audio(Directory root) : super(directoryResolver: () async => root);
  bool unavailable = false;
  Future<void> Function()? beforeRead;

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async {
    await beforeRead?.call();
    if (unavailable) throw const FileSystemException('catalogue unavailable');
    return super.isDownloaded(itemId, toneId: toneId);
  }
}

class _Video extends HiveDramaDownloadStore {
  _Video(Directory root) : super(directoryResolver: () async => root);
  bool unavailable = false;
  Future<void> Function()? beforeRead;

  Future<void> Function()? afterSnapshot;

  @override
  Future<List<CachedDramaSummary>> dramas() async {
    final result = await super.dramas();
    await afterSnapshot?.call();
    return result;
  }

  @override
  Future<bool> isDownloaded(String itemId) async {
    await beforeRead?.call();
    if (unavailable) throw const FileSystemException('catalogue unavailable');
    return super.isDownloaded(itemId);
  }
}

void main() {
  late _Audio audio;
  late _Video video;
  late _Journal journal;
  late AudioDownloader books;
  late DramaDownloader dramas;
  late DownloadManager manager;
  late CachedLibrary library;
  late int requests;
  Chapter chapter(String id) => Chapter(itemId: id, title: id, volumeName: '');
  final book = CachedAudioBook(
    bookId: 'book',
    title: 'book',
    cover: '',
    toneId: 'voice',
    chapters: [chapter('one'), chapter('two')],
  );
  Future<void> enqueueSeries(String id, {String kind = 'manju'}) async {
    final series = CachedDrama(
      id: id,
      title: id,
      cover: '',
      kind: kind,
      episodes: [chapter(id)],
    );
    await dramas.enqueue(drama: series, episodes: series.episodes);
  }

  Future<void> waitUntil(bool Function() ready) async {
    for (var i = 0; i < 500 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue, reason: 'requests=$requests');
  }

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('download-cancel-');
    Hive.init(dir.path);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await Hive.close();
      await deleteTempDir(dir);
    });
    requests = 0;
    server.listen((request) async {
      requests++;
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/media';
    audio = _Audio(dir);
    video = _Video(dir);
    await audio.warmUp();
    await video.warmUp();
    journal = _Journal();
    books = AudioDownloader(
      store: audio,
      resumeStore: journal,
      concurrency: 1,
      resolve: (_, id, tone) async =>
          AudioSource(itemId: id, toneId: tone, url: url, keyHex: ''),
    );
    dramas = DramaDownloader(
      store: video,
      resumeStore: journal,
      concurrency: 1,
      resolve: (_) async => EpisodeSource(url),
    );
    manager = DownloadManager(
      audioDownloader: books,
      dramaDownloader: dramas,
      includeGlobalNovels: false,
    );
    library = CachedLibrary(
      audio: audio,
      videos: video,
      audioDownloader: books,
      dramaDownloader: dramas,
      videoKinds: () => {},
    );
  });

  test('取消听书后整本删除，提交中的第二章不得重新出现', () async {
    final other = CachedAudioBook(
      bookId: book.bookId,
      title: book.title,
      cover: '',
      toneId: 'other',
      chapters: book.chapters,
    );
    await books.enqueue(book: other, chapters: [other.chapters.last]);
    await waitUntil(
      () => books.value.single.status == AudioDownloadStatus.completed,
    );
    journal.hold = 'two';
    await books.enqueue(book: book, chapters: book.chapters);
    await journal.whileBlocked(() async {
      expect(await audio.downloadedIds('book', toneId: 'voice'), {'one'});
      await manager.cancel(
        manager.tasks.singleWhere((t) => t.toneId == 'voice'),
      );
      await library.remove(
        CachedContent(
          item: MediaItem(
            id: 'book',
            title: 'book',
            kind: 'audio',
            cover: '',
            author: '',
            ep: '',
            badge: '',
          ),
          chapters: book.chapters,
          cachedIds: {'one'},
          bytes: 4,
          toneId: 'voice',
        ),
      );
    });
    expect(await audio.downloadedIds('book', toneId: 'voice'), isEmpty);
    expect(await audio.downloadedIds('book', toneId: 'other'), {'two'});
    expect(
      (await audio.directory()).listSync().whereType<File>().map(
        (f) => f.uri.pathSegments.last,
      ),
      ['two__other.m4a'],
    );
  });

  test('取消首集后清空漫剧分类，不应迟到写回', () async {
    await enqueueSeries('keep', kind: 'video');
    await waitUntil(
      () => dramas.value.single.status == DramaDownloadStatus.completed,
    );
    await enqueueSeries('other');
    await waitUntil(
      () =>
          dramas.value.every((t) => t.status == DramaDownloadStatus.completed),
    );
    journal.hold = 'pending';
    journal.holdStage = DownloadResumeStage.promoted;
    await enqueueSeries('pending');
    await journal.whileBlocked(() async {
      await manager.cancel(
        manager.tasks.singleWhere((task) => task.targetId == 'pending'),
      );
      expect(
        (await video.dramas()).map((s) => s.drama.id),
        unorderedEquals(['other', 'keep']),
      );
      await library.clearKind('manju');
    });
    expect((await video.dramas()).map((s) => s.drama.id), ['keep']);
    expect(
      (await video.directory()).listSync().whereType<File>().map(
        (f) => f.uri.pathSegments.last,
      ),
      ['keep.mp4'],
    );
  });

  test('清空漫剧期间首集刚好登记完成，清理时重新核对目录', () async {
    journal.hold = 'pending';
    await enqueueSeries('pending');
    await journal.blocked.future.timeout(const Duration(seconds: 5));
    await manager.cancel(manager.tasks.single);
    video.afterSnapshot = () async {
      video.afterSnapshot = null;
      journal.release.complete();
      await journal.settled.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(await video.isDownloaded('pending'), isTrue);
    };
    await library.clearKind('manju');
    expect(await video.isDownloaded('pending'), isFalse);
    expect((await video.directory()).listSync().whereType<File>(), isEmpty);
  });

  for (final isAudio in [true, false]) {
    final kind = isAudio ? '听书' : '漫剧';
    Future<void> enqueue() => isAudio
        ? books.enqueue(book: book, chapters: [book.chapters.first])
        : enqueueSeries('one');
    void setUnavailable(bool value) {
      audio.unavailable = video.unavailable = value;
    }

    Future<void> enqueuePaused() async {
      // Pause before the first request so that only cancellation reads the store.
      void pause() {
        if (manager.tasks.single.status == DownloadTaskStatus.waiting) {
          manager.pause(manager.tasks.single);
        }
      }

      manager.changes.addListener(pause);
      await enqueue();
      manager.changes.removeListener(pause);
      expect(manager.tasks.single.status, DownloadTaskStatus.paused);
    }

    Future<void> cancelWithReadFailure() async {
      await enqueuePaused();
      setUnavailable(true);
      await expectLater(
        manager.cancel(manager.tasks.single),
        throwsA(isA<FileSystemException>()),
      );
      expect(requests, 0);
    }

    test('$kind旧任务清理中立即重下，首次读失败后自动恢复', () async {
      await enqueuePaused();
      final started = Completer<void>();
      final release = Completer<void>();
      Future<void> failOnce() async {
        audio.beforeRead = video.beforeRead = null;
        started.complete();
        await release.future;
        throw const FileSystemException('temporary failure');
      }

      audio.beforeRead = video.beforeRead = failOnce;
      final cancellation = manager.cancel(manager.tasks.single);
      await started.future.timeout(const Duration(seconds: 5));
      try {
        await enqueue();
        expect(manager.tasks.single.status, DownloadTaskStatus.waiting);
        expect(requests, 0);
      } finally {
        release.complete();
      }
      await cancellation;
      await waitUntil(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(requests, 1);
    });

    test('$kind取消时存储查询出错，恢复后重下应能启动', () async {
      await cancelWithReadFailure();
      setUnavailable(false);
      await enqueue();
      await waitUntil(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(requests, 1);
    });

    test('$kind清理持续失败时允许重试，恢复前不发起下载', () async {
      await cancelWithReadFailure();
      await enqueue();
      await waitUntil(() => manager.tasks.single.canRetry);
      expect(requests, 0);
      setUnavailable(false);
      await manager.retry(manager.tasks.single);
      await waitUntil(
        () => manager.tasks.single.status == DownloadTaskStatus.completed,
      );
      expect(requests, 1);
    });
  }
}
