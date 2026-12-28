import '../models/book_detail.dart';
import '../models/media_item.dart';
import 'api_client.dart';
import 'plugin_manager.dart';

typedef BookDirectoryLoader = Future<List<Chapter>> Function(String bookId);
typedef BookChapterCountLoader = Future<int> Function(String bookId);
typedef BookUpdateBatchLoader =
    Future<Map<String, BookUpdateSnapshot>> Function(List<String> bookIds);
typedef BookUpdateSnapshotLoader =
    Future<BookUpdateSnapshot> Function(String bookId);

Future<List<Chapter>> loadBookDirectory(
  String bookId, {
  String source = 'fanqie',
}) async {
  if (!PluginManager.instance.usesCore(source)) {
    final plugin = PluginManager.instance.resolvePluginForItemSource(source);
    if (plugin == null || !plugin.supportsChapters) {
      throw StateError('原书源不可用或不支持目录，请检查插件');
    }
    final list = await PluginManager.instance.chapters(plugin, bookId);
    return list
        .map(
          (c) => Chapter(
            itemId: c.chapterId,
            title: c.title,
            volumeName: c.volume,
          ),
        )
        .toList(growable: false);
  }
  return (await ApiClient.instance.directoryChapters(
    bookId,
  )).expand((volume) => volume).toList(growable: false);
}

class BookUpdateSnapshot {
  const BookUpdateSnapshot({
    this.chapterCount = 0,
    this.title = '',
    this.cover = '',
    this.author = '',
  });

  final int chapterCount;
  final String title;
  final String cover;
  final String author;
}

Future<BookUpdateSnapshot> loadBookUpdateSnapshot(
  String bookId, {
  String source = 'fanqie',
}) async {
  if (!PluginManager.instance.usesCore(source)) {
    final plugin = PluginManager.instance.resolvePluginForItemSource(source);
    if (plugin == null || !plugin.supportsDetail) {
      return const BookUpdateSnapshot();
    }
    final detail = await PluginManager.instance.detail(plugin, bookId);
    return BookUpdateSnapshot(
      chapterCount: detail.chapterCount,
      title: detail.title,
      cover: detail.coverUrl,
      author: detail.author,
    );
  }
  final detail = BookDetail.fromPayload(
    await ApiClient.instance.detail(bookId),
  );
  return BookUpdateSnapshot(
    chapterCount: detail.serialCount,
    title: detail.title,
    cover: detail.cover,
    author: detail.author.name,
  );
}

/// 一轮批量更新探测：把 `bookIds` 的详情一次性拿回来。
///
/// 番茄的 `bookapi/multi-detail` 一次能问 100 本，比逐本打 `/detail` 少两个
/// 数量级的请求；书架更新检测与元数据回填都吃这一个结果。非核心书源
/// （插件）没有批量入口，退回逐本。
Future<Map<String, BookUpdateSnapshot>> loadBookUpdateSnapshots(
  List<String> bookIds, {
  String source = 'fanqie',
}) async {
  final ids = [
    for (final id in bookIds)
      if (id.isNotEmpty) id,
  ];
  if (ids.isEmpty) return const {};
  if (!PluginManager.instance.usesCore(source)) {
    final out = <String, BookUpdateSnapshot>{};
    for (final id in ids) {
      out[id] = await loadBookUpdateSnapshot(id, source: source);
    }
    return out;
  }
  final rows = await ApiClient.instance.bookDetailsBatch(ids);
  final out = <String, BookUpdateSnapshot>{};
  for (final row in rows) {
    final detail = BookDetail.fromPayload(row);
    if (detail.bookId.isEmpty) continue;
    out[detail.bookId] = BookUpdateSnapshot(
      chapterCount: detail.serialCount,
      title: detail.title,
      cover: detail.cover,
      author: detail.author.name,
    );
  }
  return out;
}

Future<int> loadBookChapterCount(
  String bookId, {
  String source = 'fanqie',
}) async {
  return (await loadBookUpdateSnapshot(bookId, source: source)).chapterCount;
}
