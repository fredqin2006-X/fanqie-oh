import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'audio_downloader.dart';
import 'cached_library.dart';
import 'chapter_cache_store.dart';
import 'chapter_download.dart';
import 'comic_downloads.dart';
import 'drama_downloader.dart';

/// Unified status of a grouped download task in the download manager UI.
enum DownloadTaskStatus { waiting, downloading, paused, completed, failed }

/// Backing downloader source for a [DownloadTaskItem].
enum DownloadTaskSource { novel, comic, audio, drama }

/// Immutable snapshot of one grouped work in the download management screen.
@immutable
class DownloadTaskItem {
  const DownloadTaskItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.cover,
    required this.cachedContentKey,
    required this.status,
    required this.completedUnits,
    required this.totalUnits,
    required this.unitLabel,
    required this.detailText,
    this.subtitleMeta,
    this.progress,
    this.failedUnits = 0,
    this.errorMessage,
    this.canPause = false,
    this.canResume = false,
    this.canRetry = false,
    this.canCancel = false,
    this.canDismiss = false,
    this.retryLabel = '重试',
    this.source = DownloadTaskSource.novel,
    this.targetId = '',
    this.toneId,
    this.comicItem,
  });

  final String id;
  final String kind;
  final String title;
  final String cover;

  /// Matches [CachedContent.key] so completed items can open their cached entry.
  final String cachedContentKey;
  final String? subtitleMeta;
  final DownloadTaskStatus status;
  final int completedUnits;
  final int totalUnits;
  final String unitLabel;
  final double? progress;
  final int failedUnits;
  final String detailText;
  final String? errorMessage;
  final bool canPause;
  final bool canResume;
  final bool canRetry;
  final bool canCancel;
  final bool canDismiss;
  final String retryLabel;

  final DownloadTaskSource source;
  final String targetId;
  final String? toneId;
  final MediaItem? comicItem;

  int? get percent =>
      progress == null ? null : (progress! * 100).round().clamp(0, 100);

  bool get isActive =>
      status == DownloadTaskStatus.downloading ||
      status == DownloadTaskStatus.waiting;

  bool get isTerminal =>
      status == DownloadTaskStatus.completed ||
      status == DownloadTaskStatus.failed;

  String get statusText => switch (status) {
    DownloadTaskStatus.waiting => '排队中',
    DownloadTaskStatus.downloading => '下载中',
    DownloadTaskStatus.paused => '已暂停',
    DownloadTaskStatus.completed => '已完成',
    DownloadTaskStatus.failed => '下载失败',
  };

  String get kindLabel => switch (kind) {
    'book' => '小说',
    'manga' => '漫画',
    'audio' => '听书',
    'manju' => '漫剧',
    'video' => '短剧',
    _ => '内容',
  };
}

/// Aggregates live download tasks across novel, comic, audio, and drama
/// downloaders into work-level entries with unified pause/resume/cancel/retry.
class DownloadManager {
  DownloadManager({
    AudioDownloader? audioDownloader,
    DramaDownloader? dramaDownloader,
    ComicDownloads? comics,
    bool includeGlobalNovels = true,
    List<ChapterDownload> Function()? novelTasks,
    Listenable? novelChanges,
    void Function(String bookId)? onPauseNovel,
    Future<void> Function(String bookId)? onResumeNovel,
    Future<void> Function(String bookId)? onRetryNovel,
    Future<void> Function(String bookId)? onCancelNovel,
    void Function(String bookId)? onDismissNovel,
    VoidCallback? onClearFinishedNovels,
  }) : audioDownloader = audioDownloader ?? AudioDownloader.instance,
       dramaDownloader = dramaDownloader ?? DramaDownloader.instance,
       comics = comics ?? ComicDownloads.instance,
       _novelTasks =
           novelTasks ??
           (includeGlobalNovels ? _globalNovelTasks : _emptyNovelTasks),
       _novelChanges =
           novelChanges ??
           (includeGlobalNovels ? WholeBookDownload.changes : null),
       _onPauseNovel =
           onPauseNovel ??
           (includeGlobalNovels ? WholeBookDownload.pause : _noopNovelAction),
       _onResumeNovel =
           onResumeNovel ??
           (includeGlobalNovels
               ? WholeBookDownload.resume
               : _noopAsyncNovelAction),
       _onRetryNovel =
           onRetryNovel ??
           (includeGlobalNovels
               ? WholeBookDownload.retry
               : _noopAsyncNovelAction),
       _onCancelNovel =
           onCancelNovel ??
           (includeGlobalNovels
               ? WholeBookDownload.cancel
               : _noopAsyncNovelAction),
       _onDismissNovel =
           onDismissNovel ??
           (includeGlobalNovels ? WholeBookDownload.dismiss : _noopNovelAction),
       _onClearFinishedNovels =
           onClearFinishedNovels ??
           (includeGlobalNovels ? WholeBookDownload.clearFinished : _noopVoid);

