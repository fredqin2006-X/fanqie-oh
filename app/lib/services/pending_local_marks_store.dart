import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/reader_marks_backup.dart';
import 'imported_book_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_underline_store.dart';
import 'app_hive.dart';

/// Restored bookmarks and underlines for a locally imported book whose random
/// `local_*` id does not yet exist on this device. Held out of the live stores
/// until the user explicitly binds them to an imported local book.
@immutable
class PendingLocalBookMarks {
  PendingLocalBookMarks({
    required this.sourceBookId,
    required this.title,
    this.author = '',
    this.format = '',
    this.chapterCount = 0,
    required Iterable<ReaderBookmark> bookmarks,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> selections,
    required this.savedAt,
  }) : bookmarks = List.unmodifiable(bookmarks),
       paragraphs = List.unmodifiable(paragraphs),
       selections = List.unmodifiable(selections);

  final String sourceBookId;
  final String title;
  final String author;
  final String format;
  final int chapterCount;
  final List<ReaderBookmark> bookmarks;
  final List<ReaderUnderline> paragraphs;
  final List<ReaderRangeUnderline> selections;
  final int savedAt;

  int get underlineCount => paragraphs.length + selections.length;
  int get totalMarks => bookmarks.length + underlineCount;
  bool get isEmpty => totalMarks == 0;

  String get displayTitle =>
      title.trim().isNotEmpty ? title.trim() : sourceBookId;

  Map<String, dynamic> toMap() => {
    'sourceBookId': sourceBookId,
    'title': title,
    'author': author,
    'format': format,
    'chapterCount': chapterCount,
    'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'selections': selections.map((item) => item.toMap()).toList(),
    'savedAt': savedAt,
  };

  static PendingLocalBookMarks? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final sourceBookId = raw['sourceBookId'];
    final title = raw['title'];
    final author = raw['author'] ?? '';
    final format = raw['format'] ?? '';
    final chapterCount = raw['chapterCount'] ?? 0;
    final savedAt = raw['savedAt'] ?? 0;
    if (sourceBookId is! String ||
        !sourceBookId.startsWith('local_') ||
        title is! String ||
        author is! String ||
        format is! String ||
        chapterCount is! int ||
        chapterCount < 0 ||
        savedAt is! int ||
        savedAt < 0) {
      return null;
    }
    try {
      final marks = ReaderMarksBackup.fromJson({
        'bookmarks': raw['bookmarks'] ?? const <Object>[],
        'paragraphs': raw['paragraphs'] ?? const <Object>[],
        'selections': raw['selections'] ?? const <Object>[],
      });
      if (marks.isEmpty) return null;
      return PendingLocalBookMarks(
        sourceBookId: sourceBookId,
        title: title,
        author: author,
        format: format,
        chapterCount: chapterCount,
        bookmarks: marks.bookmarks,
        paragraphs: marks.paragraphs,
        selections: marks.selections,
        savedAt: savedAt,
      );
    } on FormatException {
      return null;
    }
  }

  /// True when [candidate] has the same book title (and chapter count when
  /// recorded), used to surface a recommended match in the rebind picker.
  static bool isLikelyMatch(
    PendingLocalBookMarks pending,
    ImportedBook candidate,
  ) {
    final wanted = pending.title.trim();
    if (wanted.isEmpty || candidate.title.trim() != wanted) return false;
    return pending.chapterCount == 0 ||
        candidate.chapters.length == pending.chapterCount;
  }

  /// Rewrites `oldBookId:chapter:<n>` chapter ids produced by
  /// [ImportedBookStore] to point at [newBookId].
  static String rebindChapterId(
    String chapterId,
    String oldBookId,
    String newBookId,
  ) {
    final prefix = '$oldBookId:';
    if (chapterId.startsWith(prefix)) {
      return '$newBookId:${chapterId.substring(prefix.length)}';
    }
    return chapterId;
  }
}

/// Device-only staging box for local-book reading marks restored from a backup
/// before the matching local TXT/EPUB book is bound on this device.
class PendingLocalMarksStore {
  PendingLocalMarksStore({HiveInterface? hive}) : _hive = hive ?? Hive;

