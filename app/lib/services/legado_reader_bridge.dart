import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../pages/legado_book_pages.dart';
import '../pages/reader_page.dart';
import 'legado_book_service.dart';
import 'legado_source_store.dart';
import 'library_store.dart';
import 'reader_history.dart';
import 'shelf_store.dart';

/// Persists Legado book metadata and routes Legado books cleanly into the main
/// [ReaderPage], [ShelfStore], [LibraryStore] history, and `ChapterCacheStore`
/// without colliding with Fanqie, Shuqi, or WASM plugin books.
class LegadoReaderBridge {
  LegadoReaderBridge._();

  static const _savedBooksKey = 'fq_legado_saved_books_v1';

  @visibleForTesting
  static Future<SharedPreferences> Function()? preferencesProviderForTest;

  static Future<SharedPreferences> _getPrefs() =>
      (preferencesProviderForTest ?? SharedPreferences.getInstance)();

  static bool isLegadoBookId(String id) => id.startsWith('legado:');

  static bool isLegadoItem(MediaItem item) =>
      isLegadoBookId(item.id) || item.source.startsWith('legado_');

  static MediaItem toShelfMediaItem(
    LegadoBookSource source,
    LegadoBookItem book,
  ) {
    return MediaItem(
      id: book.scopedBookId,
      title: book.name,
      cover: book.coverUrl,
      author: book.author,
      badge: source.bookSourceName,
      ep: book.lastChapter,
      kind: 'book',
      source: source.sourceKey,
    );
  }

  /// Persist a Legado book's URL/source mapping so tapping it from Bookshelf or
  /// Reading History after a cold restart restores the full source & TOC.
  ///
  /// Best-effort: returns `false` instead of throwing so an optional cold-start
  /// mapping failure never blocks already-fetched details or opening the reader.
  static Future<bool> rememberBook(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    try {
      final prefs = await _getPrefs();
      final map = _decodeSavedMap(prefs.getString(_savedBooksKey));
      map[book.scopedBookId] = {
        'sourceUrl': source.bookSourceUrl,
        'sourceName': source.bookSourceName,
        'bookUrl': book.bookUrl,
        'name': book.name,
        'author': book.author,
        'intro': book.intro,
        'kind': book.kind,
        'lastChapter': book.lastChapter,
        'coverUrl': book.coverUrl,
        'wordCount': book.wordCount,
        'tocUrl': book.tocUrl,
      };
      return await prefs.setString(_savedBooksKey, jsonEncode(map));
    } catch (_) {
      return false;
    }
  }

  static Future<LegadoBookItem?> loadRememberedBook(String scopedBookId) async {
    final prefs = await _getPrefs();
    final map = _decodeSavedMap(prefs.getString(_savedBooksKey));
    final raw = map[scopedBookId];
    if (raw is! Map) return null;
    final j = raw.cast<String, dynamic>();
    final sourceUrl = (j['sourceUrl'] ?? '').toString();
    final bookUrl = (j['bookUrl'] ?? '').toString();
    final name = (j['name'] ?? '').toString();
    if (sourceUrl.isEmpty || bookUrl.isEmpty || name.isEmpty) return null;
    return LegadoBookItem(
      sourceUrl: sourceUrl,
      sourceName: (j['sourceName'] ?? '').toString(),
      bookUrl: bookUrl,
      name: name,
      author: (j['author'] ?? '').toString(),
      intro: (j['intro'] ?? '').toString(),
      kind: (j['kind'] ?? '').toString(),
      lastChapter: (j['lastChapter'] ?? '').toString(),
      coverUrl: (j['coverUrl'] ?? '').toString(),
      wordCount: (j['wordCount'] ?? '').toString(),
      tocUrl: (j['tocUrl'] ?? '').toString(),
    );
  }

  static Map<String, dynamic> _decodeSavedMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return <String, dynamic>{};
  }

  /// Open a Legado book directly in the app's main [ReaderPage], wired with
  /// [LegadoBookService] chapter loading, automatic `ChapterCacheStore` disk
  /// caching, `LibraryStore` reading progress, and `ShelfStore` integration.
  static Future<void> openInMainReader(
    BuildContext context, {
    required LegadoBookSource source,
    required LegadoBookItem book,
    required List<LegadoChapterItem> chapters,
    int startIndex = 0,
    bool resume = false,
  }) async {
    await rememberBook(source, book);

    final byId = <String, LegadoChapterItem>{
      for (final c in chapters) c.chapterId: c,
    };
    final readerChapters = chapters
        .map(
          (c) => Chapter(itemId: c.chapterId, title: c.title, volumeName: ''),
        )
        .toList(growable: false);

    if (resume) {
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).bookResume(book.scopedBookId, readerChapters);
        if (saved == null) return;
        startIndex = saved.index;
      } catch (_) {
        // History can be unavailable. Leave the loaded directory usable.
        return;
      }
    }
    final shelfItem = toShelfMediaItem(source, book);
    final safeIndex = readerChapters.isEmpty
        ? 0
        : startIndex.clamp(0, readerChapters.length - 1);

    if (!context.mounted) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: book.scopedBookId,
        title: book.name,
        cover: book.coverUrl,
        chapters: readerChapters,
        startIndex: safeIndex,
        localOnly: true,
        canRefreshChapter: true,
        shelfItem: shelfItem,
        chapterLoader: (Chapter ch) async {
          final target = byId[ch.itemId];
          if (target == null) {
            throw StateError('未找到章节链接：${ch.title}');
          }
          final loaded = await LegadoBookService.instance.content(
            source,
            book,
            target,
          );
          if (loaded.rawText.trim().isEmpty) {
            throw StateError('该章节正文为空（${ch.title}）');
          }
          return loaded.rawText;
        },
      ),
    );
    if (resume) {
      if (ModalRoute.isCurrentOf(context) != true) return;
      await Navigator.of(context).pushReplacement(route);
      return;
    }
    await Navigator.of(context).push(route);
  }

  /// Open a Legado book tapped from Bookshelf or Reading History.
  static Future<bool> openFromShelfOrHistory(
    BuildContext context,
    MediaItem item, {
    bool resume = false,
  }) async {
    if (!isLegadoItem(item)) return false;
    await LegadoSourceStore.instance.init();
    final remembered = await loadRememberedBook(item.id);
    if (!context.mounted) return true;
    if (remembered == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('未找到「${item.title}」的 Legado 书源元数据')),
      );
      return true;
    }
    final source =
        LegadoSourceStore.instance.findByUrl(remembered.sourceUrl) ??
        LegadoSourceStore.instance.findByKey(item.source);
    if (source == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '书源「${remembered.sourceName}」已删除，请重新导入该 Legado 书源后再打开。',
          ),
        ),
      );
      return true;
    }
    if (resume && ModalRoute.isCurrentOf(context) != true) return true;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LegadoBookDetailPage(
          source: source,
          book: remembered,
          autoOpenReader: resume,
        ),
      ),
    );
    return true;
  }

  static bool isInShelf(LegadoBookSource source, LegadoBookItem book) =>
      ShelfStore.instance.containsItem(toShelfMediaItem(source, book));

  static Future<bool> toggleShelf(
    LegadoBookSource source,
    LegadoBookItem book,
  ) async {
    await rememberBook(source, book);
    return ShelfStore.instance.toggle(toShelfMediaItem(source, book));
  }
}
