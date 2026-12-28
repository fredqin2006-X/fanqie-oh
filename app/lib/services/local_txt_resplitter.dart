import 'dart:io';

import '../models/txt_toc_rule.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'reader_bookmark_store.dart';
import 'reader_history.dart';
import 'reader_style_store.dart';
import 'reader_underline_store.dart';
import 'shelf_store.dart';
import 'txt_toc_rule_store.dart';
import 'txt_toc_splitter.dart';

class TxtResplitResult {
  const TxtResplitResult({
    required this.book,
    required this.newChapterIndex,
    required this.newTextOffset,
    required this.migratedBookmarks,
    required this.migratedUnderlines,
  });

  final ImportedBook book;
  final int newChapterIndex;
  final int newTextOffset;
  final int migratedBookmarks;
  final int migratedUnderlines;
}

/// Re-splits an imported TXT book using a chosen or custom TOC rule while
/// preserving its `bookId`, shelf membership, reading position, bookmarks, and
/// underlines, and clearing stale chapter-content edits that would mismatch.
class LocalTxtResplitter {
  const LocalTxtResplitter._();

  static Future<TxtResplitResult> resplit({
    required String bookId,
    TxtTocRule? rule,
    String? customPattern,
    int? currentChapterIndex,
    int? currentTextOffset,
    ImportedBookStore? bookStore,
    ReaderStore? readerStore,
    ReaderBookmarkStore? bookmarkStore,
    ReaderUnderlineStore? underlineStore,
    ShelfStore? shelfStore,
  }) async {
    final store = bookStore ?? ImportedBookStore.instance;
    final existing = await store.book(bookId);
    if (existing == null || existing.format != 'txt') {
      throw const FormatException('仅支持对本地 TXT 书籍重切目录');
    }

    // Read old chapter texts before mutating files so offsets can be mapped.
    final oldChapterTexts = <String>[];
    for (final fileName in existing.chapterFiles) {
      final f = File('${existing.directory}${Platform.pathSeparator}$fileName');
      oldChapterTexts.add(await f.exists() ? await f.readAsString() : '');
    }

    final normalizedSource = normalizeTxtSource(
      await store.readTxtSource(bookId),
    );
    await TxtTocRuleStore.instance.load();
    final split = await TxtTocSplitter.splitInIsolate(
      normalizedSource,
      explicitRule: rule,
      customPattern: customPattern,
      enabledRules: TxtTocRuleStore.instance.enabledRules,
    );

    // Build global-text offset spans for old and new chapters.
    final oldSpans = _locateChapterSpans(normalizedSource, oldChapterTexts);
    final newTexts = [for (final ch in split.chapters) ch.text];
    final newSpans = _locateChapterSpans(normalizedSource, newTexts);

    // Resolve reading position to preserve.
    final resolvedReaderStore = readerStore ?? LibraryStore.instance;
    var oldIdx = currentChapterIndex ?? 0;
    var oldOff = currentTextOffset ?? 0;
    Map<String, dynamic>? savedHistory;
    try {
      savedHistory = await ReaderHistory(resolvedReaderStore).load(bookId);
      if (currentChapterIndex == null && savedHistory != null) {
        final savedChapterId = savedHistory['chapterId']?.toString() ?? '';
        final foundIdx = existing.chapters.indexWhere(
          (c) => c.itemId == savedChapterId,
        );
        if (foundIdx >= 0) {
          oldIdx = foundIdx;
        } else if (savedHistory['episode'] is num) {
          oldIdx = (savedHistory['episode'] as num).toInt().clamp(
            0,
            existing.chapters.length - 1,
          );
        }
        if (savedHistory['textOffset'] is num) {
          oldOff = (savedHistory['textOffset'] as num).toInt();
        }
      }
    } catch (_) {}

    final globalPos = _toGlobalOffset(oldIdx, oldOff, oldSpans);
    final mappedPos = _fromGlobalOffset(globalPos, newSpans);

    // Commit new chapters atomically on disk.
    final updatedBook = await store.replaceTxtChapters(
      bookId: bookId,
      normalizedSource: normalizedSource,
      split: split,
    );

    // Clear stale manual chapter content edits for this book so old chapter
    // indices never overwrite newly split chapters.
    try {
      await ReaderStyleStore.instance.load();
      final bookCfg = ReaderStyleStore.instance.book(bookId);
      if (bookCfg.values.containsKey('chapterContentEdits')) {
        await ReaderStyleStore.instance.updateBook(bookId, {
          'chapterContentEdits': const <String, String>{},
        });
      }
    } catch (_) {}

    // Update shelf chapter count without touching addedAt.
    try {
      final shelf = shelfStore ?? ShelfStore.instance;
      if (shelf.contains('book', bookId)) {
        await shelf.add(updatedBook.toMediaItem());
      }
    } catch (_) {}

    // Migrate reading progress.
    try {
      final newChapter = updatedBook.chapters[mappedPos.index];
      final chapterLen = newTexts[mappedPos.index].length;
      final chapterFraction = chapterLen > 0
          ? (mappedPos.offset / chapterLen).clamp(0.0, 1.0)
          : 0.0;
      final progress = updatedBook.chapters.isEmpty
          ? 0.0
          : ((mappedPos.index + chapterFraction) / updatedBook.chapters.length)
                .clamp(0.0, 1.0);
      await ReaderHistory(resolvedReaderStore).save({
        ...?savedHistory,
        'id': bookId,
        'kind': 'book',
        'title': updatedBook.title,
        'chapterId': newChapter.itemId,
        'chapterTitle': newChapter.title,
        'episode': mappedPos.index,
        'chapterCount': updatedBook.chapters.length,
        'textOffset': mappedPos.offset,
        'positionVersion': 2,
        'progress': progress,
        'time': DateTime.now().millisecondsSinceEpoch,
      }, createHistory: savedHistory != null);
    } catch (_) {}

    // Migrate bookmarks.
    var migratedBookmarks = 0;
    final bStore = bookmarkStore ?? ReaderBookmarkStore.instance;
    try {
      final marks = await bStore.loadBook(bookId);
      for (final mark in marks) {
        final idx = existing.chapters.indexWhere(
          (c) => c.itemId == mark.chapterId,
        );
        if (idx < 0) continue;
        final g = _toGlobalOffset(idx, mark.sourceOffset, oldSpans);
        final next = _fromGlobalOffset(g, newSpans);
        final nextChapter = updatedBook.chapters[next.index];
        final remapped = ReaderBookmark(
          bookId: bookId,
          chapterId: nextChapter.itemId,
          title: nextChapter.title,
          text: mark.text,
          note: mark.note,
          sourceOffset: next.offset,
          createdAt: mark.createdAt,
        );
        if (remapped.key != mark.key) {
          await bStore.remove(mark.key);
          await bStore.add(remapped);
        }
        migratedBookmarks++;
      }
    } catch (_) {}

    // Migrate range underlines by matching snippet in new chapter text.
    var migratedUnderlines = 0;
    final uStore = underlineStore ?? ReaderUnderlineStore.instance;
    try {
      for (var oi = 0; oi < existing.chapters.length; oi++) {
        final oldChapterId = existing.chapters[oi].itemId;
        final ranges = await uStore.loadRanges(bookId, oldChapterId);
        for (final range in ranges) {
          final g = _toGlobalOffset(oi, range.start, oldSpans);
          final next = _fromGlobalOffset(g, newSpans);
          final targetText = newTexts[next.index];
          final hitStart = targetText.indexOf(range.text);
          if (hitStart < 0) continue;
          final remapped = ReaderRangeUnderline(
            bookId: bookId,
            chapterId: updatedBook.chapters[next.index].itemId,
            start: hitStart,
            end: hitStart + range.text.length,
            text: range.text,
            createdAt: range.createdAt,
          );
          if (remapped.key != range.key) {
            await uStore.remove(range.key);
            await uStore.addRange(remapped);
          }
          migratedUnderlines++;
        }
      }
    } catch (_) {}

    return TxtResplitResult(
      book: updatedBook,
      newChapterIndex: mappedPos.index,
      newTextOffset: mappedPos.offset,
      migratedBookmarks: migratedBookmarks,
      migratedUnderlines: migratedUnderlines,
    );
  }