  static final PendingLocalMarksStore instance = PendingLocalMarksStore();
  static bool hiveReady = false;
  static const _boxName = 'pending_local_marks_v1';

  final HiveInterface _hive;
  final ValueNotifier<int> changes = ValueNotifier(0);
  Future<Box<dynamic>>? _opening;
  Future<void> _writes = Future<void>.value();

  Future<Box<dynamic>?> _box({bool create = false}) async {
    if (!hiveReady) {
      if (create) throw StateError('待绑定阅读标记存储尚未就绪');
      return null;
    }
    if (!create &&
        _opening == null &&
        !await AppHive.boxExists(_hive, _boxName)) {
      return null;
    }
    try {
      final box = await (_opening ??= AppHive.openBox<dynamic>(
        _hive,
        _boxName,
      ));
      if (box.isOpen) return box;
      _opening = null;
      final reopened = await (_opening = AppHive.openBox<dynamic>(
        _hive,
        _boxName,
      ));
      if (!reopened.isOpen) throw StateError('待绑定阅读标记存储已关闭');
      return reopened;
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<T> _serialize<T>(
    Future<T> Function(Box<dynamic>?) action, {
    bool create = false,
  }) {
    final operation = _writes.then(
      (_) async => action(await _box(create: create)),
    );
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<List<PendingLocalBookMarks>> list() => _serialize((box) async {
    if (box == null) return const [];
    final items = <PendingLocalBookMarks>[];
    for (final raw in box.values) {
      final item = PendingLocalBookMarks.fromMap(raw);
      if (item != null) items.add(item);
    }
    items.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return List.unmodifiable(items);
  });

  Future<int> count() async => (await list()).length;

  /// Merges [groups] by `sourceBookId`, deduplicating marks by their key so
  /// re-importing the same backup is idempotent.
  Future<void> putAll(Iterable<PendingLocalBookMarks> groups) =>
      _serialize((box) async {
        final entries = <String, Map<String, dynamic>>{};
        for (final incoming in groups) {
          if (incoming.isEmpty) continue;
          final existing = PendingLocalBookMarks.fromMap(
            box!.get(incoming.sourceBookId),
          );
          final merged = existing == null
              ? incoming
              : _mergeGroup(existing, incoming);
          entries[merged.sourceBookId] = merged.toMap();
        }
        if (entries.isEmpty) return;
        await box!.putAll(entries);
        changes.value++;
      }, create: true);

  Future<void> delete(String sourceBookId) => _serialize((box) async {
    if (box == null || !box.containsKey(sourceBookId)) return;
    await box.delete(sourceBookId);
    changes.value++;
  });

  Future<void> clear() => _serialize((box) async {
    if (box == null || box.isEmpty) return;
    await box.clear();
    changes.value++;
  });

  /// Rebinds the pending marks of [sourceBookId] to [target], rewriting both
  /// `bookId` and `chapterId` prefixes and checking that target chapters exist.
  Future<({int bookmarks, int underlines, int skipped})> rebindToLocalBook(
    String sourceBookId,
    ImportedBook target, {
    ReaderBookmarkStore? bookmarkStore,
    ReaderUnderlineStore? underlineStore,
  }) async {
    final pending = await _serialize(
      (box) async => PendingLocalBookMarks.fromMap(box?.get(sourceBookId)),
    );
    if (pending == null) {
      throw StateError('找不到该本地书的待绑定记录');
    }
    final validChapterIds = {
      for (final chapter in target.chapters) chapter.itemId,
    };
    final reboundBookmarks = <ReaderBookmark>[];
    final reboundParagraphs = <ReaderUnderline>[];
    final reboundSelections = <ReaderRangeUnderline>[];
    var skipped = 0;

    for (final mark in pending.bookmarks) {
      final chapterId = PendingLocalBookMarks.rebindChapterId(
        mark.chapterId,
        pending.sourceBookId,
        target.id,
      );
      if (!validChapterIds.contains(chapterId)) {
        skipped++;
        continue;
      }
      reboundBookmarks.add(
        ReaderBookmark(
          bookId: target.id,
          chapterId: chapterId,
          title: mark.title,
          text: mark.text,
          note: mark.note,
          sourceOffset: mark.sourceOffset,
          createdAt: mark.createdAt,
        ),
      );
    }
    for (final mark in pending.paragraphs) {
      final chapterId = PendingLocalBookMarks.rebindChapterId(
        mark.chapterId,
        pending.sourceBookId,
        target.id,
      );
      if (!validChapterIds.contains(chapterId)) {
        skipped++;
        continue;
      }
      reboundParagraphs.add(
        ReaderUnderline(
          bookId: target.id,
          chapterId: chapterId,
          paraIndex: mark.paraIndex,
          blockIndex: mark.blockIndex,
          text: mark.text,
          createdAt: mark.createdAt,
          color: mark.color,
          note: mark.note,
        ),
      );
    }
    for (final mark in pending.selections) {
      final chapterId = PendingLocalBookMarks.rebindChapterId(
        mark.chapterId,
        pending.sourceBookId,
        target.id,
      );
      if (!validChapterIds.contains(chapterId)) {
        skipped++;
        continue;
      }
      reboundSelections.add(
        ReaderRangeUnderline(
          bookId: target.id,
          chapterId: chapterId,
          start: mark.start,
          end: mark.end,
          text: mark.text,
          createdAt: mark.createdAt,
          color: mark.color,
          note: mark.note,
        ),
      );
    }

    if (reboundBookmarks.isEmpty &&
        reboundParagraphs.isEmpty &&
        reboundSelections.isEmpty) {
      throw StateError('目标本地书章节与待绑定标记不匹配，请确认选择了同一本书');
    }

    final bookmarks = bookmarkStore ?? ReaderBookmarkStore.instance;
    final underlines = underlineStore ?? ReaderUnderlineStore.instance;
    if (reboundBookmarks.isNotEmpty) {
      await bookmarks.mergeBackup(reboundBookmarks, dryRun: true);
    }
    if (reboundParagraphs.isNotEmpty || reboundSelections.isNotEmpty) {
      await underlines.mergeBackup(
        reboundParagraphs,
        reboundSelections,
        dryRun: true,
      );
    }
    final mergedBookmarks = reboundBookmarks.isEmpty
        ? 0
        : await bookmarks.mergeBackup(reboundBookmarks);
    final mergedUnderlines =
        reboundParagraphs.isEmpty && reboundSelections.isEmpty
        ? 0
        : await underlines.mergeBackup(reboundParagraphs, reboundSelections);
    await delete(sourceBookId);
    return (
      bookmarks: mergedBookmarks,
      underlines: mergedUnderlines,
      skipped: skipped,
    );
  }

  static PendingLocalBookMarks _mergeGroup(
    PendingLocalBookMarks existing,
    PendingLocalBookMarks incoming,
  ) {
    final bookmarks = <String, ReaderBookmark>{
      for (final item in existing.bookmarks) item.key: item,
      for (final item in incoming.bookmarks) item.key: item,
    };
    final paragraphs = <String, ReaderUnderline>{
      for (final item in existing.paragraphs) item.key: item,
      for (final item in incoming.paragraphs) item.key: item,
    };
    final selections = <String, ReaderRangeUnderline>{
      for (final item in existing.selections) item.key: item,
      for (final item in incoming.selections) item.key: item,
    };
    return PendingLocalBookMarks(
      sourceBookId: existing.sourceBookId,
      title: incoming.title.trim().isNotEmpty ? incoming.title : existing.title,
      author: incoming.author.trim().isNotEmpty
          ? incoming.author
          : existing.author,
      format: incoming.format.trim().isNotEmpty
          ? incoming.format
          : existing.format,
      chapterCount: incoming.chapterCount > 0
          ? incoming.chapterCount
          : existing.chapterCount,
      bookmarks: bookmarks.values,
      paragraphs: paragraphs.values,
      selections: selections.values,
      savedAt: incoming.savedAt >= existing.savedAt
          ? incoming.savedAt
          : existing.savedAt,
    );
  }
}
