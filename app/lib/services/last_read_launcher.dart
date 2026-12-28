import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../pages/cached_book_reader.dart';
import '../pages/detail_page.dart';
import '../pages/pdf_reader_page.dart';
import '../pages/reader_page.dart';
import '../pages/shuqi_detail_page.dart';
import 'book_open_preferences.dart';
import 'chapter_cache_store.dart';
import 'connectivity_status.dart';
import 'imported_book_store.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'plugin_manager.dart';
import 'reader_chapter_order.dart';
import 'reader_history.dart';

/// Opens a local imported TXT/EPUB book directly in [ReaderPage] at its saved
/// position. Returns `false` if the local book files are missing or empty.
Future<bool> openLocalBook(
  BuildContext context,
  MediaItem item, {
  ReaderStore? readerStore,
  ImportedBookStore? bookStore,
}) async {
  final store = bookStore ?? ImportedBookStore.instance;
  final book = await store.book(item.id);
  if (!context.mounted) return false;
  if (book == null || book.chapters.isEmpty) return false;
  final resolvedStore = readerStore ?? LibraryStore.instance;
  Map<String, dynamic>? saved;
  try {
    saved = await ReaderHistory(resolvedStore).load(book.id);
  } catch (_) {}
  if (!context.mounted) return false;
  var startIndex = book.chapters.indexWhere(
    (chapter) => chapter.itemId == saved?['chapterId']?.toString(),
  );
  if (startIndex < 0) {
    await ReaderChapterOrder.instance.load();
    if (!context.mounted) return false;
    final episode = num.tryParse(saved?['episode']?.toString() ?? '');
    if (episode != null && episode.isFinite) {
      final clamped = episode.toInt().clamp(0, book.chapters.length - 1);
      startIndex =
          ReaderChapterOrder.instance.sourceIndexForOrderedIndex(
            book.id,
            book.chapters,
            clamped,
          ) ??
          clamped;
    } else {
      startIndex = ReaderChapterOrder.instance.defaultStartIndex(
        book.id,
        book.chapters,
      );
    }
  }
  if (book.format == 'pdf') {
    final pdfFile = await store.pdfSourceFile(book.id);
    if (!context.mounted || pdfFile == null) return false;
    final savedPage = num.tryParse(
      saved?['episode']?.toString() ?? '',
    )?.toInt();
    final pageCount = book.chapters.isEmpty ? 1 : book.chapters.length;
    final startPage = (savedPage ?? 0).clamp(0, pageCount - 1);
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PdfReaderPage(
          bookId: book.id,
          title: item.title.trim().isNotEmpty ? item.title : book.title,
          filePath: pdfFile.path,
          initialPageCount: pageCount,
          startPage: startPage,
          readerStore: resolvedStore,
        ),
      ),
    );
    return true;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: book.id,
        title: item.title.trim().isNotEmpty ? item.title : book.title,
        chapters: book.chapters,
        startIndex: startIndex,
        localOnly: true,
        readerStore: resolvedStore,
        chapterLoader: (chapter) => store.chapterText(book.id, chapter.itemId),
      ),
    ),
  );
  return true;
}

/// Finds the newest valid reading entry (`book` or `manga`, excluding audio
/// and short drama) from [LibraryStore]. Skips deleted local books so cold-start
/// auto-resume never opens a broken route.
Future<MediaItem?> findLastReadBook({
  LibraryStore? libraryStore,
  ImportedBookStore? bookStore,
}) async {
  final store = libraryStore ?? LibraryStore.instance;
  if (!store.isInitialized) return null;
  final imported = bookStore ?? ImportedBookStore.instance;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind != 'book' && kind != 'manga') continue;
    final id = historyContentId(entry).trim();
    if (id.isEmpty) continue;
    if (ImportedBookStore.isLocalBookId(id)) {
      try {
        final local = await imported.book(id);
        if (local == null || local.chapters.isEmpty) continue;
      } catch (_) {
        continue;
      }
    }
    return MediaItem(
      id: id,
      title: entry['title']?.toString() ?? '未知作品',
      cover: entry['cover']?.toString() ?? '',
      author: entry['author']?.toString() ?? '',
      badge: '',
      ep: entry['ep']?.toString() ?? '',
      kind: kind,
      source: historySource(entry),
      seriesId: entry['seriesId']?.toString(),
      episodeId: entry['episodeId']?.toString(),
    );
  }
  return null;
}

/// Launches the most recently read book into its reader. Returns `true` if a
/// reading route was pushed, or `false` if there is nothing valid to resume.
Future<bool> openLastReadBook(
  BuildContext context, {
  MediaItem? item,
  LibraryStore? libraryStore,
  ImportedBookStore? bookStore,
  ChapterCacheStore? cacheStore,
}) async {
  final target =
      item ??
      await findLastReadBook(libraryStore: libraryStore, bookStore: bookStore);
  if (target == null || !context.mounted) return false;
  if (ImportedBookStore.isLocalBookId(target.id)) {
    return openLocalBook(
      context,
      target,
      readerStore: libraryStore,
      bookStore: bookStore,
    );
  }
  final resolvedCache = cacheStore ?? ChapterCacheStore.instance;
  final resolvedStore = libraryStore ?? LibraryStore.instance;
  final offlineOnly =
      target.kind == 'manga' && !(await currentConnectivity()).online;
  if (!context.mounted) return false;
  if (await openRecentBook(
    context,
    target,
    cache: resolvedCache,
    readerStore: resolvedStore,
    offlineOnly: offlineOnly,
  )) {
    return true;
  }
  if (!context.mounted) return false;
  if (target.kind == 'book') {
    final offlineBook = await cachedBookForOfflineOpen(
      target,
      cache: resolvedCache,
      connectivity: await currentConnectivity(),
    );
    if (!context.mounted) return false;
    if (offlineBook != null) {
      await openCachedBook(
        context,
        book: offlineBook,
        shelfItem: target,
        cache: resolvedCache,
        readerStore: resolvedStore,
      );
      return true;
    }
  }
  if (!context.mounted) return false;
  if (isShuqiItem(target)) {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShuqiDetailPage(
          bookId: target.id,
          initialTitle: target.title,
          initialCover: target.cover,
          readerStore: resolvedStore,
          autoOpenReader: true,
        ),
      ),
    );
    return true;
  }
  if (!PluginManager.instance.usesCore(target.source)) {
    await openBookDetail(context, target, entry: BookOpenEntry.shelf);
    return true;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(item: target, autoOpenReader: true),
    ),
  );
  return true;
}