  /// Creates a manager bound to [library]'s downloaders.
  ///
  /// Only attaches to global [WholeBookDownload] when [library] uses the
  /// production [ChapterCacheStore.instance], preventing static test state
  /// from leaking into isolated widget tests.
  factory DownloadManager.fromLibrary(CachedLibrary library) => DownloadManager(
    audioDownloader: library.audioDownloader,
    dramaDownloader: library.dramaDownloader,
    comics: library.comics,
    includeGlobalNovels: identical(library.novels, ChapterCacheStore.instance),
  );

  final AudioDownloader audioDownloader;
  final DramaDownloader dramaDownloader;
  final ComicDownloads comics;
  final List<ChapterDownload> Function() _novelTasks;
  final Listenable? _novelChanges;
  final void Function(String bookId) _onPauseNovel;
  final Future<void> Function(String bookId) _onResumeNovel;
  final Future<void> Function(String bookId) _onRetryNovel;
  final Future<void> Function(String bookId) _onCancelNovel;
  final void Function(String bookId) _onDismissNovel;
  final VoidCallback _onClearFinishedNovels;

  static List<ChapterDownload> _globalNovelTasks() => WholeBookDownload.tasks;
  static List<ChapterDownload> _emptyNovelTasks() => const [];
  static void _noopNovelAction(String _) {}
  static Future<void> _noopAsyncNovelAction(String _) async {}
  static void _noopVoid() {}

  late final Listenable changes = Listenable.merge([
    ?_novelChanges,
    audioDownloader,
    dramaDownloader,
    comics,
  ]);

  List<DownloadTaskItem> get tasks {
    final items = <DownloadTaskItem>[
      ..._buildNovelTasks(),
      ..._buildComicTasks(),
      ..._buildAudioTasks(),
      ..._buildDramaTasks(),
    ];
    items.sort((a, b) => _sortRank(a.status).compareTo(_sortRank(b.status)));
    return List.unmodifiable(items);
  }

  static int _sortRank(DownloadTaskStatus status) => switch (status) {
    DownloadTaskStatus.downloading => 0,
    DownloadTaskStatus.waiting => 1,
    DownloadTaskStatus.paused => 2,
    DownloadTaskStatus.failed => 3,
    DownloadTaskStatus.completed => 4,
  };

