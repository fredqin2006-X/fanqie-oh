import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../pages/cached_book_reader.dart';
import '../pages/detail_page.dart';
import '../pages/shuqi_detail_page.dart';
import 'book_open_preferences.dart';
import 'chapter_cache_store.dart';
import 'connectivity_status.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'plugin_manager.dart';

/// Finds the newest valid reading entry (`book` or `manga`, excluding audio
/// and short drama) from [LibraryStore].
Future<MediaItem?> findLastReadBook({LibraryStore? libraryStore}) async {
  final store = libraryStore ?? LibraryStore.instance;
  if (!store.isInitialized) return null;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind != 'book' && kind != 'manga') continue;
    final id = historyContentId(entry).trim();
    if (id.isEmpty) continue;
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
  ChapterCacheStore? cacheStore,
}) async {
  final target = item ?? await findLastReadBook(libraryStore: libraryStore);
  if (target == null || !context.mounted) return false;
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
