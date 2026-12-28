import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/chapter_media.dart';
import '../models/media_item.dart';
import 'api_client.dart';
import 'backend_transport.dart' show BackendRequest;
import 'chapter_illustration_download.dart';
import 'comic_download_store.dart';

enum ComicDownloadStatus {
  waiting,
  downloading,
  paused,
  completed,
  failed,
  cancelled,
}

typedef ComicImageLoader =
    Future<List<ComicImage>> Function(
      MediaItem item,
      Chapter chapter,
      BackendRequest request,
    );

@immutable
class ComicDownloadTask {
  const ComicDownloadTask({
    required this.item,
    required this.chapter,
    required this.status,
    this.completedPages = 0,
    this.totalPages,
    this.error,
  });

  final MediaItem item;
  final Chapter chapter;
  final ComicDownloadStatus status;
  final int completedPages;
  final int? totalPages;
  final String? error;

  ComicDownloadTask copyWith({
    ComicDownloadStatus? status,
    int? completedPages,
    int? totalPages,
    String? error,
    bool clearError = false,
  }) => ComicDownloadTask(
    item: item,
    chapter: chapter,
    status: status ?? this.status,
    completedPages: completedPages ?? this.completedPages,
    totalPages: totalPages ?? this.totalPages,
    error: clearError ? null : (error ?? this.error),
  );
}

class ComicDownloads extends ValueNotifier<List<ComicDownloadTask>> {
  ComicDownloads({
    ComicDownloadStore? store,
    ComicImageLoader? imageLoader,
    http.Client Function()? clientFactory,
    this.concurrency = 2,
  }) : store = store ?? ComicDownloadStore(),
       imageLoader = imageLoader ?? _defaultImageLoader,
       clientFactory = clientFactory ?? http.Client.new,
       super(const []);

  static final ComicDownloads instance = ComicDownloads();

  final ComicDownloadStore store;
  final ComicImageLoader imageLoader;
  final http.Client Function() clientFactory;
  final int concurrency;
  final ValueNotifier<int> inventoryChanges = ValueNotifier(0);
  final Map<String, _ComicTask> _tasks = {};
  final Map<String, Future<void>> _runs = {};
  final Set<String> _removing = {};
  final Map<String, Set<Completer<void>>> _preparing = {};
  bool _pumping = false;
  bool _clearing = false;

  static Future<List<ComicImage>> _defaultImageLoader(
    MediaItem item,
    Chapter chapter,
    BackendRequest request,
  ) {
    final api = ApiClient.instance;
    return api.withCancellation(
      request,
      () => api.comicImages(chapter.itemId, bookId: item.id),
    );
  }

  static String _key(MediaItem item, Chapter chapter) =>
      '${ComicDownloadStore.key(item)}:${sha256.convert(utf8.encode(chapter.itemId))}';

  Future<void> enqueue(
    MediaItem item,
    Iterable<Chapter> chapters, {
    List<Chapter>? catalogue,
  }) async {
    if (item.kind != 'manga' || item.id.isEmpty) {
      throw ArgumentError('漫画下载需要有效的漫画条目');
    }
    final selected = chapters
        .where((chapter) => !chapter.disabled && chapter.itemId.isNotEmpty)
        .toList(growable: false);
    if (selected.isEmpty) return;
    final bookKey = ComicDownloadStore.key(item);
    if (_clearing || _removing.contains(bookKey)) {
      throw StateError('漫画缓存正在清理');
    }
    final preparation = Completer<void>();
    (_preparing[bookKey] ??= {}).add(preparation);
    try {
      await store.saveCatalogue(item, catalogue ?? selected);
      if (_clearing || _removing.contains(bookKey)) return;
      final summary = await store.summary(item);
      if (_clearing || _removing.contains(bookKey)) return;
      final completed = summary?.completed ?? const <String>{};
      for (final chapter in selected) {
        final key = _key(item, chapter);
        if (completed.contains(chapter.itemId)) continue;
        final existing = _tasks[key];
        if (existing != null &&
            existing.snapshot.status != ComicDownloadStatus.cancelled) {
          if (existing.snapshot.status == ComicDownloadStatus.paused ||
              existing.snapshot.status == ComicDownloadStatus.failed) {
            resume(item, chapter);
          }
          continue;
        }
        _tasks[key] = _ComicTask(
          key,
          item,
          chapter,
          ComicDownloadTask(
            item: item,
            chapter: chapter,
            status: ComicDownloadStatus.waiting,
          ),
        );
      }
      _publish();
      unawaited(_pump());
    } finally {
      _preparing[bookKey]?.remove(preparation);
      if (_preparing[bookKey]?.isEmpty ?? false) _preparing.remove(bookKey);
      preparation.complete();
    }
  }