  List<DownloadTaskItem> _buildNovelTasks() {
    final result = <DownloadTaskItem>[];
    for (final download in _novelTasks()) {
      final state = download.value;
      if (state.status == ChapterDownloadStatus.idle ||
          state.status == ChapterDownloadStatus.cancelled) {
        continue;
      }
      final status = switch (state.status) {
        ChapterDownloadStatus.downloading => DownloadTaskStatus.downloading,
        ChapterDownloadStatus.paused => DownloadTaskStatus.paused,
        ChapterDownloadStatus.failed => DownloadTaskStatus.failed,
        ChapterDownloadStatus.completed => DownloadTaskStatus.completed,
        ChapterDownloadStatus.idle ||
        ChapterDownloadStatus.cancelled => DownloadTaskStatus.completed,
      };
      final progress = state.total > 0
          ? state.fraction.clamp(0.0, 1.0)
          : (status == DownloadTaskStatus.completed ? 1.0 : 0.0);
      final missingImages = state.missingIllustrationChapters.length;
      final detailText = switch (status) {
        DownloadTaskStatus.downloading =>
          state.total > 0 ? '已下 ${state.completed}/${state.total} 章' : '准备下载…',
        DownloadTaskStatus.waiting =>
          '排队中 · ${state.completed}/${state.total} 章',
        DownloadTaskStatus.paused =>
          '已暂停 · 已下 ${state.completed}/${state.total} 章',
        DownloadTaskStatus.completed =>
          missingImages > 0
              ? '已保存 ${state.completed} 章正文，其中 $missingImages 章插图未下载完，可补下重试'
              : (state.message ?? '下载完成 · 共 ${state.completed} 章，可离线阅读'),
        DownloadTaskStatus.failed =>
          '已保存 ${state.completed}/${state.total} 章，可点击重试继续下载',
      };
      result.add(
        DownloadTaskItem(
          id: 'book:${download.book.id}',
          kind: 'book',
          title: download.book.title,
          cover: download.book.cover,
          cachedContentKey: 'book:${download.book.id}:',
          subtitleMeta: download.includeIllustrations ? '含插图' : null,
          status: status,
          completedUnits: state.completed,
          totalUnits: state.total,
          unitLabel: '章',
          progress: progress,
          errorMessage: status == DownloadTaskStatus.failed
              ? _friendlyErrorText(
                  state.errorReason ?? state.message ?? '下载中断，请检查网络后重试',
                )
              : null,
          detailText: detailText,
          canPause: status == DownloadTaskStatus.downloading,
          canResume: status == DownloadTaskStatus.paused,
          canRetry:
              status == DownloadTaskStatus.failed ||
              (status == DownloadTaskStatus.completed && missingImages > 0),
          canCancel:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.paused,
          canDismiss:
              status == DownloadTaskStatus.completed ||
              status == DownloadTaskStatus.failed,
          retryLabel:
              status == DownloadTaskStatus.completed && missingImages > 0
              ? '补下插图'
              : '重试',
          source: DownloadTaskSource.novel,
          targetId: download.book.id,
        ),
      );
    }
    return result;
  }

