import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/media_item.dart';
import 'app_log.dart';
import 'chapter_cache_store.dart';
import 'chapter_illustration_download.dart';
import 'chapter_text_formatter.dart';
import 'wic_heif_decoder.dart';

typedef _ChapterPrefetch = ({ChapterContent? content, Object? error});

/// The real failure, in one short line fit for the download report.
///
/// The old batch reported every failure as a network problem. Keep the actual
/// cause instead: transport timeouts, the API's own message, an empty chapter,
/// or at least the thrown type. URLs are stripped so an error that embeds a
/// request cannot leak query parameters into a snackbar or the log.
String _downloadFailureReason(Object error) {
  if (error is TimeoutException) return '请求超时';
  if (error is http.ClientException) return '网络请求失败';
  if (error is StateError) {
    final text = _oneLineFailure(error.message);
    return text.isEmpty ? '下载失败（StateError）' : text;
  }
  if (error is FormatException) return '返回数据解析失败';
  final text = _oneLineFailure(error.toString());
  if (text.isEmpty || text.startsWith('Instance of ')) {
    return '下载失败（${error.runtimeType}）';
  }
  return text;
}

String _oneLineFailure(String raw, {int limit = 160}) {
  var text = raw
      .replaceAll(RegExp(r'https?://\S+'), '<url>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length > limit) text = '${text.substring(0, limit)}…';
  return text;
}

/// Lifecycle state of a [ChapterDownload] batch.
enum ChapterDownloadStatus {
  idle,
  downloading,
  paused,
  completed,
  failed,
  cancelled,
}

/// Progress of one chapter batch, in the shape both surfaces render: the
/// reader's cache panel and the detail page's download action.
@immutable
class ChapterDownloadState {
  const ChapterDownloadState({
    this.running = false,
    ChapterDownloadStatus? status,
    this.completed = 0,
    this.total = 0,
    this.incompleteImages = 0,
    this.missingIllustrationChapters = const [],
    this.message,
    this.errorReason,
  }) : status =
           status ??
           (running
               ? ChapterDownloadStatus.downloading
               : ChapterDownloadStatus.idle);

  final bool running;
  final ChapterDownloadStatus status;
  final int completed;
  final int total;

  /// Saved without fresh illustrations: one online view still refreshes them.
  final int incompleteImages;

  /// Chapters whose explicitly downloaded illustrations are still incomplete.
  final List<Chapter> missingIllustrationChapters;

  /// Final report, pause notice, or stop notice. Null before the first batch
  /// and while one is still running.
  final String? message;

  /// Short failure cause when [status] is [ChapterDownloadStatus.failed].
  final String? errorReason;

  bool get paused => status == ChapterDownloadStatus.paused;
  bool get failed => status == ChapterDownloadStatus.failed;
  bool get isCompleted => status == ChapterDownloadStatus.completed;
  bool get cancelled => status == ChapterDownloadStatus.cancelled;

  double get fraction => total == 0 ? 0 : completed / total;
}

/// One batch of chapters written through [cache].
///
/// Extracted from the cache sheet so the detail page can download a whole book
/// without it; both now run this loop instead of keeping two copies. The rules
/// the sheet established stay: text already on disk is reused, chapters whose
/// illustrations expired are refreshed, and each chapter reaches
/// [onContentAvailable] before its own disk write (a failed save still leaves
/// the downloaded chapter available to an open reader).
///
/// Up to [_maxPrefetchedChapters] chapter bodies are fetched ahead. Publication,
/// progress and disk writes remain ordered: a later response never overtakes
/// the chapter before it.
///
/// Note: 详情页「下载」直接下全本，批次与面板共用同一实现 — 见
/// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
class ChapterDownload extends ValueNotifier<ChapterDownloadState> {
  ChapterDownload({
    required this.cache,
    required this.book,
    required this.loader,
    this.onContentAvailable,
    this.readingOrder,
  }) : super(const ChapterDownloadState());

  final List<Chapter>? readingOrder;
  final ChapterCache cache;
  final CachedBook book;
  final Future<String> Function(Chapter chapter) loader;
  final void Function(Chapter chapter, String text)? onContentAvailable;

  static const _maxPrefetchedChapters = 3;

  int _job = 0;
  bool _disposed = false;
  http.Client? _imageClient;
  Future<void>? _running;
  List<Chapter> _batchChapters = const [];
  bool _batchPin = false;
  bool _batchIncludeIllustrations = false;
  bool _batchRetryMissing = false;
  int _batchCompleted = 0;
  int _batchUnrefreshedImages = 0;
  Map<String, Chapter> _batchMissing = const {};

  bool get includeIllustrations => _batchIncludeIllustrations;

  /// Downloads up to [count] chapters starting at [startIndex]. Ignored while a
  /// batch runs, so a double tap cannot interleave two of them.
  ///
  /// [pin] marks the batch as the user's own download: those chapters are
  /// written outside the cache's automatic budget and are never evicted, so a
  /// whole-book batch is not truncated by [ChapterCache.chapterCapacity].
  Future<void> start({
    required int startIndex,
    required int count,
    bool pin = false,
    bool includeIllustrations = false,
  }) {
    final ordered = readingOrder ?? book.chapters;
    final chapters = ordered
        .skip(startIndex.clamp(0, ordered.length))
        .take(count <= 0 ? 0 : count)
        .toList(growable: false);
    return _launch(
      chapters,
      pin: pin,
      includeIllustrations: includeIllustrations,
    );
  }

  Future<void> retryMissingIllustrations() => _launch(
    value.missingIllustrationChapters,
    pin: true,
    includeIllustrations: true,
    retryMissing: true,
  );

  /// Pauses a running batch without discarding saved chapters or batch context.
  void pause() {
    if (_disposed || !value.running) return;
    ++_job;
    _imageClient?.close();
    _imageClient = null;
    final state = value;
    value = ChapterDownloadState(
      status: ChapterDownloadStatus.paused,
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingIllustrationChapters: state.missingIllustrationChapters,
      message: '已暂停下载，已保存 ${state.completed}/${state.total} 章',
    );
  }

  /// Resumes a paused batch from the next uncompleted chapter.
  Future<void> resume() {
    if (_disposed || !value.paused || _batchChapters.isEmpty) {
      return Future<void>.value();
    }
    return _launch(
      _batchChapters,
      pin: _batchPin,
      includeIllustrations: _batchIncludeIllustrations,
      retryMissing: _batchRetryMissing,
      startOffset: _batchCompleted,
      initialUnrefreshedImages: _batchUnrefreshedImages,
      initialMissing: _batchMissing,
    );
  }

  /// Retries a failed batch from the chapter where it stopped, or retries
  /// missing illustrations after a text-complete batch.
  Future<void> retry() {
    if (_disposed || value.running) return Future<void>.value();
    if (value.failed && _batchChapters.isNotEmpty) {
      return _launch(
        _batchChapters,
        pin: _batchPin,
        includeIllustrations: _batchIncludeIllustrations,
        retryMissing: _batchRetryMissing,
        startOffset: _batchCompleted,
        initialUnrefreshedImages: _batchUnrefreshedImages,
        initialMissing: _batchMissing,
      );
    }
    if (value.missingIllustrationChapters.isNotEmpty) {
      return retryMissingIllustrations();
    }
    return Future<void>.value();
  }

  Future<void> _launch(
    List<Chapter> chapters, {
    required bool pin,
    required bool includeIllustrations,
    bool retryMissing = false,
    int startOffset = 0,
    int initialUnrefreshedImages = 0,
    Map<String, Chapter> initialMissing = const {},
  }) {
    final operation = _downloadChapters(
      chapters,
      pin: pin,
      includeIllustrations: includeIllustrations,
      retryMissing: retryMissing,
      startOffset: startOffset,
      initialUnrefreshedImages: initialUnrefreshedImages,
      initialMissing: initialMissing,
    );
    _running = operation;
    return operation.whenComplete(() {
      if (identical(_running, operation)) _running = null;
    });
  }

  Future<void> _downloadChapters(
    List<Chapter> chapters, {
    required bool pin,
    required bool includeIllustrations,
    bool retryMissing = false,
    int startOffset = 0,
    int initialUnrefreshedImages = 0,
    Map<String, Chapter> initialMissing = const {},
  }) async {
    if (_disposed || value.running || (retryMissing && chapters.isEmpty)) {
      return;
    }
    final job = ++_job;
    final offset = startOffset.clamp(0, chapters.length);
    _batchChapters = chapters;
    _batchPin = pin;
    _batchIncludeIllustrations = includeIllustrations;
    _batchRetryMissing = retryMissing;
    final writeFence = cache is ChapterCacheWriteFence
        ? cache as ChapterCacheWriteFence
        : null;
    final writeToken = writeFence?.writeToken(book.id);
    var completed = offset;
    var unrefreshedImages = initialUnrefreshedImages;
    var heifUnsupported = false;
    final offline = includeIllustrations && cache is ChapterCacheStore
        ? cache as ChapterCacheStore
        : null;
    final missing = <String, Chapter>{
      if (initialMissing.isNotEmpty)
        ...initialMissing
      else if (retryMissing)
        for (final chapter in chapters) chapter.itemId: chapter,
    };
    _batchCompleted = completed;
    _batchUnrefreshedImages = unrefreshedImages;
    _batchMissing = Map<String, Chapter>.of(missing);
    int incompleteImages() =>
        offline == null ? unrefreshedImages : missing.length;
    ChapterDownloadState snapshot({
      required ChapterDownloadStatus status,
      String? message,
      String? errorReason,
    }) => ChapterDownloadState(
      running: status == ChapterDownloadStatus.downloading,
      status: status,
      completed: completed,
      total: chapters.length,
      incompleteImages: incompleteImages(),
      missingIllustrationChapters: List.unmodifiable(missing.values),
      message: message,
      errorReason: errorReason,
    );

    http.Client? imageClient;
    Chapter? activeChapter;
    value = snapshot(status: ChapterDownloadStatus.downloading);
    try {
      if (offline != null) _imageClient = imageClient = http.Client();
      if (!retryMissing) {
        if (writeFence != null && writeToken != null) {
          final saved = await writeFence.saveBookIfCurrent(
            book,
            token: writeToken,
          );
          if (!saved) {
            if (_alive(job)) {
              value = snapshot(
                status: ChapterDownloadStatus.failed,
                message: '缓存正在清理，下载未开始',
                errorReason: '缓存正在清理，下载未开始',
              );
            }
            return;
          }
        } else {
          await cache.saveBook(book);
        }
      }
      if (!_alive(job)) return;

      final prefetched = <Future<_ChapterPrefetch>>[];
      var nextPrefetch = offset;
      void fillWindow() {
        while (nextPrefetch < chapters.length &&
            prefetched.length < _maxPrefetchedChapters) {
          prefetched.add(
            _prefetch(
              job,
              chapters[nextPrefetch++],
              offline,
              cachedOnly: retryMissing,
            ),
          );
        }
      }

      fillWindow();
      for (var index = offset; index < chapters.length; index++) {
        if (!_alive(job)) return;
        final chapter = chapters[index];
        activeChapter = chapter;
        final ahead = await prefetched.removeAt(0);
        if (!_alive(job)) return;

        // Earlier writes may have evicted the cache observed by the prefetch.
        // Re-read at the ordered commit point before publishing anything.
        final cached = await cache.read(
          bookId: book.id,
          chapterId: chapter.itemId,
        );
        if (!_alive(job)) return;
        var previous = _readCachedChapter(cached, chapter.title);
        // A user may have cleared this chapter after the original download.
        if (retryMissing && previous == null) {
          missing.remove(chapter.itemId);
          completed++;
          _batchCompleted = completed;
          _batchMissing = Map<String, Chapter>.of(missing);
          value = snapshot(status: ChapterDownloadStatus.downloading);
          if (_alive(job)) fillWindow();
          continue;
        }
        final error = ahead.error;
        if (error != null && (offline == null || previous == null)) throw error;
        final refresh =
            ahead.content == null &&
            error == null &&
            await _needsRefresh(previous, chapter, offline);
        if (!_alive(job)) return;

        final ChapterContent content;
        final bool shouldWrite;
        if (ahead.content != null) {
          content = ahead.content!.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else if (refresh) {
          // A prefetched cache hit no longer covers this chapter. Fetch again
          // instead of restoring the stale snapshot that was evicted.
          final fetched = await _fetch(chapter);
          if (!_alive(job)) return;
          // A reader refresh may have completed while this fallback fetched.
          final latest = await cache.read(
            bookId: book.id,
            chapterId: chapter.itemId,
          );
          if (!_alive(job)) return;
          previous = _readCachedChapter(latest, chapter.title);
          content = fetched.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else {
          content = previous!;
          shouldWrite = false;
        }
        final cachedText = content.toCacheText();
        // Publish before queuing the disk write so older reader requests can
        // no longer queue a stale write behind it.
        if (shouldWrite || !retryMissing) {
          onContentAvailable?.call(chapter, cachedText);
        }
        if (!_alive(job)) return;
        if (shouldWrite || (!retryMissing && (pin || offline != null))) {
          if (writeFence != null && writeToken != null) {
            await writeFence.writeIfCurrent(
              token: writeToken,
              bookId: book.id,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: cachedText,
              pinned: pin || offline != null,
            );
          } else {
            await cache.write(
              bookId: book.id,
              chapterId: chapter.itemId,
              title: chapter.title,
              text: cachedText,
              pinned: pin || offline != null,
            );
          }
        }
        if (!_alive(job)) return;
        if (offline != null &&
            (content.hasImages || !content.illustrationsChecked)) {
          missing[chapter.itemId] = chapter;
          _batchMissing = Map<String, Chapter>.of(missing);
          value = snapshot(status: ChapterDownloadStatus.downloading);
          if (!_alive(job)) return;
        }
        final bool imagesReady;
        if (offline == null) {
          imagesReady = !content.needsImageRefresh();
        } else {
          final outcome = await _downloadIllustrations(
            job,
            chapter,
            content,
            offline,
            imageClient!,
            writeToken: writeToken,
          );
          imagesReady = outcome.complete;
          if (outcome.heifUnsupported) heifUnsupported = true;
        }
        if (!_alive(job)) return;
        completed++;
        if (offline == null) {
          if (!imagesReady) unrefreshedImages++;
        } else if (imagesReady) {
          missing.remove(chapter.itemId);
        } else {
          missing[chapter.itemId] = chapter;
        }
        _batchCompleted = completed;
        _batchUnrefreshedImages = unrefreshedImages;
        _batchMissing = Map<String, Chapter>.of(missing);
        value = snapshot(status: ChapterDownloadStatus.downloading);
        if (_alive(job)) fillWindow();
      }
      if (!_alive(job)) return;
      final remaining = incompleteImages();
      value = snapshot(
        status: ChapterDownloadStatus.completed,
        message: retryMissing
            ? (remaining == 0 ? '缺图补下载完成' : '补下载结束，还有 $remaining 章缺图')
            : offline != null
            ? (remaining == 0
                  ? '正文和插图已下载，可离线阅读'
                  : heifUnsupported
                  ? '已保存 $completed 章正文，其中 $remaining 章含 HEIF 插图未下载，请在 Microsoft Store 安装 HEIF 与 HEVC 扩展后重试'
                  : '已保存 $completed 章正文，其中 $remaining 章的插图未下载完，可联网重试')
            : (remaining == 0
                  ? '缓存完成，可从书架的离线缓存入口继续阅读'
                  : '已保存 $completed/${chapters.length} 章，其中 $remaining 章插图未更新，联网后可重试'),
      );
    } catch (error, stack) {
      if (!_alive(job)) return;
      // Fence already-started prefetches before reporting the ordered failure.
      // Their futures capture errors, so results no longer consumed are inert.
      ++_job;
      final reason = _downloadFailureReason(error);
      AppLog.e(
        'chapter-download',
        '整书缓存中断 book=${book.id} '
            'chapter=${activeChapter?.itemId ?? '-'} '
            'completed=$completed/${chapters.length} '
            'type=${error.runtimeType} reason=${_oneLineFailure(error.toString())}',
        stack: stack,
      );
      value = snapshot(
        status: ChapterDownloadStatus.failed,
        errorReason: reason,
        message: retryMissing
            ? '补下载未完成，已保存 $completed/${chapters.length} 章。原因：$reason'
            : '缓存未完成，已保存 $completed/${chapters.length} 章。原因：$reason',
      );
    } finally {
      imageClient?.close();
      if (identical(_imageClient, imageClient)) _imageClient = null;
    }
  }

  /// Stops the running or paused batch. Chapters already written stay on disk.
  void cancel() {
    ++_job;
    _imageClient?.close();
    _imageClient = null;
    final state = value;
    value = ChapterDownloadState(
      status: ChapterDownloadStatus.cancelled,
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingIllustrationChapters: state.missingIllustrationChapters,
      message: '已停止缓存，已保存的章节会保留',
    );
  }

  Future<void> cancelAndWait() async {
    final running = _running;
    if (value.running || value.paused) cancel();
    await running;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    _imageClient?.close();
    _imageClient = null;
    super.dispose();
  }

  Future<_ChapterPrefetch> _prefetch(
    int job,
    Chapter chapter,
    ChapterCacheStore? offline, {
    required bool cachedOnly,
  }) async {
    try {
      if (!_alive(job)) return (content: null, error: null);
      final cached = await cache.read(
        bookId: book.id,
        chapterId: chapter.itemId,
      );
      if (!_alive(job)) return (content: null, error: null);
      final content = _readCachedChapter(cached, chapter.title);
      if ((cachedOnly && content == null) ||
          !await _needsRefresh(content, chapter, offline)) {
        return (content: null, error: null);
      }
      if (!_alive(job)) return (content: null, error: null);
      final fetched = await _fetch(chapter);
      if (!_alive(job)) return (content: null, error: null);
      return (content: fetched, error: null);
    } catch (error) {
      if (!_alive(job)) return (content: null, error: null);
      return (content: null, error: error);
    }
  }

  Future<bool> _needsRefresh(
    ChapterContent? content,
    Chapter chapter,
    ChapterCacheStore? offline,
  ) async {
    if (content == null || !content.illustrationsChecked) return true;
    if (!content.needsImageRefresh()) return false;
    return offline == null ||
        !await offline.hasOfflineIllustrations(
          book.id,
          chapter.itemId,
          content.images.map((image) => image.url),
        );
  }

  Future<({bool complete, bool heifUnsupported})> _downloadIllustrations(
    int job,
    Chapter chapter,
    ChapterContent content,
    ChapterCacheStore offline,
    http.Client client, {
    required ChapterCacheWriteToken? writeToken,
  }) async {
    var complete = content.illustrationsChecked;
    var heifUnsupported = false;
    for (final url in content.images.map((image) => image.url).toSet()) {
      if (!_alive(job)) {
        return (complete: false, heifUnsupported: heifUnsupported);
      }
      try {
        if (await offline.hasOfflineIllustrations(book.id, chapter.itemId, [
          url,
        ])) {
          continue;
        }
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        final bytes = await downloadChapterIllustration(client, url);
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        await verifyChapterIllustration(bytes);
        if (!_alive(job)) {
          return (complete: false, heifUnsupported: heifUnsupported);
        }
        final saved = writeToken == null
            ? await offline.saveOfflineIllustration(
                book.id,
                chapter.itemId,
                url,
                bytes,
              )
            : await offline.saveOfflineIllustrationIfCurrent(
                book.id,
                chapter.itemId,
                url,
                bytes,
                token: writeToken,
              );
        if (!saved) {
          complete = false;
        }
      } on ReaderImageFailure catch (error) {
        if (!error.retryable) heifUnsupported = true;
        complete = false;
      } catch (_) {
        // One missing illustration should not discard text or stop the batch.
        complete = false;
      }
    }
    return (complete: complete, heifUnsupported: heifUnsupported);
  }

  Future<ChapterContent> _fetch(Chapter chapter) async {
    final text = await loader(chapter).timeout(const Duration(seconds: 30));
    final fetched = ChapterContent.isStructuredCache(text)
        ? ChapterContent.fromCacheText(text)
        : ChapterContent.fromPlainText(text, illustrationsChecked: false);
    if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
      throw StateError('章节正文为空');
    }
    return fetched;
  }

  bool _alive(int job) => !_disposed && job == _job;
}

/// The whole-book batch a detail page started.
///
/// The batch outlives the page that asked for it: leaving the detail page must
/// not silently kill a download the user started with one tap. A page that
/// comes back attaches to the same batch instead of starting a second one, so
/// at most one whole-book batch is ever in flight. A finished batch is kept
/// until a page reports it or the next batch replaces it. An incomplete image
/// result remains available until the missing images are handled or replaced.
class WholeBookDownload {
  WholeBookDownload._();

  static const _maxRetainedTasks = 20;

  static ChapterDownload? _active;
  static final List<ChapterDownload> _tasks = [];
  static final Map<ChapterDownload, VoidCallback> _listeners = {};

  /// Bumped whenever any tracked whole-book batch starts, updates, pauses,
  /// finishes, fails, cancels, or is dismissed.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// The batch in flight (or paused), or the one that finished most recently
  /// before being released.
  static ChapterDownload? get active => _active;

  /// Active, paused, and recent completed/failed whole-book batches (newest first).
  static List<ChapterDownload> get tasks => List.unmodifiable(_tasks);

  static ChapterDownload? taskForBook(String bookId) {
    for (final task in _tasks) {
      if (task.book.id == bookId) return task;
    }
    return null;
  }

  static void _notify() => changes.value++;

  static void _detach(ChapterDownload download) {
    final listener = _listeners.remove(download);
    if (listener != null) download.removeListener(listener);
  }

  static void _track(ChapterDownload download) {
    for (var i = _tasks.length - 1; i >= 0; i--) {
      if (_tasks[i].book.id == download.book.id) {
        _detach(_tasks.removeAt(i));
      }
    }
    _tasks.insert(0, download);
    void listener() {
      // Cancelled batches drop out of the task queue so explicit cancellation
      // leaves only saved chapters in the cached inventory.
      if (download.value.cancelled) {
        if (_tasks.remove(download)) _detach(download);
        if (identical(_active, download)) _active = null;
      }
      _notify();
    }

    _listeners[download] = listener;
    download.addListener(listener);
    while (_tasks.length > _maxRetainedTasks) {
      final evictIndex = _tasks.lastIndexWhere(
        (task) => !task.value.running && !task.value.paused,
      );
      if (evictIndex < 0) break;
      _detach(_tasks.removeAt(evictIndex));
    }
    _notify();
  }

  static Future<void> cancelAndWaitForBook(String bookId) async {
    final matching = _tasks
        .where((task) => task.book.id == bookId)
        .toList(growable: false);
    final active = _active;
    if (active != null && active.book.id == bookId) {
      await active.cancelAndWait();
      if (identical(_active, active)) _active = null;
    }
    for (final task in matching) {
      if (task.value.running || task.value.paused) {
        await task.cancelAndWait();
      }
      _detach(task);
      _tasks.remove(task);
    }
    _notify();
  }

  static Future<void> cancelAndClearAll() async {
    final active = _active;
    if (active != null && (active.value.running || active.value.paused)) {
      await active.cancelAndWait();
    }
    _active = null;
    for (final task in _tasks.toList(growable: false)) {
      if (task.value.running || task.value.paused) {
        await task.cancelAndWait();
      }
      _detach(task);
    }
    _tasks.clear();
    _notify();
  }

  static ChapterDownload start({
    required ChapterCache cache,
    required CachedBook book,
    required Future<String> Function(Chapter chapter) loader,
    required int startIndex,
    required int count,
    List<Chapter>? readingOrder,
    bool includeIllustrations = false,
  }) {
    // Only one whole-book batch at a time. The previous one is cancelled, not
    // disposed: a page still listening to it (the stack keeps the book the user
    // just left) has to be told the batch ended, or it would sit on a progress
    // readout that no longer moves. Cancelling reports it through the usual
    // terminal state, and the chapters it already wrote stay on disk.
    final previous = _active;
    if (previous != null && (previous.value.running || previous.value.paused)) {
      previous.cancel();
    }
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: loader,
      readingOrder: readingOrder,
    );
    _active = download;
    _track(download);
    // The batch is fire-and-forget: its page (or the next one) reads progress
    // from the notifier instead of awaiting the future.
    // Pinned: a whole-book download is the user's own copy of the book, so the
    // cache's LRU budget must not truncate it or evict it later.
    unawaited(
      download.start(
        startIndex: startIndex,
        count: count,
        pin: true,
        includeIllustrations: includeIllustrations,
      ),
    );
    return download;
  }

  static void pause(String bookId) {
    final task = taskForBook(bookId);
    if (task == null || !task.value.running) return;
    task.pause();
  }

  static Future<void> resume(String bookId) async {
    final task = taskForBook(bookId);
    if (task == null || !task.value.paused) return;
    final previous = _active;
    if (previous != null &&
        !identical(previous, task) &&
        previous.value.running) {
      previous.pause();
    }
    _active = task;
    _notify();
    unawaited(task.resume());
  }

  static Future<void> retry(String bookId) async {
    final task = taskForBook(bookId);
    if (task == null || task.value.running) return;
    if (!task.value.failed && task.value.missingIllustrationChapters.isEmpty) {
      return;
    }
    final previous = _active;
    if (previous != null &&
        !identical(previous, task) &&
        previous.value.running) {
      previous.pause();
    }
    _active = task;
    _notify();
    unawaited(task.retry());
  }

  static Future<void> cancel(String bookId) => cancelAndWaitForBook(bookId);

  static void dismiss(String bookId) {
    final task = taskForBook(bookId);
    if (task == null || task.value.running || task.value.paused) return;
    _detach(task);
    _tasks.remove(task);
    if (identical(_active, task)) _active = null;
    _notify();
  }

  static void clearFinished() {
    var removed = false;
    for (var i = _tasks.length - 1; i >= 0; i--) {
      final task = _tasks[i];
      if (!task.value.running && !task.value.paused) {
        _detach(_tasks.removeAt(i));
        if (identical(_active, task)) _active = null;
        removed = true;
      }
    }
    if (removed) _notify();
  }

  /// Drops [download] after completion if no illustrations need another pass.
  ///
  /// The finished batch is released, never disposed: pages call this from the
  /// notifier's own listener, and disposing a notifier while it is dispatching
  /// is an error. Recent completed/failed batches remain in [tasks] so the
  /// download management screen can display their status and offer retry.
  static void release(ChapterDownload download) {
    if (identical(_active, download) &&
        !download.value.running &&
        !download.value.paused &&
        download.value.missingIllustrationChapters.isEmpty) {
      _active = null;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    final active = _active;
    if (active != null && (active.value.running || active.value.paused)) {
      active.cancel();
    }
    _active = null;
    for (final task in _tasks.toList(growable: false)) {
      _detach(task);
    }
    _tasks.clear();
    _notify();
  }
}

ChapterContent? _readCachedChapter(String? text, String title) {
  if (text == null) return null;
  try {
    final content = ChapterContent.fromCacheText(text);
    return content.withoutLeadingTitle(title).isEmpty ? null : content;
  } on FormatException {
    return null;
  }
}
