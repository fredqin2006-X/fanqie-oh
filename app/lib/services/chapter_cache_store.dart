import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import 'chapter_cache_bytes.dart';
import 'chapter_offline_images.dart';
import 'app_hive.dart';

typedef ChapterIllustrationScope = ({
  ChapterCacheStore cache,
  String bookId,
  String chapterId,
});

/// A snapshot that prevents a read started before a cache clear from writing
/// its result back after deletion completes.
@immutable
class ChapterCacheWriteToken {
  const ChapterCacheWriteToken({
    required this.bookId,
    required this.clearRevision,
    required this.bookRevision,
  });

  final String bookId;
  final int clearRevision;
  final int bookRevision;
}

abstract interface class ChapterCache {
  Future<String?> read({required String bookId, required String chapterId});

  /// Writes one chapter of [bookId].
  ///
  /// [pinned] marks a chapter the user asked to download: pinned chapters are
  /// never evicted and do not consume the automatic cache's budget, which is
  /// what lets a whole-book download run past [chapterCapacity] intact.
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  });
  Future<void> saveBook(CachedBook book);
  Future<Set<String>> cachedChapterIds(String bookId);

  /// [bookId] 的缓存目录，只在它确实还有缓存章节时返回；目录本身被清掉时用
  /// 缓存章节重建。null 表示这本书没有可离线阅读的正文。
  ///
  /// 书架点书与详情页兜底只关心一本书，用它比 [books] 便宜。
  Future<CachedBook?> cachedBook(String bookId);

  /// [bookId] 保存过的目录，**不要求正文还在**。
  ///
  /// 漫画没有正文缓存（图片带 per-launch 能力值，不能落盘），所以它只能靠
  /// 目录判断能否跳过详情页续读。[cachedBook] 按「有没有可离线正文」回答，
  /// 对漫画恒为 null，因此单独开这个入口。未保存过目录时返回 null。
  Future<CachedBook?> savedCatalogue(String bookId);

  /// Chapters the automatic cache keeps before evicting the least recently read
  /// ones. Chapters written with `pinned: true` are outside this budget.
  int get chapterCapacity;
}

/// Optional generation fence for asynchronous download/read results. Callers
/// keep the token from before their network or file operation and submit the
/// result only if a cache clear has not advanced that generation.
abstract interface class ChapterCacheWriteFence {
  ChapterCacheWriteToken writeToken(String bookId);

  Future<bool> writeIfCurrent({
    required ChapterCacheWriteToken token,
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  });

  Future<bool> saveBookIfCurrent(
    CachedBook book, {
    required ChapterCacheWriteToken token,
  });
}

abstract interface class ChapterCacheIllustrationWriteFence {
  Future<bool> saveOfflineIllustrationIfCurrent(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes, {
    required ChapterCacheWriteToken token,
  });
}

class CachedBook {
  final String id;
  final String title;
  final String cover;
  final List<Chapter> chapters;

  CachedBook({
    required this.id,
    required this.title,
    this.cover = '',
    required List<Chapter> chapters,
  }) : chapters = List.unmodifiable(chapters);

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'cover': cover,
    'chapters': [
      for (final chapter in chapters)
        {
          'itemId': chapter.itemId,
          'title': chapter.title,
          'volumeName': chapter.volumeName,
          // Older catalogues restore an empty version; opening paragraph
          // comments resolves it from the online directory on demand.
          'version': chapter.version,
          if (chapter.wordCount != null) 'wordCount': chapter.wordCount,
          if (chapter.tag.isNotEmpty) 'tag': chapter.tag,
        },
    ],
  };

  static CachedBook? fromMap(dynamic raw) {
    if (raw is! Map || raw['id'] is! String || raw['chapters'] is! List) {
      return null;
    }
    final chapters = <Chapter>[];
    for (final value in raw['chapters'] as List) {
      if (value is! Map || value['itemId'] is! String) continue;
      final id = value['itemId'] as String;
      if (id.isEmpty) continue;
      chapters.add(
        Chapter(
          itemId: id,
          title: value['title']?.toString() ?? '',
          volumeName: value['volumeName']?.toString() ?? '',
          version: value['version']?.toString() ?? '',
          wordCount: value['wordCount'] is int && value['wordCount'] >= 0
              ? value['wordCount'] as int
              : null,
          tag: value['tag']?.toString() ?? '',
        ),
      );
    }
    if (chapters.isEmpty) return null;
    return CachedBook(
      id: raw['id'] as String,
      title: raw['title']?.toString() ?? '未知书籍',
      cover: raw['cover']?.toString() ?? '',
      chapters: chapters,
    );
  }
}

@immutable
class ChapterCacheStats {
  final int chapterCount;
  final int byteCount;

  const ChapterCacheStats({
    required this.chapterCount,
    required this.byteCount,
  });
}

class CachedBookSummary {
  final CachedBook book;
  final ChapterCacheStats stats;
  final bool pinned;

  /// IDs from the same scan as [stats], excluding catalogue-only chapters.
  final Set<String>? verifiedChapterIds;

  const CachedBookSummary(
    this.book,
    this.stats, {
    this.pinned = false,
    this.verifiedChapterIds,
  });
}