  List<DownloadTaskItem> _buildComicTasks() {
    final grouped = <String, List<ComicDownloadTask>>{};
    for (final task in comics.value) {
      if (task.status == ComicDownloadStatus.cancelled) continue;
      final key = '${task.item.id}:${task.item.source}';
      (grouped[key] ??= []).add(task);
    }
    final result = <DownloadTaskItem>[];
    for (final entry in grouped.entries) {
      final list = entry.value;
      final item = list.first.item;
      final completed = list
          .where((t) => t.status == ComicDownloadStatus.completed)
          .length;
      final failedList = list
          .where((t) => t.status == ComicDownloadStatus.failed)
          .toList(growable: false);
      final downloading = list
          .where((t) => t.status == ComicDownloadStatus.downloading)
          .toList(growable: false);
      final waiting = list
          .where((t) => t.status == ComicDownloadStatus.waiting)
          .length;
      final paused = list
          .where((t) => t.status == ComicDownloadStatus.paused)
          .length;

      final DownloadTaskStatus status;
      if (downloading.isNotEmpty) {
        status = DownloadTaskStatus.downloading;
      } else if (waiting > 0) {
        status = DownloadTaskStatus.waiting;
      } else if (paused > 0) {
        status = DownloadTaskStatus.paused;
      } else if (failedList.isNotEmpty) {
        status = DownloadTaskStatus.failed;
      } else {
        status = DownloadTaskStatus.completed;
      }

      var partialUnits = completed.toDouble();
      for (final t in list) {
        if (t.status == ComicDownloadStatus.completed) continue;
        final pages = t.totalPages;
        if (pages != null && pages > 0) {
          partialUnits += (t.completedPages / pages).clamp(0.0, 1.0);
        }
      }
      final progress = list.isEmpty
          ? 0.0
          : (partialUnits / list.length).clamp(0.0, 1.0);
      final firstError = failedList
          .map((t) => t.error)
          .whereType<String>()
          .firstWhere((e) => e.trim().isNotEmpty, orElse: () => '');

      final detailText = switch (status) {
        DownloadTaskStatus.downloading => '已下 $completed/${list.length} 话',
        DownloadTaskStatus.waiting => '排队中 · 已下 $completed/${list.length} 话',
        DownloadTaskStatus.paused => '已暂停 · 已下 $completed/${list.length} 话',
        DownloadTaskStatus.completed => '下载完成 · 共 ${list.length} 话，可离线阅读',
        DownloadTaskStatus.failed =>
          '已完成 $completed/${list.length} 话，${failedList.length} 话下载失败',
      };

      result.add(
        DownloadTaskItem(
          id: 'manga:${item.id}:${item.source}',
          kind: 'manga',
          title: item.title,
          cover: item.cover,
          cachedContentKey: 'manga:${item.id}:${item.source}',
          status: status,
          completedUnits: completed,
          totalUnits: list.length,
          unitLabel: '话',
          progress: progress,
          failedUnits: failedList.length,
          detailText: detailText,
          errorMessage: status == DownloadTaskStatus.failed
              ? (firstError.isNotEmpty
                    ? _friendlyErrorText(firstError)
                    : '部分章节下载失败，请检查网络后重试')
              : null,
          canPause:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting,
          canResume: status == DownloadTaskStatus.paused,
          canRetry: status == DownloadTaskStatus.failed,
          canCancel:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting ||
              status == DownloadTaskStatus.paused,
          canDismiss:
              status == DownloadTaskStatus.completed ||
              status == DownloadTaskStatus.failed,
          source: DownloadTaskSource.comic,
          targetId: item.id,
          comicItem: item,
        ),
      );
    }
    return result;
  }

  List<DownloadTaskItem> _buildAudioTasks() {
    final grouped = <String, List<AudioDownloadTask>>{};
    for (final task in audioDownloader.value) {
      final key = '${task.bookId}:${task.toneId}';
      (grouped[key] ??= []).add(task);
    }
    final result = <DownloadTaskItem>[];
    for (final entry in grouped.entries) {
      final list = entry.value;
      final first = list.first;
      final completed = list
          .where((t) => t.status == AudioDownloadStatus.completed)
          .length;
      final failedList = list
          .where((t) => t.status == AudioDownloadStatus.failed)
          .toList(growable: false);
      final downloading = list
          .where((t) => t.status == AudioDownloadStatus.downloading)
          .length;
      final waiting = list
          .where((t) => t.status == AudioDownloadStatus.waiting)
          .length;
      final pausedList = list
          .where((t) => t.status == AudioDownloadStatus.paused)
          .toList(growable: false);

      final DownloadTaskStatus status;
      if (downloading > 0) {
        status = DownloadTaskStatus.downloading;
      } else if (waiting > 0) {
        status = DownloadTaskStatus.waiting;
      } else if (pausedList.isNotEmpty) {
        status = DownloadTaskStatus.paused;
      } else if (failedList.isNotEmpty) {
        status = DownloadTaskStatus.failed;
      } else {
        status = DownloadTaskStatus.completed;
      }

      var partialUnits = completed.toDouble();
      for (final t in list) {
        if (t.status == AudioDownloadStatus.completed) continue;
        partialUnits += t.progress ?? 0.0;
      }
      final progress = list.isEmpty
          ? 0.0
          : (partialUnits / list.length).clamp(0.0, 1.0);
      final firstError = failedList
          .map((t) => t.error)
          .whereType<String>()
          .firstWhere((e) => e.trim().isNotEmpty, orElse: () => '');
      final pauseReason = pausedList
          .map((t) => t.error)
          .whereType<String>()
          .firstWhere((e) => e.trim().isNotEmpty, orElse: () => '');
      final title = first.bookTitle.isNotEmpty ? first.bookTitle : first.title;

      final detailText = switch (status) {
        DownloadTaskStatus.downloading => '已下 $completed/${list.length} 章',
        DownloadTaskStatus.waiting => '排队中 · 已下 $completed/${list.length} 章',
        DownloadTaskStatus.paused => '已暂停 · 已下 $completed/${list.length} 章',
        DownloadTaskStatus.completed => '下载完成 · 共 ${list.length} 章，可离线收听',
        DownloadTaskStatus.failed =>
          '已完成 $completed/${list.length} 章，${failedList.length} 章下载失败',
      };

      result.add(
        DownloadTaskItem(
          id: 'audio:${first.bookId}:${first.toneId}',
          kind: 'audio',
          title: title,
          cover: first.cover,
          cachedContentKey: 'audio:${first.bookId}:${first.toneId}',
          subtitleMeta: first.toneId.isNotEmpty ? '音色 ${first.toneId}' : null,
          status: status,
          completedUnits: completed,
          totalUnits: list.length,
          unitLabel: '章',
          progress: progress,
          failedUnits: failedList.length,
          detailText: detailText,
          errorMessage: status == DownloadTaskStatus.failed
              ? (firstError.isNotEmpty
                    ? _friendlyErrorText(firstError)
                    : '部分音频下载失败，请检查网络后重试')
              : (status == DownloadTaskStatus.paused && pauseReason.isNotEmpty
                    ? pauseReason
                    : null),
          canPause:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting,
          canResume: status == DownloadTaskStatus.paused,
          canRetry: status == DownloadTaskStatus.failed,
          canCancel:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting ||
              status == DownloadTaskStatus.paused,
          canDismiss:
              status == DownloadTaskStatus.completed ||
              status == DownloadTaskStatus.failed,
          source: DownloadTaskSource.audio,
          targetId: first.bookId,
          toneId: first.toneId,
        ),
      );
    }
    return result;
  }

