import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'audio_downloader.dart';
import 'audio_download_store.dart';
import 'chapter_download.dart';
import 'chapter_cache_store.dart';
import 'comic_downloads.dart';
import 'download_resume_store.dart';
import 'drama_downloader.dart';
import 'drama_download_store.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'shelf_store.dart';

/// A transient projection of the three existing stores, never a new cache log.
class CachedContent {
  const CachedContent({
    required this.item,
    required this.chapters,
    required this.cachedIds,
    required this.bytes,
    this.pinned = false,
    this.downloading = false,
    this.toneId,
    this.typeUnknown = false,
  });

  final MediaItem item;
  final List<Chapter> chapters;
  final Set<String> cachedIds;
  final int bytes;
  final bool pinned;
  final bool downloading;
  final String? toneId;
  final bool typeUnknown;

  String get key => item.kind == 'manga'
      ? '${item.kind}:${item.id}:${item.source}'
      : '${item.kind}:${item.id}:${toneId ?? ''}';
  String get progress =>
      '${cachedIds.length} ${isVideoKind(item.kind)
          ? '集'
          : item.kind == 'manga'
          ? '话'
          : '章'}';
  int get firstCachedIndex =>
      chapters.indexWhere((chapter) => cachedIds.contains(chapter.itemId));
}

class CachedLibrarySnapshot {
  const CachedLibrarySnapshot(this.entries, {this.failedKinds = const {}});
  final List<CachedContent> entries;
  final Set<String> failedKinds;
  int get bytes => entries.fold(0, (sum, entry) => sum + entry.bytes);
}

class CachedLibrary {
  CachedLibrary({
    ChapterCacheStore? novels,
    DramaDownloadStore? videos,
    HiveAudioDownloadStore? audio,
    AudioDownloader? audioDownloader,
    DramaDownloader? dramaDownloader,
    ComicDownloads? comics,
    Map<String, String> Function()? videoKinds,
  }) : novels = novels ?? ChapterCacheStore.instance,
       videos = videos ?? HiveDramaDownloadStore.instance,
       audio = audio ?? HiveAudioDownloadStore.instance,
       audioDownloader =
           audioDownloader ??
           (audio == null
               ? AudioDownloader.instance
               : AudioDownloader(
                   store: audio,
                   resumeStore: DownloadResumeStore.memory(),
                 )),
       dramaDownloader =
           dramaDownloader ??
           (videos == null
               ? DramaDownloader.instance
               : DramaDownloader(
                   store: videos,
                   resumeStore: DownloadResumeStore.memory(),
                 )),
       comics = comics ?? ComicDownloads.instance,
       _videoKinds = videoKinds ?? _savedVideoKinds;

  final ChapterCacheStore novels;
  final DramaDownloadStore videos;
  final HiveAudioDownloadStore audio;
  final AudioDownloader audioDownloader;
  final DramaDownloader dramaDownloader;
  final ComicDownloads comics;
  final Map<String, String> Function() _videoKinds;

  late final Listenable changes = Listenable.merge([
    novels.changes,
    videos.changes,
    audio.changes,
    comics.inventoryChanges,
  ]);

  static Map<String, String> _savedVideoKinds() {
    final evidence = <String, Set<String>>{};
    void add(String id, String kind) {
      if (isVideoKind(kind)) (evidence[id] ??= {}).add(kind);
    }

    for (final row in LibraryStore.instance.historySnapshot()) {
      add(historyContentId(row), row['kind']?.toString() ?? '');
    }
    for (final record in ShelfStore.instance.records()) {
      add(record.item.seriesId ?? record.item.id, record.item.kind);
    }
    return {
      for (final entry in evidence.entries)
        if (entry.value.length == 1) entry.key: entry.value.single,
    };
  }

  static MediaItem _item(String id, String title, String cover, String kind) =>
      MediaItem(
        id: id,
        title: title,
        cover: cover,
        author: '',
        badge: '',
        ep: '',
        kind: kind,
      );