/// Stores chapter text and a small per-book catalogue.
///
/// The small catalogue serves shelf queries. Keep the body box lazy too:
/// reading the first chapter after launch must not decode and retain every
/// downloaded book on the UI isolate.
class ChapterCacheStore
    implements
        ChapterCache,
        ChapterCacheWriteFence,
        ChapterCacheIllustrationWriteFence {
  ChapterCacheStore({
    HiveInterface? hive,
    this.maxEntries = 500,
    this.maxBytes = 80 * 1024 * 1024,
    this.maxOfflineImageBytes = ChapterOfflineImages.defaultMaxTotalBytes,
    this.catalogTtl = const Duration(days: 30),
  }) : _hive = hive ?? Hive;

  static final ChapterCacheStore instance = ChapterCacheStore();
  static const _boxName = 'chapter_cache_v1';
  static const _catalogBoxName = 'chapter_cache_catalog_v1';

  final HiveInterface _hive;

  /// Chapters the automatic cache keeps before evicting the least recently read
  /// ones. What the user downloads is pinned and lives outside this budget, so
  /// a whole-book download is never truncated by it.
  final int maxEntries;

  /// The byte budget that goes with [maxEntries]; pinned downloads are outside
  /// it as well.
  final int maxBytes;

  /// Total byte budget across all offline chapter illustrations.
  final int maxOfflineImageBytes;

  @override
  int get chapterCapacity => maxEntries;

  /// Detached (catalogue-only) records untouched for this long are dropped.
  final Duration catalogTtl;
  final ValueNotifier<int> changes = ValueNotifier(0);
  final offlineImageChanges =
      ValueNotifier<({String? bookId, String? chapterId, String? url})?>(null);

  Future<LazyBox<dynamic>>? _opening;
  Future<Box<dynamic>>? _catalogOpening;
  bool _catalogMigrated = false;
  Future<void> _writes = Future<void>.value();
  int _clearRevision = 0;
  bool _clearingAll = false;
  final Set<String> _clearingBooks = {};
  int _clearAllOperations = 0;
  final Map<String, int> _bookClearOperations = {};
  final Map<String, int> _bookClearRevisions = {};
  final Map<String, int> _accessTimes = {};
  // Only retain eviction metadata, never chapter text. Once the automatic
  // cache is full, each newly fetched chapter would otherwise re-read up to
  // maxEntries bodies from disk. The metadata lives with the open box.
  bool _budgetChecked = false;
  // A damaged value retains a valid Hive key. Ignore it in subsequent
  // coverage checks until it is rewritten, removed, or the box is reopened.
  final _invalidChapterKeys = <String>{};
  final _trimMetadata = <String, ({int bytes, int accessedAt})>{};
  final Map<String, Map<String, int>> _pendingWordCounts = {};
  final Map<String, Future<void>> _wordCountFlushes = {};
  final _byteCounter = ChapterCacheByteCounter();
  late final _offlineImages = ChapterOfflineImages(_hive);
  int _lastAccessTime = 0;

  /// Number of texts encoded to measure their size, so a regression test can
  /// assert that a reopened cache reuses the persisted measurement instead of
  /// re-encoding every chapter.
  @visibleForTesting
  int get textEncodes => _byteCounter.encodes;

  @visibleForTesting
  Future<void> drainWritesForTesting() async {
    Future<void> pending;
    do {
      await Future.wait(_wordCountFlushes.values.toList());
      pending = _writes;
      await pending;
    } while (!identical(pending, _writes) || _wordCountFlushes.isNotEmpty);
    _writes = Future<void>.value();
    _opening = null;
    _catalogOpening = null;
    _catalogMigrated = false;
  }

  /// Drains pending writes, waits for any in-flight box opens and closes
  /// them. A background open (e.g. the shelf's unawaited cache scan) that
  /// finishes after `Hive.close()` would otherwise keep the `.lock` file
  /// handle until the process exits, so Windows cannot delete the temp dir.
  @visibleForTesting
  Future<void> closeForTesting() async {
    const limit = Duration(seconds: 10);
    Future<void> pending;
    do {
      await Future.wait(
        _wordCountFlushes.values.toList(),
      ).timeout(limit, onTimeout: () => throw StateError('stuck: flushes'));
      pending = _writes;
      await pending.timeout(
        limit,
        onTimeout: () => throw StateError('stuck: writes'),
      );
    } while (!identical(pending, _writes) || _wordCountFlushes.isNotEmpty);
    for (final (name, opening) in [
      ('opening', _opening),
      ('catalog', _catalogOpening),
    ]) {
      if (opening == null) continue;
      try {
        final box = await opening.timeout(
          limit,
          onTimeout: () => throw StateError('stuck: $name'),
        );
        if (box.isOpen) await box.close();
      } catch (_) {}
    }
    // Both closers are test-only; this call is the intended test path.
    // ignore: invalid_use_of_visible_for_testing_member
    await _offlineImages.closeForTesting();
    await drainWritesForTesting();
  }

  Future<LazyBox<dynamic>> _box() async {
    // Legacy catalogue migration temporarily owns the body box.
    await _catalogBox();
    if (_opening == null) {
      _trimMetadata.clear();
      _invalidChapterKeys.clear();
      _budgetChecked = false;
    }
    final box = await (_opening ??= AppHive.openLazyBox<dynamic>(
      _hive,
      _boxName,
      compactionStrategy: (entries, deleted) =>
          deleted >= 50 && deleted > entries ~/ 2,
    ));
    if (box.isOpen) return box;
    _opening = null;
    return _box();
  }

  Future<Box<dynamic>> _catalogBox() async {
    final box = await (_catalogOpening ??= AppHive.openBox<dynamic>(
      _hive,
      _catalogBoxName,
      compactionStrategy: (entries, deleted) =>
          deleted >= 50 && deleted > entries ~/ 2,
    ));
    if (!box.isOpen) {
      _catalogOpening = null;
      return _catalogBox();
    }
    if (!_catalogMigrated) {
      _catalogMigrated = true;
      try {
        await _migrateLegacyCatalogue(box);
      } catch (_) {
        _catalogMigrated = false;
        rethrow;
      }
    }
    return box;
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _writes.then((_) => action());
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _) {
        _opening = null;
      },
    );
    return operation;
  }

  Future<T> _serialize<T>(Future<T> Function(LazyBox<dynamic>) action) =>
      _enqueue(() async => action(await _box()));

  Future<T> _serializeCatalog<T>(Future<T> Function(Box<dynamic>) action) =>
      _enqueue(() async => action(await _catalogBox()));

  String _key(String bookId, String chapterId) =>
      'chapter:${jsonEncode([bookId, chapterId])}';

  List<String>? _chapterKeyParts(dynamic key) {
    if (key is! String || !key.startsWith('chapter:')) return null;
    try {
      final parts = jsonDecode(key.substring('chapter:'.length));
      if (parts is! List || parts.length < 2) return null;
      final bookId = parts[0];
      final chapterId = parts[1];
      if (bookId is! String || chapterId is! String) return null;
      return [bookId, chapterId];
    } catch (_) {
      return null;
    }
  }

  bool _isChapter(dynamic value) =>
      value is Map &&
      value['bookId'] is String &&
      (value['bookId'] as String).isNotEmpty &&
      value['chapterId'] is String &&
      (value['chapterId'] as String).isNotEmpty &&
      value['text'] is String &&
      (value['text'] as String).trim().isNotEmpty;

  bool _matchesChapter(dynamic raw, String bookId, String chapterId) =>
      _isChapter(raw) &&
      raw['bookId'] == bookId &&
      raw['chapterId'] == chapterId;

  int _bytes(Map entry) => _byteCounter.bytesOf(entry);

  int _accessedAt(Map entry) {
    final value = entry['accessedAt'];
    return value is num && value.isFinite && value >= 0 ? value.toInt() : 0;
  }

  int _touch(String key) {
    final now = DateTime.now().microsecondsSinceEpoch;
    // Several accesses can share a clock tick, especially on Windows.
    _lastAccessTime = now > _lastAccessTime ? now : _lastAccessTime + 1;
    return _accessTimes[key] = _lastAccessTime;
  }

  Map<String, dynamic> _map(dynamic raw) => <String, dynamic>{
    for (final item in (raw as Map).entries)
      if (item.key is String) item.key as String: item.value,
  };

  List<String> _cachedIds(Map record) => [
    for (final id in (record['cachedChapterIds'] as List? ?? const []))
      if (id is String && id.isNotEmpty) id,
  ];

  ChapterCacheStats _statsOf(Map record) => ChapterCacheStats(
    chapterCount: (record['cachedChapterCount'] as num?)?.toInt() ?? 0,
    // 只算正文；离线插图字节由 offlineIllustrationBytes 单独提供。
    byteCount: (record['cachedByteCount'] as num?)?.toInt() ?? 0,
  );

  @override
  Future<String?> read({required String bookId, required String chapterId}) =>
      _serialize((box) async {
        final key = _key(bookId, chapterId);
        final raw = await box.get(key);
        if (!_matchesChapter(raw, bookId, chapterId)) {
          return null;
        }
        final entry = _map(raw);
        final now = _touch(key);
        final lastSaved = _accessedAt(entry);
        if (now - lastSaved >= const Duration(hours: 1).inMicroseconds) {
          entry['accessedAt'] = now;
          try {
            await box.put(key, entry);
          } catch (_) {
            // Cached text is still readable if an access-time write fails.
          }
        }
        return entry['text'] as String;
      });

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => _serialize((box) async {
    await _writeChapter(
      box,
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
    );
  });

  @override
  ChapterCacheWriteToken writeToken(String bookId) => ChapterCacheWriteToken(
    bookId: bookId,
    clearRevision: _clearRevision,
    bookRevision: _bookClearRevisions[bookId] ?? 0,
  );

  bool _isWriteTokenCurrent(ChapterCacheWriteToken token) =>
      !_clearingAll &&
      !_clearingBooks.contains(token.bookId) &&
      token.clearRevision == _clearRevision &&
      token.bookRevision == (_bookClearRevisions[token.bookId] ?? 0);

  @override
  Future<bool> writeIfCurrent({
    required ChapterCacheWriteToken token,
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) => _serialize((box) async {
    if (token.bookId != bookId || !_isWriteTokenCurrent(token)) return false;
    return _writeChapter(
      box,
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
      token: token,
    );
  });

  Future<bool> _writeChapter(
    LazyBox<dynamic> box, {
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    required bool pinned,
    ChapterCacheWriteToken? token,
  }) async {
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    if (bookId.isEmpty || chapterId.isEmpty || text.trim().isEmpty) {
      return false;
    }
    final bytes = utf8.encode(text).length;
    if (bytes > maxBytes) throw StateError('该章节超过缓存容量上限');
    final key = _key(bookId, chapterId);
    if (!pinned && !_budgetChecked) {
      await _repairAutomaticBudget(box);
      if (token != null && !_isWriteTokenCurrent(token)) return false;
    }
    final hadPrevious = box.containsKey(key);
    final previous = await box.get(key);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    // Verification omits mismatched records. A replacement must neither
    // subtract their bytes from another chapter nor inherit a foreign pin.
    final previousValid = _matchesChapter(previous, bookId, chapterId);
    final previousBytes = previousValid ? _bytes(previous as Map) : 0;
    final wasPinned = previousValid && _isPinned(previous as Map);
    final keepPinned = pinned || wasPinned;
    // Replacing a value leaves the key count unchanged. Invalidate the
    // independent size check before touching the body, including a promotion
    // of an automatic chapter to a manual download.
    if (previousValid && !wasPinned && (previousBytes != bytes || keepPinned)) {
      final catalog = await _catalogBox();
      await catalog.put('size:$bookId', -1);
      _budgetChecked = false;
      if (token != null && !_isWriteTokenCurrent(token)) return false;
    }
    _trimMetadata.remove(key);
    final previousAccessTime = _accessTimes[key];
    final accessedAt = _touch(key);
    try {
      await box.put(key, {
        'bookId': bookId,
        'chapterId': chapterId,
        'title': title,
        'text': text,
        'bytes': bytes,
        'accessedAt': accessedAt,
        if (keepPinned) 'pinned': true,
      });
    } catch (_) {
      _restoreAccessTime(key, previousAccessTime);
      rethrow;
    }
    _invalidChapterKeys.remove(key);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    try {
      await _updateCatalogueAfterWrite(
        bookId: bookId,
        chapterId: chapterId,
        title: title,
        bytes: bytes,
        previousBytes: previousValid ? previousBytes : null,
        pinned: keepPinned,
      );
    } catch (error, stackTrace) {
      try {
        if (hadPrevious) {
          await box.put(key, previous);
        } else {
          await box.delete(key);
        }
      } catch (rollbackError) {
        _restoreAccessTime(key, previousAccessTime);
        Error.throwWithStackTrace(
          StateError('章节目录写入失败: $error；恢复旧章节缓存也失败: $rollbackError'),
          stackTrace,
        );
      }
      _restoreAccessTime(key, previousAccessTime);
      Error.throwWithStackTrace(error, stackTrace);
    }
    // A pinned write does not consume the automatic budget, so it cannot make
    // an unpinned chapter overflow. Skipping trim here avoids scanning a
    // whole-book cache once per downloaded chapter.
    if (!keepPinned) {
      try {
        await _trim(box, keepBook: bookId);
      } catch (_) {
        // The chapter and its catalogue entry are already committed. A cache
        // maintenance failure must not make the caller report this write as a
        // failed refresh after replacing the readable body.
      }
    }
    changes.value++;
    return true;
  }

  void _restoreAccessTime(String key, int? previous) {
    if (previous == null) {
      _accessTimes.remove(key);
    } else {
      _accessTimes[key] = previous;
    }
  }

  @override
  Future<void> saveBook(CachedBook book) => _serializeCatalog((box) async {
    await _saveBook(box, book);
  });

  @override
  Future<bool> saveBookIfCurrent(
    CachedBook book, {
    required ChapterCacheWriteToken token,
  }) => _serializeCatalog((box) async {
    if (token.bookId != book.id || !_isWriteTokenCurrent(token)) return false;
    await _saveBook(box, book);
    return true;
  });

  Future<void> _saveBook(Box<dynamic> box, CachedBook book) async {
    if (book.id.isEmpty || book.chapters.isEmpty) return;
    final record = book.toMap();
    final previous = box.get('book:${book.id}');
    if (previous is Map) {
      final old = CachedBook.fromMap(previous);
      final counts = {
        for (final chapter in old?.chapters ?? <Chapter>[])
          chapter.itemId: chapter.wordCount,
      };
      for (final row in record['chapters'] as List) {
        final count = counts[row['itemId']];
        if (row['wordCount'] == null && count != null) row['wordCount'] = count;
      }
      for (final field in const [
        'cachedChapterIds',
        'cachedChapterCount',
        'cachedByteCount',
        'offlineImageByteCount',
        'pinned',
        'lastAccessedAt',
      ]) {
        if (previous.containsKey(field)) record[field] = previous[field];
      }
    }
    record['cachedAt'] = DateTime.now().millisecondsSinceEpoch;
    record.putIfAbsent('cachedChapterIds', () => <String>[]);
    record.putIfAbsent('cachedChapterCount', () => 0);
    record.putIfAbsent('cachedByteCount', () => 0);
    await box.put('book:${book.id}', record);
    await _sweepCatalogues(box, keepBook: book.id);
  }

  /// Batches concurrent word-count backfills per book into one catalogue write
  /// and skips writing when no chapter row actually changed.
  Future<void> rememberWordCount(String bookId, String chapterId, int count) {
    if (bookId.isEmpty || chapterId.isEmpty || count < 0) {
      return Future<void>.value();
    }
    (_pendingWordCounts[bookId] ??= {})[chapterId] = count;
    return _wordCountFlushes[bookId] ??= Future<void>.microtask(
      () => _flushWordCounts(bookId),
    );
  }

  Future<void> _flushWordCounts(String bookId) =>
      _serializeCatalog((box) async {
        _wordCountFlushes.remove(bookId);
        final pending = _pendingWordCounts.remove(bookId);
        if (pending == null || pending.isEmpty) return;
        final key = 'book:$bookId';
        final raw = box.get(key);
        if (raw is! Map || raw['chapters'] is! List) return;
        final chapters = <Map<String, dynamic>>[];
        var changed = false;
        for (final row in raw['chapters'] as List) {
          if (row is! Map) continue;
          final itemId = row['itemId'];
          final count = itemId is String ? pending[itemId] : null;
          if (count != null && row['wordCount'] == null) {
            chapters.add({..._map(row), 'wordCount': count});
            changed = true;
          } else {
            chapters.add(_map(row));
          }
        }
        if (!changed) return;
        final record = _map(raw);
        record['chapters'] = chapters;
        await box.put(key, record);
      });

  Future<void> _updateCatalogueAfterWrite({
    required String bookId,
    required String chapterId,
    required String title,
    required int bytes,
    required int? previousBytes,
    required bool pinned,
  }) async {
    final box = await _catalogBox();
    final raw = box.get('book:$bookId');
    final record = raw is Map
        ? _map(raw)
        : <String, dynamic>{
            'id': bookId,
            'title': bookId,
            'cover': '',
            'chapters': <dynamic>[],
          };
    final ids = _cachedIds(record).toSet();
    final added = ids.add(chapterId);
    record['cachedChapterIds'] = ids.toList();
    record['cachedChapterCount'] = ids.length;
    final oldBytes = (record['cachedByteCount'] as num?)?.toInt() ?? 0;
    record['cachedByteCount'] =
        oldBytes + bytes - (added ? 0 : previousBytes ?? 0);
    record['pinned'] = record['pinned'] == true || pinned;
    record['lastAccessedAt'] = DateTime.now().millisecondsSinceEpoch;
    final chapters = record['chapters'];
    if (chapters is! List || chapters.isEmpty) {
      record['chapters'] = [
        {'itemId': chapterId, 'title': title, 'volumeName': '', 'version': ''},
      ];
    }
    await _storeCounts(box, bookId, record);
  }

  // Only automatic chapters spend this budget. Commit their independent
  // byte count alongside the catalogue, never in the chapter payload.
  Future<void> _storeCounts(
    Box<dynamic> catalog,
    String id,
    Map<String, dynamic> record,
  ) async {
    if (record['pinned'] == true || record['cachedChapterCount'] == 0) {
      if (catalog.containsKey('size:$id')) await catalog.delete('size:$id');
      await catalog.put('book:$id', record);
      return;
    }
    await catalog.putAll({
      'book:$id': record,
      'size:$id': record['cachedByteCount'],
    });
  }

  // Defer checking old catalogues until an automatic write needs the budget.
  // Never decode an unrelated whole-book download on a cold read.
  Future<void> _repairAutomaticBudget(LazyBox<dynamic> data) async {
    final catalog = await _catalogBox();
    final suspect = <String>{};
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = catalog.get(key);
      if (raw is! Map ||
          raw['pinned'] == true ||
          raw['cachedChapterCount'] == 0) {
        continue;
      }
      final id = key.substring('book:'.length);
      final size = catalog.get('size:$id');
      if (size is! int || size < 0 || size != raw['cachedByteCount']) {
        suspect.add(id);
      }
    }
    if (suspect.isNotEmpty) {
      await _rebuildCatalogueFromData(catalog, data, only: suspect);
    }
    _budgetChecked = true;
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) =>
      _serializeCatalog((box) async {
        await _ensureCatalogueCoverage(box);
        final record = box.get('book:$bookId');
        return record is Map ? _cachedIds(record).toSet() : <String>{};
      });

  Future<ChapterCacheStats> stats({String? bookId}) =>
      _serializeCatalog((box) async {
        await _ensureCatalogueCoverage(box);
        var chapters = 0;
        var bytes = 0;
        for (final key in box.keys) {
          if (key is! String || !key.startsWith('book:')) continue;
          if (bookId != null && key.substring('book:'.length) != bookId) {
            continue;
          }
          final raw = box.get(key);
          if (raw is! Map) continue;
          chapters += (raw['cachedChapterCount'] as num?)?.toInt() ?? 0;
          // 只算正文；离线插图字节由 offlineIllustrationBytes 单独提供，
          // 缓存页会把两者相加显示，这里再加会重复计算。
          bytes += (raw['cachedByteCount'] as num?)?.toInt() ?? 0;
        }
        return ChapterCacheStats(chapterCount: chapters, byteCount: bytes);
      });

  Future<List<CachedBookSummary>> books() => _serializeCatalog((box) async {
    await _ensureCatalogueCoverage(box);
    final books = <CachedBookSummary>[];
    for (final key in box.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = box.get(key);
      if (raw is! Map) continue;
      final stats = _statsOf(raw);
      if (stats.chapterCount <= 0) continue;
      final book = CachedBook.fromMap(raw);
      if (book == null) continue;
      books.add(CachedBookSummary(book, stats, pinned: raw['pinned'] == true));
    }
    books.sort(
      (a, b) => _bookSortKey(
        box,
        'book:${b.book.id}',
      ).compareTo(_bookSortKey(box, 'book:${a.book.id}')),
    );
    return books;
  });

  /// Reconcile the catalogue against stored bodies without loading the whole
  /// chapter box into memory. Only the aggregate tab pays for this scan.
  Future<List<CachedBookSummary>> verifiedBooks() => _serializeCatalog((
    catalog,
  ) async {
    final alreadyOpen = AppHive.isBoxOpen(_hive, _boxName);
    final data = alreadyOpen
        ? AppHive.lazyBox<dynamic>(_hive, _boxName)
        : await AppHive.openLazyBox<dynamic>(_hive, _boxName);
    try {
      _invalidChapterKeys.clear();
      final chapters = <String, List<Chapter>>{};
      final sizes = <String, int>{};
      for (final key in data.keys.toList()) {
        final parts = _chapterKeyParts(key);
        if (parts == null) continue;
        final raw = await data.get(key);
        if (!_matchesChapter(raw, parts[0], parts[1])) {
          _invalidChapterKeys.add(key as String);
          continue;
        }
        (chapters[parts[0]] ??= []).add(
          Chapter(
            itemId: parts[1],
            title: raw['title']?.toString() ?? '',
            volumeName: '',
          ),
        );
        sizes[parts[0]] =
            (sizes[parts[0]] ?? 0) + utf8.encode(raw['text'] as String).length;
      }
      final ids = {
        ...chapters.keys,
        for (final key in catalog.keys)
          if (key is String && key.startsWith('book:'))
            key.substring('book:'.length),
      };
      final result = <CachedBookSummary>[];
      for (final id in ids) {
        final raw = catalog.get('book:$id');
        final record = raw is Map ? _map(raw) : <String, dynamic>{};
        final bodies = chapters[id] ?? const <Chapter>[];
        final saved = CachedBook.fromMap(record);
        final known =
            saved?.chapters.map((c) => c.itemId).toSet() ?? <String>{};
        final book = CachedBook(
          id: id,
          title: saved?.title ?? id,
          cover: saved?.cover ?? '',
          chapters: [
            ...?saved?.chapters,
            ...bodies.where((c) => !known.contains(c.itemId)),
          ],
        );
        record.addAll(book.toMap());
        record['cachedChapterIds'] = [for (final c in bodies) c.itemId];
        record['cachedChapterCount'] = bodies.length;
        record['cachedByteCount'] = sizes[id] ?? 0;
        record['offlineImageByteCount'] = await _offlineImages.byteCountForBook(
          id,
        );
        // Keep catalogue-only records: manga navigation also owns them.
        await _storeCounts(catalog, id, record);
        if (bodies.isNotEmpty) {
          result.add(
            CachedBookSummary(
              book,
              _statsOf(record),
              pinned: record['pinned'] == true,
              verifiedChapterIds: {
                for (final chapter in bodies) chapter.itemId,
              },
            ),
          );
        }
      }
      await catalog.flush();
      return result;
    } finally {
      if (!alreadyOpen) await data.close();
    }
  });

  int _bookSortKey(Box<dynamic> box, String key) {
    final raw = box.get(key);
    if (raw is! Map) return 0;
    final value = raw['lastAccessedAt'] ?? raw['cachedAt'];
    return value is num && value.isFinite ? value.toInt() : 0;
  }

  @override
  Future<CachedBook?> cachedBook(String bookId) =>
      _serializeCatalog((box) async {
        if (bookId.isEmpty) return null;
        await _ensureCatalogueCoverage(box);
        final raw = box.get('book:$bookId');
        if (raw is! Map || _statsOf(raw).chapterCount <= 0) return null;
        return CachedBook.fromMap(raw);
      });

  @override
  Future<CachedBook?> savedCatalogue(String bookId) =>
      _serializeCatalog((box) async {
        if (bookId.isEmpty) return null;
        return CachedBook.fromMap(box.get('book:$bookId'));
      });

  Future<Uint8List?> offlineIllustration(
    String bookId,
    String chapterId,
    String url,
  ) => _offlineImages.read(bookId, chapterId, url);

  Future<Map<String, int>> offlineIllustrationBytes(Iterable<String> bookIds) {
    final ids = bookIds.toList(growable: false);
    if (ids.isEmpty) return Future<Map<String, int>>.value(const {});
    return _enqueue(() => _offlineImages.byteCountsByBook(ids));
  }

  Future<bool> hasOfflineIllustrations(
    String bookId,
    String chapterId,
    Iterable<String> urls,
  ) => _offlineImages.containsAll(bookId, chapterId, urls);

  int _totalOfflineImageBytes(Box<dynamic> catalog) {
    var total = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = catalog.get(key);
      if (raw is Map) {
        total += (raw['offlineImageByteCount'] as num?)?.toInt() ?? 0;
      }
    }
    return total;
  }

  Future<void> _adjustOfflineImageBytes(
    Box<dynamic> catalog,
    String bookId,
    int delta,
  ) async {
    if (delta == 0) return;
    final key = 'book:$bookId';
    final raw = catalog.get(key);
    if (raw is! Map) return;
    final record = _map(raw);
    final current = (record['offlineImageByteCount'] as num?)?.toInt() ?? 0;
    final next = current + delta;
    record['offlineImageByteCount'] = next < 0 ? 0 : next;
    await catalog.put(key, record);
  }

  Future<bool> saveOfflineIllustration(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes,
  ) => _serialize((box) async {
    return _saveOfflineIllustration(
      box,
      bookId: bookId,
      chapterId: chapterId,
      url: url,
      bytes: bytes,
    );
  });

  @override
  Future<bool> saveOfflineIllustrationIfCurrent(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes, {
    required ChapterCacheWriteToken token,
  }) => _serialize((box) async {
    if (token.bookId != bookId || !_isWriteTokenCurrent(token)) return false;
    return _saveOfflineIllustration(
      box,
      bookId: bookId,
      chapterId: chapterId,
      url: url,
      bytes: bytes,
      token: token,
    );
  });

  Future<bool> _saveOfflineIllustration(
    LazyBox<dynamic> box, {
    required String bookId,
    required String chapterId,
    required String url,
    required Uint8List bytes,
    ChapterCacheWriteToken? token,
  }) async {
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    final chapter = await box.get(_key(bookId, chapterId));
    // A clear made during the image transfer must not leave an orphan.
    if (!_isChapter(chapter) || !_isPinned(chapter as Map)) return false;
    final catalog = await _catalogBox();
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    final total = _totalOfflineImageBytes(catalog);
    if (total + bytes.length > maxOfflineImageBytes) {
      final existing =
          (await _offlineImages.read(bookId, chapterId, url))?.length ?? 0;
      if (total + bytes.length - existing > maxOfflineImageBytes) {
        return false;
      }
    }
    final delta = await _offlineImages.write(bookId, chapterId, url, bytes);
    if (token != null && !_isWriteTokenCurrent(token)) return false;
    await _adjustOfflineImageBytes(catalog, bookId, delta);
    offlineImageChanges.value = (
      bookId: bookId,
      chapterId: chapterId,
      url: url,
    );
    return true;
  }

  Future<bool> removeOfflineIllustration(
    String bookId,
    String chapterId,
    String url,
  ) => _enqueue(() async {
    final removed = await _offlineImages.remove(bookId, chapterId, url);
    if (removed <= 0) return false;
    final catalog = await _catalogBox();
    await _adjustOfflineImageBytes(catalog, bookId, -removed);
    return true;
  });

  Future<void> clear({String? bookId}) {
    if (bookId == null) {
      _clearAllOperations++;
      _clearingAll = true;
      _clearRevision++;
      _bookClearRevisions.clear();
    } else {
      _bookClearOperations.update(
        bookId,
        (operations) => operations + 1,
        ifAbsent: () => 1,
      );
      _clearingBooks.add(bookId);
      _bookClearRevisions.update(
        bookId,
        (revision) => revision + 1,
        ifAbsent: () => 1,
      );
    }
    return _serialize((box) async {
      try {
        final catalog = await _catalogBox();
        _trimMetadata.clear();
        await _offlineImages.clear(bookId: bookId);
        offlineImageChanges.value = (
          bookId: bookId,
          chapterId: null,
          url: null,
        );
        if (bookId == null) {
          await box.clear();
          await catalog.clear();
          _invalidChapterKeys.clear();
          _accessTimes.clear();
          _pendingWordCounts.clear();
        } else {
          await box.deleteAll([
            'book:$bookId',
            for (final key in box.keys)
              if ((_chapterKeyParts(key)?.first ?? '') == bookId) key,
          ]);
          await catalog.deleteAll(['book:$bookId', 'size:$bookId']);
          _invalidChapterKeys.removeWhere(
            (key) => _chapterKeyParts(key)?.first == bookId,
          );
          _pendingWordCounts.remove(bookId);
          _accessTimes.removeWhere((key, _) {
            final parts = _chapterKeyParts(key);
            return key == 'book:$bookId' ||
                (parts != null && parts[0] == bookId);
          });
        }
        await box.compact();
        await catalog.compact();
        changes.value++;
      } finally {
        // Also invalidate work that captured a token while deletion was
        // pending. A fresh user initiated download can start after clear ends.
        if (bookId == null) {
          _clearRevision++;
          _clearAllOperations--;
          _clearingAll = _clearAllOperations > 0;
        } else {
          _bookClearRevisions.update(
            bookId,
            (revision) => revision + 1,
            ifAbsent: () => 1,
          );
          final operations = (_bookClearOperations[bookId] ?? 1) - 1;
          if (operations <= 0) {
            _bookClearOperations.remove(bookId);
            _clearingBooks.remove(bookId);
          } else {
            _bookClearOperations[bookId] = operations;
          }
        }
      }
    });
  }

  /// A chapter the user asked to download, as opposed to one the reader cached
  /// on the way past: it is the user's own copy and the LRU pass leaves it be.
  bool _isPinned(Map entry) => entry['pinned'] == true;

  Future<void> _trim(LazyBox<dynamic> box, {required String keepBook}) async {
    final catalog = await _catalogBox();
    final pinnedBooks = <String>{};
    var complete = true;
    var indexed = 0;
    var automaticCount = 0;
    var automaticBytes = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = catalog.get(key);
      if (raw is! Map) continue;
      final count = raw['cachedChapterCount'];
      final bytes = raw['cachedByteCount'];
      if (count is! int || count < 0 || bytes is! int || bytes < count) {
        complete = false;
      } else {
        indexed += count;
        if (raw['pinned'] != true) {
          automaticCount += count;
          automaticBytes += bytes;
        }
      }
      if (raw['pinned'] == true) {
        pinnedBooks.add(key.substring('book:'.length));
      }
    }

    // Reading a new chapter writes it before the reader displays it. A lazy
    // get is disk I/O, so avoid a full eviction pass while under budget.
    // Old mixed boxes or incomplete catalogues still take the exact path.
    if (complete &&
        indexed + _invalidChapterKeys.length == box.length &&
        automaticCount <= maxEntries &&
        automaticBytes <= maxBytes) {
      await _sweepCatalogues(catalog, keepBook: keepBook);
      return;
    }

    final entries =
        <({String key, String bookId, int bytes, int accessedAt})>[];
    var totalBytes = 0;
    var scanned = 0;
    for (final key in box.keys) {
      // A large pinned download has no asynchronous gets to yield to the UI.
      if (++scanned % 256 == 0) await Future<void>.delayed(Duration.zero);
      final parts = _chapterKeyParts(key);
      if (parts == null ||
          pinnedBooks.contains(parts[0]) ||
          _invalidChapterKeys.contains(key)) {
        continue;
      }
      var meta = _trimMetadata[key];
      if (meta == null) {
        final raw = await box.get(key);
        if (!_matchesChapter(raw, parts[0], parts[1])) {
          _invalidChapterKeys.add(key as String);
          continue;
        }
        if (_isPinned(raw as Map)) continue;
        meta = (bytes: _bytes(raw), accessedAt: _accessedAt(raw));
        _trimMetadata[key as String] = meta;
      }
      totalBytes += meta.bytes;
      entries.add((
        key: key as String,
        bookId: parts[0],
        bytes: meta.bytes,
        accessedAt: _accessTimes[key] ?? meta.accessedAt,
      ));
    }
    entries.sort((a, b) => a.accessedAt.compareTo(b.accessedAt));
    final removed =
        <({String key, String bookId, int bytes, int accessedAt})>[];
    var remaining = entries.length;
    for (final entry in entries) {
      if (remaining <= maxEntries && totalBytes <= maxBytes) break;
      removed.add(entry);
      remaining--;
      totalBytes -= entry.bytes;
    }
    if (removed.isNotEmpty) {
      await box.deleteAll([for (final entry in removed) entry.key]);
      for (final entry in removed) {
        _accessTimes.remove(entry.key);
        _trimMetadata.remove(entry.key);
      }
      await _removeFromCatalogue(removed);
    }
    await _sweepCatalogues(await _catalogBox(), keepBook: keepBook);
  }

  Future<void> _removeFromCatalogue(
    List<({String key, String bookId, int bytes, int accessedAt})> removed,
  ) async {
    final box = await _catalogBox();
    final byBook = <String, List<({String chapterId, int bytes})>>{};
    for (final entry in removed) {
      final parts = _chapterKeyParts(entry.key);
      if (parts == null) continue;
      (byBook[parts[0]] ??= []).add((chapterId: parts[1], bytes: entry.bytes));
    }
    for (final item in byBook.entries) {
      final raw = box.get('book:${item.key}');
      if (raw is! Map) continue;
      final record = _map(raw);
      final ids = _cachedIds(record).toSet();
      var removedBytes = 0;
      for (final chapter in item.value) {
        ids.remove(chapter.chapterId);
        removedBytes += chapter.bytes;
      }
      record['cachedChapterIds'] = ids.toList();
      record['cachedChapterCount'] = ids.length;
      record['cachedByteCount'] =
          ((record['cachedByteCount'] as num?)?.toInt() ?? 0) - removedBytes;
      await _storeCounts(box, item.key, record);
    }
  }

  /// Drops catalogue records whose book has no cached chapters. A detached
  /// catalogue younger than [catalogTtl] may belong to a download still in
  /// progress, so it is kept; the rest age out, and the survivors are capped at
  /// [maxEntries] so browsing books online cannot grow Hive without bound.
  Future<void> _sweepCatalogues(Box<dynamic> box, {String? keepBook}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final ttl = catalogTtl.inMilliseconds;
    final detached = <({dynamic key, int cachedAt})>[];
    for (final key in box.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = box.get(key);
      if (raw is Map &&
          ((raw['cachedChapterCount'] as num?)?.toInt() ?? 0) > 0) {
        continue;
      }
      detached.add((
        key: key,
        cachedAt:
            raw is Map &&
                raw['cachedAt'] is num &&
                (raw['cachedAt'] as num).isFinite
            ? (raw['cachedAt'] as num).toInt()
            : 0,
      ));
    }
    if (detached.isEmpty) return;
    detached.sort((a, b) => a.cachedAt.compareTo(b.cachedAt));
    final keepKey = keepBook == null ? null : 'book:$keepBook';
    final doomed = <dynamic>{};
    var living = detached.length;
    for (final entry in detached) {
      if (entry.key != keepKey && now - entry.cachedAt >= ttl) {
        doomed.add(entry.key);
        living--;
      }
    }
    for (final entry in detached) {
      if (living <= maxEntries) break;
      if (entry.key == keepKey || doomed.contains(entry.key)) continue;
      doomed.add(entry.key);
      living--;
    }
    if (doomed.isEmpty) return;
    await box.deleteAll(doomed);
  }

  /// Reconciles debris left by old versions or by tests that write the
  /// chapter box directly. Production writes keep the catalogue exact; this
  /// pass only runs when the chapter box is already open (so it can never be
  /// the thing that opens a 200 MB box on the UI isolate).
  Future<void> _ensureCatalogueCoverage(Box<dynamic> catalog) async {
    final data = AppHive.isBoxOpen(_hive, _boxName)
        ? AppHive.lazyBox<dynamic>(_hive, _boxName)
        : null;
    if (data == null) return;

    var catalogCount = 0;
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = catalog.get(key);
      if (raw is Map) {
        catalogCount += (raw['cachedChapterCount'] as num?)?.toInt() ?? 0;
      }
    }
    var dataCount = 0;
    for (final key in data.keys) {
      if (!_invalidChapterKeys.contains(key) && _chapterKeyParts(key) != null) {
        dataCount++;
      }
    }
    if (catalogCount == dataCount) return;
    await _rebuildCatalogueFromData(catalog, data);
  }

  Future<void> _rebuildCatalogueFromData(
    Box<dynamic> catalog,
    LazyBox<dynamic> data, {
    Set<String>? only,
  }) async {
    final records = <String, Map<String, dynamic>>{};
    for (final key in catalog.keys) {
      if (key is! String || !key.startsWith('book:')) continue;
      final raw = catalog.get(key);
      if (raw is Map &&
          (only == null || only.contains(key.substring('book:'.length)))) {
        records[key] = _map(raw);
      }
    }

    // Include books whose last body was lost or is no longer valid.
    final counts = {
      for (final key in records.keys) key.substring('book:'.length): 0,
    };
    final bytes = <String, int>{};
    final pinned = <String>{};
    final chapters = <String, List<Map<String, dynamic>>>{};
    var scanned = 0;
    for (final key in data.keys) {
      if (++scanned % 256 == 0) await Future<void>.delayed(Duration.zero);
      final parts = _chapterKeyParts(key);
      if (parts == null || (only != null && !only.contains(parts[0]))) continue;
      final raw = await data.get(key);
      if (!_matchesChapter(raw, parts[0], parts[1])) {
        _invalidChapterKeys.add(key as String);
        continue;
      }
      _invalidChapterKeys.remove(key);
      final bookId = parts[0];
      counts[bookId] = (counts[bookId] ?? 0) + 1;
      bytes[bookId] = (bytes[bookId] ?? 0) + _bytes(raw as Map);
      if (_isPinned(raw)) pinned.add(bookId);
      (chapters[bookId] ??= <Map<String, dynamic>>[]).add({
        'itemId': parts[1],
        'title': raw['title']?.toString() ?? '',
        'volumeName': '',
        'version': '',
      });
    }

    for (final item in counts.entries) {
      final key = 'book:${item.key}';
      final record =
          records[key] ??
          <String, dynamic>{
            'id': item.key,
            'title': item.key,
            'cover': '',
            'chapters': <dynamic>[],
            'cachedAt': DateTime.now().millisecondsSinceEpoch,
          };
      record['cachedChapterIds'] = [
        for (final chapter in chapters[item.key] ?? const []) chapter['itemId'],
      ];
      record['cachedChapterCount'] = item.value;
      record['cachedByteCount'] = bytes[item.key] ?? 0;
      if (pinned.contains(item.key)) record['pinned'] = true;
      if (record['chapters'] is! List || (record['chapters'] as List).isEmpty) {
        record['chapters'] = chapters[item.key] ?? <Map<String, dynamic>>[];
      }
      await _storeCounts(catalog, item.key, record);
    }
  }

  /// Copies old `book:` records from the monolithic v1 box into the new
  /// catalogue box. The old box is opened lazily, so only the small book
  /// records are read here; chapter values are read to compute the
  /// per-book byte totals and are never kept in memory after the pass.
  Future<void> _migrateLegacyCatalogue(Box<dynamic> catalog) async {
    final exists = await AppHive.boxExists(_hive, _boxName);
    if (!exists) return;
    if (catalog.isNotEmpty) return;

    final old = await AppHive.openLazyBox<dynamic>(_hive, _boxName);
    try {
      final keys = old.keys.toList();
      final bookKeys = <String>[];
      final chapterKeys = <dynamic>[];
      for (final key in keys) {
        if (key is! String) continue;
        if (key.startsWith('book:')) {
          bookKeys.add(key);
        } else if (key.startsWith('chapter:')) {
          chapterKeys.add(key);
        }
      }

      final counts = <String, int>{};
      final bytes = <String, int>{};
      final pinned = <String>{};
      final chapters = <String, List<Map<String, dynamic>>>{};
      for (final key in chapterKeys) {
        final parts = _chapterKeyParts(key);
        final raw = await old.get(key);
        if (parts == null || !_isChapter(raw)) continue;
        final bookId = parts[0];
        counts[bookId] = (counts[bookId] ?? 0) + 1;
        bytes[bookId] = (bytes[bookId] ?? 0) + _bytes(raw as Map);
        if (_isPinned(raw)) pinned.add(bookId);
        (chapters[bookId] ??= <Map<String, dynamic>>[]).add({
          'itemId': parts[1],
          'title': raw['title']?.toString() ?? '',
          'volumeName': '',
          'version': '',
        });
      }

      final records = <String, dynamic>{};
      for (final key in bookKeys) {
        final raw = await old.get(key);
        if (raw is! Map) continue;
        final bookId = key.substring('book:'.length);
        final record = _map(raw);
        record['cachedChapterIds'] = [
          for (final chapter in chapters[bookId] ?? const []) chapter['itemId'],
        ];
        record['cachedChapterCount'] = counts[bookId] ?? 0;
        record['cachedByteCount'] = bytes[bookId] ?? 0;
        if (pinned.contains(bookId)) record['pinned'] = true;
        if (record['chapters'] is! List ||
            (record['chapters'] as List).isEmpty) {
          record['chapters'] = chapters[bookId] ?? <Map<String, dynamic>>[];
        }
        records[key] = record;
      }
      for (final item in chapters.entries) {
        final key = 'book:${item.key}';
        if (records.containsKey(key)) continue;
        records[key] = {
          'id': item.key,
          'title': item.key,
          'cover': '',
          'chapters': item.value,
          'cachedChapterIds': [
            for (final chapter in item.value) chapter['itemId'],
          ],
          'cachedChapterCount': counts[item.key] ?? 0,
          'cachedByteCount': bytes[item.key] ?? 0,
          'cachedAt': DateTime.now().millisecondsSinceEpoch,
        };
      }
      if (records.isNotEmpty) await catalog.putAll(records);
    } finally {
      await old.close();
    }
  }
}

String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return '${kib.toStringAsFixed(kib < 10 ? 1 : 0)} KB';
  final mib = kib / 1024;
  return '${mib.toStringAsFixed(mib < 10 ? 1 : 0)} MB';
}