  List<DownloadTaskItem> _buildDramaTasks() {
    final grouped = <String, List<DramaDownloadTask>>{};
    for (final task in dramaDownloader.value) {
      // Background auto-preloading while watching should not clutter manual
      // download management.
      if (task.auto) continue;
      (grouped[task.seriesId] ??= []).add(task);
    }
    final result = <DownloadTaskItem>[];
    for (final entry in grouped.entries) {
      final list = entry.value;
      final first = list.first;
      final completed = list
          .where((t) => t.status == DramaDownloadStatus.completed)
          .length;
      final failedList = list
          .where((t) => t.status == DramaDownloadStatus.failed)
          .toList(growable: false);
      final downloading = list
          .where((t) => t.status == DramaDownloadStatus.downloading)
          .length;
      final waiting = list
          .where((t) => t.status == DramaDownloadStatus.waiting)
          .length;
      final pausedList = list
          .where((t) => t.status == DramaDownloadStatus.paused)
          .toList(growable: false);

      final DownloadTaskStatus status;
      if (downloading > 0) {
        status = DownloadTaskStatus.downloading;
      } else if (waiting > 0) {
        status = DownloadTaskStatus.waiting;
      } else if (pausedList.isNotEmpty) {
        status = DownloadTaskStatus.paused;
      } else if (failedList.isNotEmpty) {
        status = DownloadTaskStatus.failed;
      } else {
        status = DownloadTaskStatus.completed;
      }

      var partialUnits = completed.toDouble();
      for (final t in list) {
        if (t.status == DramaDownloadStatus.completed) continue;
        partialUnits += t.progress ?? 0.0;
      }
      final progress = list.isEmpty
          ? 0.0
          : (partialUnits / list.length).clamp(0.0, 1.0);
      final firstError = failedList
          .map((t) => t.error)
          .whereType<String>()
          .firstWhere((e) => e.trim().isNotEmpty, orElse: () => '');
      final pauseReason = pausedList
          .map((t) => t.error)
          .whereType<String>()
          .firstWhere((e) => e.trim().isNotEmpty, orElse: () => '');
      final title = first.seriesTitle.isNotEmpty
          ? first.seriesTitle
          : first.title;
      final kind = first.kind == 'manju' ? 'manju' : 'video';

      final detailText = switch (status) {
        DownloadTaskStatus.downloading => '已下 $completed/${list.length} 集',
        DownloadTaskStatus.waiting => '排队中 · 已下 $completed/${list.length} 集',
        DownloadTaskStatus.paused => '已暂停 · 已下 $completed/${list.length} 集',
        DownloadTaskStatus.completed => '下载完成 · 共 ${list.length} 集，可离线观看',
        DownloadTaskStatus.failed =>
          '已完成 $completed/${list.length} 集，${failedList.length} 集下载失败',
      };

      result.add(
        DownloadTaskItem(
          id: '$kind:${first.seriesId}',
          kind: kind,
          title: title,
          cover: first.cover,
          cachedContentKey: '$kind:${first.seriesId}:',
          status: status,
          completedUnits: completed,
          totalUnits: list.length,
          unitLabel: '集',
          progress: progress,
          failedUnits: failedList.length,
          detailText: detailText,
          errorMessage: status == DownloadTaskStatus.failed
              ? (firstError.isNotEmpty
                    ? _friendlyErrorText(firstError)
                    : '部分剧集下载失败，请检查网络后重试')
              : (status == DownloadTaskStatus.paused && pauseReason.isNotEmpty
                    ? pauseReason
                    : null),
          canPause:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting,
          canResume: status == DownloadTaskStatus.paused,
          canRetry: status == DownloadTaskStatus.failed,
          canCancel:
              status == DownloadTaskStatus.downloading ||
              status == DownloadTaskStatus.waiting ||
              status == DownloadTaskStatus.paused,
          canDismiss:
              status == DownloadTaskStatus.completed ||
              status == DownloadTaskStatus.failed,
          source: DownloadTaskSource.drama,
          targetId: first.seriesId,
        ),
      );
    }
    return result;
  }