  void pause(MediaItem item, Chapter chapter) {
    final task = _tasks[_key(item, chapter)];
    if (task == null ||
        task.snapshot.status != ComicDownloadStatus.downloading &&
            task.snapshot.status != ComicDownloadStatus.waiting) {
      return;
    }
    task.generation++;
    task.request?.cancel();
    task.client?.close();
    task.snapshot = task.snapshot.copyWith(status: ComicDownloadStatus.paused);
    _publish();
  }

  void pauseAll() {
    for (final task in _tasks.values.toList()) {
      pause(task.item, task.chapter);
    }
  }

  void resume(MediaItem item, Chapter chapter) {
    final task = _tasks[_key(item, chapter)];
    if (task == null ||
        task.snapshot.status != ComicDownloadStatus.paused &&
            task.snapshot.status != ComicDownloadStatus.failed) {
      return;
    }
    task.generation++;
    task.snapshot = task.snapshot.copyWith(
      status: ComicDownloadStatus.waiting,
      clearError: true,
    );
    _publish();
    unawaited(_pump());
  }

  Future<void> cancelAndWait(MediaItem item, Chapter chapter) async {
    final task = _tasks[_key(item, chapter)];
    if (task == null || task.snapshot.status == ComicDownloadStatus.completed) {
      return;
    }
    task.generation++;
    task.request?.cancel();
    task.client?.close();
    task.snapshot = task.snapshot.copyWith(
      status: ComicDownloadStatus.cancelled,
    );
    _publish();
    await _runs[task.key];
    _tasks.remove(task.key);
    _publish();
  }

  /// Cancels all non-completed tasks for [item] while preserving completed
  /// chapters on disk.
  Future<void> cancelPendingBook(MediaItem item) async {
    final bookKey = ComicDownloadStore.key(item);
    await Future.wait(
      (_preparing[bookKey] ?? const <Completer<void>>{}).map(
        (preparation) => preparation.future,
      ),
    );
    final pending = _tasks.values
        .where(
          (task) =>
              ComicDownloadStore.key(task.item) == bookKey &&
              task.snapshot.status != ComicDownloadStatus.completed,
        )
        .toList(growable: false);
    for (final task in pending) {
      task.generation++;
      task.request?.cancel();
      task.client?.close();
      task.snapshot = task.snapshot.copyWith(
        status: ComicDownloadStatus.cancelled,
      );
    }
    if (pending.isNotEmpty) _publish();
    await Future.wait([for (final task in pending) ?_runs[task.key]]);
    for (final task in pending) {
      if (identical(_tasks[task.key], task)) _tasks.remove(task.key);
    }
    if (pending.isNotEmpty) _publish();
  }

  /// Removes finished or failed task records from memory without deleting
  /// cached comic pages on disk.
  void dismissFinished({MediaItem? item}) {
    final bookKey = item == null ? null : ComicDownloadStore.key(item);
    var removed = false;
    for (final key in _tasks.keys.toList(growable: false)) {
      final task = _tasks[key]!;
      if (bookKey != null && ComicDownloadStore.key(task.item) != bookKey) {
        continue;
      }
      final status = task.snapshot.status;
      if (status == ComicDownloadStatus.completed ||
          status == ComicDownloadStatus.failed ||
          status == ComicDownloadStatus.cancelled) {
        _tasks.remove(key);
        removed = true;
      }
    }
    if (removed) _publish();
  }

  Future<void> removeBookAndWait(MediaItem item) async {
    final key = ComicDownloadStore.key(item);
    if (_clearing || !_removing.add(key)) throw StateError('漫画缓存正在清理');
    try {
      await Future.wait(
        (_preparing[key] ?? const <Completer<void>>{}).map(
          (preparation) => preparation.future,
        ),
      );
      final tasks = _tasks.values
          .where((task) => ComicDownloadStore.key(task.item) == key)
          .toList();
      for (final task in tasks) {
        if (task.snapshot.status != ComicDownloadStatus.completed) {
          task.generation++;
          task.request?.cancel();
          task.client?.close();
          task.snapshot = task.snapshot.copyWith(
            status: ComicDownloadStatus.cancelled,
          );
        }
      }
      _publish();
      await Future.wait([for (final task in tasks) ?_runs[task.key]]);
      for (final task in tasks) {
        _tasks.remove(task.key);
      }
      await store.remove(item);
      inventoryChanges.value++;
    } finally {
      _removing.remove(key);
      _publish();
      unawaited(_pump());
    }
  }

