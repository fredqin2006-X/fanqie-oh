import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';

/// Catalogues remain in source order. Only this per-book preference changes
/// reading order, so refreshing a directory cannot reverse it a second time.
class ReaderChapterOrder {
  ReaderChapterOrder._();
  static final instance = ReaderChapterOrder._();
  static const _key = 'reader_reversed_books_v1';
  final _reversed = <String>{};
  final _listeners = <String, Set<Future<void> Function()>>{};
  bool _loaded = false;
  Future<void>? _loading;
  Future<void>? _writes;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.get(_key);
      _reversed.clear();
      if (raw is List) {
        _reversed.addAll(raw.whereType<String>());
      }
      _loaded = true;
    } catch (_) {
      // Fall back to source order when SharedPreferences is unavailable.
    } finally {
      _loading = null;
    }
  }

  bool isReversed(String bookId) => _reversed.contains(bookId);

  List<Chapter> chapters(String bookId, List<Chapter> source) =>
      List.unmodifiable(isReversed(bookId) ? source.reversed : source);

  /// Source-order index for the first chapter in this book's reading order.
  int defaultStartIndex(String bookId, List<Chapter> source) =>
      source.isEmpty ? 0 : (isReversed(bookId) ? source.length - 1 : 0);

  /// Converts an index in effective reading order back to a source-order index.
  int? sourceIndexForOrderedIndex(
    String bookId,
    List<Chapter> source,
    int orderedIndex,
  ) {
    if (orderedIndex < 0 || orderedIndex >= source.length) return null;
    return isReversed(bookId) ? source.length - 1 - orderedIndex : orderedIndex;
  }

  /// Finds the first chapter matching [test] in effective reading order and
  /// returns its index in [source], or -1 when none matches.
  int firstMatchingSourceIndex(
    String bookId,
    List<Chapter> source,
    bool Function(Chapter chapter) test,
  ) {
    if (source.isEmpty) return -1;
    if (isReversed(bookId)) {
      for (var i = source.length - 1; i >= 0; i--) {
        if (test(source[i])) return i;
      }
      return -1;
    }
    return source.indexWhere(test);
  }

  /// Whether resolving [saved] depends on this book's reading order.
  ///
  /// Records carrying a stable chapter/episode ID map directly in source order
  /// and do not need to await preferences before resolving.
  bool needsOrderForResume(
    Map<String, dynamic>? saved, {
    bool audioOnly = false,
  }) {
    if (saved == null) return false;
    if (audioOnly && saved['kind'] != 'audio') return false;
    final id = audioOnly
        ? (saved['chapterId'] ?? saved['episodeId'])
        : (saved['episodeId'] ?? saved['chapterId']);
    if (id is String && id.isNotEmpty) return false;
    return saved['episode'] != null;
  }

  /// Resolves a saved history record to a source-order chapter index.
  ///
  /// Stable chapter identity wins; legacy `episode` indices belong to effective
  /// reading order and are projected back to source order.
  int? resolveResumeSourceIndex(
    String bookId,
    List<Chapter> source,
    Map<String, dynamic>? saved, {
    bool audioOnly = false,
  }) {
    if (saved == null || source.isEmpty) return null;
    if (audioOnly && saved['kind'] != 'audio') return null;
    final id = audioOnly
        ? (saved['chapterId'] ?? saved['episodeId'])
        : (saved['episodeId'] ?? saved['chapterId']);
    if (id is String && id.isNotEmpty) {
      final index = source.indexWhere((chapter) => chapter.itemId == id);
      return index < 0 ? null : index;
    }
    final index = saved['episode'];
    if (index is! num ||
        !index.isFinite ||
        index != index.truncateToDouble() ||
        index < 0 ||
        index >= source.length) {
      return null;
    }
    final sourceIndex = sourceIndexForOrderedIndex(
      bookId,
      source,
      index.toInt(),
    );
    if (sourceIndex == null) return null;
    if (!audioOnly && !source[sourceIndex].hasKnownIndex) return null;
    return sourceIndex;
  }

  /// Finds [chapterId] in [chapters], falling back to a clamped index if absent.
  int indexOfChapter(
    List<Chapter> chapters,
    String chapterId, {
    int fallback = 0,
  }) {
    if (chapters.isEmpty) return 0;
    final index = chapters.indexWhere((chapter) => chapter.itemId == chapterId);
    return index < 0 ? fallback.clamp(0, chapters.length - 1) : index;
  }

  VoidCallback subscribe(String bookId, Future<void> Function() listener) {
    (_listeners[bookId] ??= {}).add(listener);
    return () {
      _listeners[bookId]?.remove(listener);
      if (_listeners[bookId]?.isEmpty ?? false) _listeners.remove(bookId);
    };
  }

  Future<void> setReversed(String bookId, bool reversed) {
    Future<void> write() async {
      await load();
      final next = {..._reversed};
      reversed ? next.add(bookId) : next.remove(bookId);
      final prefs = await SharedPreferences.getInstance();
      if (isReversed(bookId) != reversed &&
          !await prefs.setStringList(_key, next.toList()..sort())) {
        throw StateError('目录顺序保存失败');
      }
      _reversed
        ..clear()
        ..addAll(next);
      // Finish each live reader/voice queue before the menu reports success.
      Object? failure;
      StackTrace? failureStack;
      for (final listener
          in _listeners[bookId]?.toList() ?? <Future<void> Function()>[]) {
        try {
          await listener();
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
        }
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    }

    final pending = _writes;
    final operation = pending == null ? write() : pending.then((_) => write());
    final settled = operation.then<void>((_) {}, onError: (Object _) {});
    _writes = settled;
    unawaited(
      settled.then((_) {
        if (identical(_writes, settled)) _writes = null;
      }),
    );
    return operation;
  }
}