  void pause(DownloadTaskItem task) {
    switch (task.source) {
      case DownloadTaskSource.novel:
        _onPauseNovel(task.targetId);
      case DownloadTaskSource.comic:
        final item = task.comicItem;
        if (item == null) return;
        for (final entry in comics.value) {
          if (entry.item.id == item.id &&
              entry.item.source == item.source &&
              (entry.status == ComicDownloadStatus.downloading ||
                  entry.status == ComicDownloadStatus.waiting)) {
            comics.pause(entry.item, entry.chapter);
          }
        }
      case DownloadTaskSource.audio:
        for (final entry in audioDownloader.value) {
          if (entry.bookId == task.targetId &&
              entry.toneId == task.toneId &&
              (entry.status == AudioDownloadStatus.downloading ||
                  entry.status == AudioDownloadStatus.waiting)) {
            audioDownloader.pause(entry.itemId, toneId: entry.toneId);
          }
        }
      case DownloadTaskSource.drama:
        for (final entry in dramaDownloader.value) {
          if (!entry.auto &&
              entry.seriesId == task.targetId &&
              (entry.status == DramaDownloadStatus.downloading ||
                  entry.status == DramaDownloadStatus.waiting)) {
            dramaDownloader.pause(entry.itemId);
          }
        }
    }
  }

  Future<void> resume(DownloadTaskItem task) async {
    switch (task.source) {
      case DownloadTaskSource.novel:
        await _onResumeNovel(task.targetId);
      case DownloadTaskSource.comic:
        final item = task.comicItem;
        if (item == null) return;
        for (final entry in comics.value) {
          if (entry.item.id == item.id &&
              entry.item.source == item.source &&
              entry.status == ComicDownloadStatus.paused) {
            comics.resume(entry.item, entry.chapter);
          }
        }
      case DownloadTaskSource.audio:
        for (final entry in audioDownloader.value) {
          if (entry.bookId == task.targetId &&
              entry.toneId == task.toneId &&
              entry.status == AudioDownloadStatus.paused) {
            audioDownloader.resume(entry.itemId, toneId: entry.toneId);
          }
        }
      case DownloadTaskSource.drama:
        for (final entry in dramaDownloader.value) {
          if (!entry.auto &&
              entry.seriesId == task.targetId &&
              entry.status == DramaDownloadStatus.paused) {
            dramaDownloader.resume(entry.itemId);
          }
        }
    }
  }