  static List<({int start, int end})> _locateChapterSpans(
    String fullText,
    List<String> chapterTexts,
  ) {
    final spans = <({int start, int end})>[];
    var cursor = 0;
    for (final text in chapterTexts) {
      if (text.isEmpty) {
        spans.add((start: cursor, end: cursor));
        continue;
      }
      final probe = text.length > 48 ? text.substring(0, 48) : text;
      final found = fullText.indexOf(probe, cursor);
      final start = found >= 0 ? found : cursor;
      final end = (start + text.length).clamp(start, fullText.length);
      spans.add((start: start, end: end));
      cursor = end;
    }
    return spans;
  }

  static int _toGlobalOffset(
    int chapterIndex,
    int localOffset,
    List<({int start, int end})> spans,
  ) {
    if (spans.isEmpty) return 0;
    final clampedIndex = chapterIndex.clamp(0, spans.length - 1);
    final span = spans[clampedIndex];
    final clampedLocal = localOffset.clamp(0, span.end - span.start);
    return span.start + clampedLocal;
  }

  static ({int index, int offset}) _fromGlobalOffset(
    int globalOffset,
    List<({int start, int end})> spans,
  ) {
    if (spans.isEmpty) return (index: 0, offset: 0);
    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      if (globalOffset < span.end || i == spans.length - 1) {
        final local = (globalOffset - span.start).clamp(
          0,
          span.end - span.start,
        );
        return (index: i, offset: local);
      }
    }
    return (index: 0, offset: 0);
  }
}
