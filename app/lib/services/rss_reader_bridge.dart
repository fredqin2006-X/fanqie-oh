import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/media_item.dart';
import '../models/rss_subscription.dart';
import '../pages/reader_page.dart';
import 'library_store.dart';
import 'rss_feed_parser.dart';
import 'rss_subscription_store.dart';

/// Routes RSS article snapshots to the existing reader without writing into
/// novel history or reusing a novel/source identifier.
abstract final class RssReaderBridge {
  static bool isRssItem(MediaItem item) =>
      item.source == RssArticle.sourceId && item.id.startsWith('rss_');

  static Future<bool> openFromShelfOrHistory(
    BuildContext context,
    MediaItem item,
  ) async {
    if (!isRssItem(item)) return false;
    final store = RssSubscriptionStore.instance;
    try {
      await store.init();
      final article = store.article(item.id);
      if (!context.mounted) return true;
      if (article == null) {
        _showMessage(context, '这篇 RSS 文章的本地快照已不可用，请回到订阅源刷新后重试。');
        return true;
      }
      await openArticle(context, article, store: store);
    } on Object {
      if (context.mounted) {
        _showMessage(context, 'RSS 文章存储暂不可用，请稍后重试。');
      }
    }
    return true;
  }

  static Future<void> openArticle(
    BuildContext context,
    RssArticle article, {
    RssSubscriptionStore? store,
  }) async {
    if (!article.isReadable) {
      _showMessage(context, '这篇文章没有可阅读的正文。可刷新订阅源，或尝试打开有效的原文链接。');
      return;
    }

    final item = article.toMediaItem();
    try {
      await (store ?? RssSubscriptionStore.instance).markRead(article.id, true);
    } on Object {
      if (context.mounted) {
        _showMessage(context, '已打开文章，但已读状态暂时无法保存。');
      }
    }
    if (!context.mounted) return;

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          bookId: article.id,
          title: article.title,
          chapters: [Chapter(itemId: article.id, title: '正文', volumeName: '')],
          startIndex: 0,
          localOnly: true,
          shelfItem: item,
          readerStore: const _RssIsolatedReaderStore(),
          chapterLoader: (_) async => article.bodyText,
        ),
      ),
    );
  }

  static Future<void> openOriginal(
    BuildContext context,
    RssArticle article,
  ) async {
    final safe = article.link == null
        ? RssSafeLink(null, issue: article.linkIssue)
        : RssUrlPolicy.resolveArticleLink(article.feedUrl, article.link!);
    final url = safe.url;
    if (url == null) {
      _showMessage(context, safe.issue ?? '原文链接无效，不能安全打开。');
      return;
    }
    final uri = Uri.tryParse(url);
    try {
      if (uri == null ||
          !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (context.mounted) {
          _showMessage(context, '无法打开原文链接，请检查设备上的浏览器。');
        }
      }
    } on Object {
      if (context.mounted) {
        _showMessage(context, '无法打开原文链接，请检查设备上的浏览器。');
      }
    }
  }

  static void _showMessage(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// RSS uses the same ReaderPage UI while keeping history and reading-time
/// writes outside the existing novel library.
class _RssIsolatedReaderStore implements ReaderStore {
  const _RssIsolatedReaderStore();

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => null;

  @override
  Future<void> addHistory(Map<String, dynamic> entry) async {}

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {}

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {}

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async => const <String>{};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {}

  @override
  Future<void> forgetWatchedEpisodes(String id) async {}
}