  Future<void> retry(DownloadTaskItem task) async {
    switch (task.source) {
      case DownloadTaskSource.novel:
        await _onRetryNovel(task.targetId);
      case DownloadTaskSource.comic:
        final item = task.comicItem;
        if (item == null) return;
        for (final entry in comics.value) {
          if (entry.item.id == item.id &&
              entry.item.source == item.source &&
              entry.status == ComicDownloadStatus.failed) {
            comics.resume(entry.item, entry.chapter);
          }
        }
      case DownloadTaskSource.audio:
        for (final entry in audioDownloader.value) {
          if (entry.bookId == task.targetId &&
              entry.toneId == task.toneId &&
              entry.status == AudioDownloadStatus.failed) {
            audioDownloader.resume(entry.itemId, toneId: entry.toneId);
          }
        }
      case DownloadTaskSource.drama:
        for (final entry in dramaDownloader.value) {
          if (!entry.auto &&
              entry.seriesId == task.targetId &&
              entry.status == DramaDownloadStatus.failed) {
            dramaDownloader.resume(entry.itemId);
          }
        }
    }
  }

  Future<void> cancel(DownloadTaskItem task) async {
    switch (task.source) {
      case DownloadTaskSource.novel:
        await _onCancelNovel(task.targetId);
      case DownloadTaskSource.comic:
        final item = task.comicItem;
        if (item == null) return;
        await comics.cancelPendingBook(item);
        comics.dismissFinished(item: item);
      case DownloadTaskSource.audio:
        await audioDownloader.cancelPendingBook(
          task.targetId,
          toneId: task.toneId ?? '',
        );
      case DownloadTaskSource.drama:
        await dramaDownloader.cancelPendingSeries(task.targetId);
    }
  }

  void dismiss(DownloadTaskItem task) {
    switch (task.source) {
      case DownloadTaskSource.novel:
        _onDismissNovel(task.targetId);
      case DownloadTaskSource.comic:
        final item = task.comicItem;
        if (item != null) comics.dismissFinished(item: item);
      case DownloadTaskSource.audio:
        audioDownloader.dismissFinished(
          bookId: task.targetId,
          toneId: task.toneId,
        );
      case DownloadTaskSource.drama:
        dramaDownloader.dismissFinished(seriesId: task.targetId);
    }
  }

  void clearFinished() {
    _onClearFinishedNovels();
    comics.dismissFinished();
    audioDownloader.dismissFinished();
    dramaDownloader.dismissFinished();
  }
}

/// Sanitizes raw exception strings so download cards never show raw stack-like
/// prefixes or internal filesystem paths.
String _friendlyErrorText(String raw) {
  var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return '下载失败，请检查网络后重试';
  if (text.contains('PathAccessException') ||
      text.contains('Permission denied') ||
      text.contains('errno = 13')) {
    return '存储写入受限，请检查存储权限后重试';
  }
  if (text.contains('No space left') || text.contains('errno = 28')) {
    return '设备存储空间不足，请清理后重试';
  }
  if (text.contains('SocketException') ||
      text.contains('ClientException') ||
      text.contains('HandshakeException') ||
      text.contains('Failed host lookup') ||
      text.contains('error sending request for url') ||
      text.contains('Connection reset') ||
      text.contains('Connection refused')) {
    return '网络连接异常，请检查网络后重试';
  }
  if (text.contains('TimeoutException') || text.contains('timed out')) {
    return '网络请求超时，请稍后重试';
  }
  text = text
      .replaceFirst(RegExp(r'^(Bad state|Exception|StateError):\s*'), '')
      .replaceAll(RegExp(r'https?://\S+'), '网络资源')
      .trim();
  if (text.length > 80) text = '${text.substring(0, 80)}…';
  return text.isEmpty ? '下载失败，请稍后重试' : text;
}