  /// Missing/truncated media is removed through its original owner. In-flight
  /// `.part` files and recovery journals are deliberately not playable entries.
  Future<CachedLibrarySnapshot> load() async {
    final entries = <CachedContent>[];
    final failedKinds = <String>{};
    try {
      entries.addAll(await _novels());
    } catch (_) {
      failedKinds.add('小说');
    }
    try {
      entries.addAll(await _comics());
    } catch (_) {
      failedKinds.add('漫画');
    }
    try {
      entries.addAll(await _videos());
    } catch (_) {
      failedKinds.add('短剧/漫剧');
    }
    try {
      entries.addAll(await _audio());
    } catch (_) {
      failedKinds.add('听书');
    }
    return CachedLibrarySnapshot(
      List.unmodifiable(entries),
      failedKinds: Set.unmodifiable(failedKinds),
    );
  }

  Future<List<CachedContent>> _novels() async {
    final entries = <CachedContent>[];
    final summaries = await novels.verifiedBooks();
    if (summaries.isEmpty) return entries;
    Map<String, int> imageBytes = const {};
    try {
      imageBytes = await novels.offlineIllustrationBytes(
        summaries.map((summary) => summary.book.id),
      );
    } catch (_) {
      // Keep readable chapter inventory visible if the image index is damaged.
    }
    for (final summary in summaries) {
      entries.add(
        CachedContent(
          item: _item(
            summary.book.id,
            summary.book.title,
            summary.book.cover,
            'book',
          ),
          chapters: summary.book.chapters,
          cachedIds:
              summary.verifiedChapterIds ??
              await novels.cachedChapterIds(summary.book.id),
          bytes: summary.stats.byteCount + (imageBytes[summary.book.id] ?? 0),
          pinned: summary.pinned,
          downloading:
              WholeBookDownload.taskForBook(summary.book.id)?.value.running ??
              false,
        ),
      );
    }
    return entries;
  }

  Future<List<CachedContent>> _videos() async {
    final entries = <CachedContent>[];
    final kinds = _videoKinds();
    final downloader = dramaDownloader;
    for (final summary in await videos.dramas()) {
      final valid = <CachedEpisode>[];
      var bytes = 0;
      for (final episode in summary.episodes) {
        final size = await _fileBytes(episode.filePath, episode.bytes);
        if (size == null) {
          await videos.removeEpisode(episode.itemId);
        } else {
          valid.add(episode);
          bytes += size;
        }
      }
      if (valid.isEmpty) continue;
      final drama = summary.drama;
      final kind = drama.kind ?? kinds[drama.id];
      entries.add(
        CachedContent(
          item: _item(drama.id, drama.title, drama.cover, kind ?? 'video'),
          chapters: _withMissingChapters(drama.episodes, [
            for (final e in valid)
              Chapter(
                itemId: e.itemId,
                title: e.title,
                volumeName: '',
                hasKnownIndex: false,
              ),
          ]),
          cachedIds: {for (final e in valid) e.itemId},
          bytes: bytes,
          downloading: downloader
              .tasksFor(drama.id)
              .any((task) => task.status == DramaDownloadStatus.downloading),
          typeUnknown: kind == null,
        ),
      );
    }
    return entries;
  }

  Future<List<CachedContent>> _audio() async {
    final entries = <CachedContent>[];
    final downloader = audioDownloader;
    for (final summary in await audio.books()) {
      final valid = <CachedAudioChapter>[];
      var bytes = 0;
      for (final chapter in summary.chapters) {
        final size = await _fileBytes(chapter.filePath, chapter.bytes);
        if (size == null) {
          await audio.removeChapter(chapter.itemId, toneId: chapter.toneId);
        } else {
          valid.add(chapter);
          bytes += size;
        }
      }
      if (valid.isEmpty) continue;
      final book = summary.book;
      entries.add(
        CachedContent(
          item: _item(book.bookId, book.title, book.cover, 'audio'),
          chapters: _withMissingChapters(book.chapters, [
            for (final c in valid)
              Chapter(itemId: c.itemId, title: c.title, volumeName: ''),
          ]),
          cachedIds: {for (final c in valid) c.itemId},
          bytes: bytes,
          toneId: book.toneId,
          downloading: downloader.value.any(
            (task) =>
                task.bookId == book.bookId &&
                task.toneId == book.toneId &&
                task.status == AudioDownloadStatus.downloading,
          ),
        ),
      );
    }
    return entries;
  }