  Future<void> clearAllAndWait() async {
    if (_clearing || _removing.isNotEmpty) throw StateError('漫画缓存正在清理');
    _clearing = true;
    try {
      await Future.wait(
        _preparing.values.expand(
          (preparations) =>
              preparations.map((preparation) => preparation.future),
        ),
      );
      final tasks = _tasks.values.toList();
      for (final task in tasks) {
        if (task.snapshot.status != ComicDownloadStatus.completed) {
          task.generation++;
          task.request?.cancel();
          task.client?.close();
          task.snapshot = task.snapshot.copyWith(
            status: ComicDownloadStatus.cancelled,
          );
        }
      }
      _publish();
      await Future.wait([for (final task in tasks) ?_runs[task.key]]);
      _tasks.clear();
      await store.remove(null);
      inventoryChanges.value++;
    } finally {
      _clearing = false;
      _publish();
    }
  }

  Future<void> clearKindAndWait() => clearAllAndWait();

  Future<void> _pump() async {
    if (_pumping || _clearing) return;
    _pumping = true;
    try {
      while (_runs.length < concurrency) {
        _ComicTask? next;
        for (final task in _tasks.values) {
          if (task.snapshot.status == ComicDownloadStatus.waiting &&
              !_removing.contains(ComicDownloadStore.key(task.item)) &&
              !_runs.containsKey(task.key)) {
            next ??= task;
          }
        }
        if (next == null) return;
        next.snapshot = next.snapshot.copyWith(
          status: ComicDownloadStatus.downloading,
        );
        final generation = next.generation;
        final run = _run(next, generation);
        _runs[next.key] = run;
        _publish();
        unawaited(
          run.whenComplete(() {
            if (identical(_runs[next!.key], run)) _runs.remove(next.key);
            unawaited(_pump());
          }),
        );
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _run(_ComicTask task, int generation) async {
    final client = clientFactory();
    final request = BackendRequest();
    task.client = client;
    task.request = request;
    try {
      final images = await imageLoader(task.item, task.chapter, request);
      if (!_current(task, generation)) return;
      final pages = await store.chapter(task.item, task.chapter.itemId);
      await pages.prepare(images.length, task.chapter.version);
      task.snapshot = task.snapshot.copyWith(totalPages: images.length);
      _publish();
      for (var index = 0; index < images.length; index++) {
        if (!_current(task, generation)) return;
        if (pages.has(index)) {
          task.snapshot = task.snapshot.copyWith(completedPages: index + 1);
          continue;
        }
        final image = images[index];
        final bytes = await downloadChapterIllustration(
          client,
          image.url,
          headers: image.headers,
        );
        await verifyChapterIllustration(bytes);
        if (!_current(task, generation)) return;
        await pages.put(index, bytes);
        task.snapshot = task.snapshot.copyWith(completedPages: index + 1);
        _publish();
      }
      if (_current(task, generation)) {
        task.snapshot = task.snapshot.copyWith(
          status: ComicDownloadStatus.completed,
          completedPages: images.length,
        );
        inventoryChanges.value++;
      }
    } catch (error) {
      if (_current(task, generation)) {
        task.snapshot = task.snapshot.copyWith(
          status: ComicDownloadStatus.failed,
          error: '$error',
        );
      }
    } finally {
      client.close();
      if (identical(task.client, client)) task.client = null;
      if (identical(task.request, request)) task.request = null;
      _publish();
    }
  }

  bool _current(_ComicTask task, int generation) =>
      identical(_tasks[task.key], task) &&
      task.generation == generation &&
      task.snapshot.status == ComicDownloadStatus.downloading &&
      !_clearing &&
      !_removing.contains(ComicDownloadStore.key(task.item));

  void _publish() => value = [for (final task in _tasks.values) task.snapshot];
}

class _ComicTask {
  _ComicTask(this.key, this.item, this.chapter, this.snapshot);

  final String key;
  final MediaItem item;
  final Chapter chapter;
  ComicDownloadTask snapshot;
  int generation = 0;
  http.Client? client;
  BackendRequest? request;
}