  Future<List<CachedContent>> _comics() async {
    final entries = <CachedContent>[];
    for (final summary in await comics.store.summaries()) {
      if (summary.bytes <= 0) continue;
      entries.add(
        CachedContent(
          item: summary.item,
          chapters: summary.chapters,
          cachedIds: summary.completed,
          bytes: summary.bytes,
          downloading: comics.value.any(
            (task) =>
                task.item.id == summary.item.id &&
                task.item.source == summary.item.source &&
                task.status == ComicDownloadStatus.downloading,
          ),
        ),
      );
    }
    return entries;
  }

  static List<Chapter> _withMissingChapters(
    List<Chapter> saved,
    List<Chapter> cached,
  ) {
    final known = saved.map((c) => c.itemId).toSet();
    return [...saved, ...cached.where((c) => !known.contains(c.itemId))];
  }

  static Future<int?> _fileBytes(String path, int expected) async {
    try {
      final stat = await File(path).stat();
      return stat.type == FileSystemEntityType.file &&
              expected > 0 &&
              stat.size == expected
          ? stat.size
          : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> remove(CachedContent entry) async {
    switch (entry.item.kind) {
      case 'manga':
        await comics.removeBookAndWait(entry.item);
        return;
      case 'book':
        await WholeBookDownload.cancelAndWaitForBook(entry.item.id);
        await novels.clear(bookId: entry.item.id);
        return;
      case 'audio':
        final downloader = audioDownloader;
        await downloader.removeBookAndWait(
          bookId: entry.item.id,
          toneId: entry.toneId!,
          itemIds: entry.cachedIds,
          removeStore: () =>
              audio.removeBook(entry.item.id, toneId: entry.toneId!),
        );
        return;
      default:
        final downloader = dramaDownloader;
        await downloader.removeSeriesAndWait(
          itemIdsBySeries: {entry.item.id: entry.cachedIds},
          removeStore: () => videos.removeDrama(entry.item.id),
        );
        return;
    }
  }

  Future<void> clearKind(String kind) async {
    if (kind == 'manga') {
      await comics.clearKindAndWait();
      return;
    }
    if (kind == 'book') {
      await WholeBookDownload.cancelAndClearAll();
      await novels.clear();
      return;
    }
    if (kind == 'audio') {
      final downloader = audioDownloader;
      await downloader.clearAllAndWait(
        removeStore: () async {
          final summaries = await audio.books();
          for (final summary in summaries) {
            await audio.removeBook(
              summary.book.bookId,
              toneId: summary.book.toneId,
            );
          }
        },
      );
      return;
    }
    if (kind == 'video' || kind == 'manju') {
      final summaries = await videos.dramas();
      final kinds = _videoKinds();
      bool matches(CachedDrama drama) =>
          (drama.kind ?? kinds[drama.id] ?? 'video') == kind;
      final downloader = dramaDownloader;
      await downloader.clearKindAndWait(
        matches: matches,
        itemIdsBySeries: {
          for (final summary in summaries)
            if (matches(summary.drama))
              summary.drama.id: summary.episodes.map(
                (episode) => episode.itemId,
              ),
        },
        removeStore: () async {
          // A commit may finish between reading the inventory and draining
          // the runs. Remove records from the settled inventory as well.
          for (final summary in await videos.dramas()) {
            if (matches(summary.drama)) {
              await videos.removeDrama(summary.drama.id);
            }
          }
        },
      );
    }
  }

  Future<void> clearAll() async {
    await WholeBookDownload.cancelAndClearAll();
    final audioClear = audioDownloader.clearAllAndWait(
      removeStore: () async {
        final summaries = await audio.books();
        for (final summary in summaries) {
          await audio.removeBook(
            summary.book.bookId,
            toneId: summary.book.toneId,
          );
        }
      },
    );
    final videoClear = dramaDownloader.clearAllAndWait(
      removeStore: () async {
        final summaries = await videos.dramas();
        for (final summary in summaries) {
          await videos.removeDrama(summary.drama.id);
        }
      },
    );
    final comicClear = comics.clearAllAndWait();
    await Future.wait([audioClear, videoClear, comicClear, novels.clear()]);
  }
}
