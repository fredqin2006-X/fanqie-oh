import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/rss_subscription.dart';
import 'shelf_store.dart';
import 'app_hive.dart';

/// Hive storage dedicated to RSS subscriptions and article snapshots.
///
/// It deliberately uses separate boxes and an `rss` shelf source namespace;
/// feed ids never enter the novel source, shelf, or history identifiers.
class RssSubscriptionStore {
  RssSubscriptionStore({HiveInterface? hive}) : _hive = hive ?? Hive;

  static final RssSubscriptionStore instance = RssSubscriptionStore();

  static const subscriptionsBoxName = 'rss_subscriptions_v1';
  static const articlesBoxName = 'rss_articles_v1';
  static const maxArticlesPerFeed = 100;
  static const maxCachedArticles = 5000;

  final HiveInterface _hive;
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  Box<dynamic>? _subscriptionsBox;
  Box<dynamic>? _articlesBox;
  Future<void>? _initializing;
  Future<void> _writeTail = Future<void>.value();

  ValueListenable<int> get listenable => _revision;

  bool get isReady => _openSubscriptions != null && _openArticles != null;

  Box<dynamic>? get _openSubscriptions {
    final box = _subscriptionsBox;
    return box != null && box.isOpen ? box : null;
  }

  Box<dynamic>? get _openArticles {
    final box = _articlesBox;
    return box != null && box.isOpen ? box : null;
  }

  Future<void> init() {
    if (isReady) return Future<void>.value();
    return _initializing ??= _openBoxes().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _openBoxes() async {
    _subscriptionsBox = await AppHive.openBox<dynamic>(
      _hive,
      subscriptionsBoxName,
    );
    _articlesBox = await AppHive.openBox<dynamic>(_hive, articlesBoxName);
    _revision.value++;
  }

  List<RssSubscription> subscriptions() {
    final box = _openSubscriptions;
    if (box == null) return const <RssSubscription>[];
    final rows = <RssSubscription>[];
    for (final value in box.values) {
      if (value is! Map) continue;
      try {
        final sub = RssSubscription.fromMap(value);
        if (sub.id.isNotEmpty && sub.feedUrl.isNotEmpty) rows.add(sub);
      } catch (_) {
        // Ignore a single damaged record while leaving other feeds available.
      }
    }
    return List.unmodifiable(rows);
  }

  RssSubscription? subscription(String id) {
    final raw = _openSubscriptions?.get(id);
    if (raw is! Map) return null;
    try {
      return RssSubscription.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  List<RssArticle> articlesFor(String subscriptionId) {
    final sub = subscription(subscriptionId);
    final box = _openArticles;
    if (sub == null || box == null) return const <RssArticle>[];
    final articles = <RssArticle>[];
    for (final id in sub.articleIds.take(maxArticlesPerFeed)) {
      final raw = box.get(id);
      if (raw is! Map) continue;
      try {
        final article = RssArticle.fromMap(raw);
        if (article.subscriptionId == subscriptionId) articles.add(article);
      } catch (_) {
        // A damaged entry does not prevent the rest of the feed from opening.
      }
    }
    return List.unmodifiable(articles);
  }

  RssArticle? article(String articleId) {
    if (!articleId.startsWith('rss_')) return null;
    final raw = _openArticles?.get(articleId);
    if (raw is! Map) return null;
    try {
      final article = RssArticle.fromMap(raw);
      return article.id == articleId ? article : null;
    } catch (_) {
      return null;
    }
  }

  Future<RssSubscription> createSubscription({
    required String feedUrl,
    String title = '',
  }) => _write(() async {
    final box = _requireSubscriptions();
    var id = '';
    do {
      id =
          'rss_sub_${DateTime.now().microsecondsSinceEpoch}_'
          '${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    } while (box.containsKey(id));
    final normalizedTitle = _subscriptionTitle(title, feedUrl);
    final sub = RssSubscription(
      id: id,
      title: normalizedTitle,
      feedUrl: feedUrl,
      titleIsAutomatic: title.trim().isEmpty,
    );
    await box.put(id, sub.toMap());
    _bump();
    return sub;
  });

  Future<RssSubscription?> updateSubscription({
    required String id,
    required String feedUrl,
    required String title,
  }) => _write(() async {
    final box = _requireSubscriptions();
    final current = subscription(id);
    if (current == null) return null;
    final normalizedTitle = _subscriptionTitle(title, feedUrl);
    final urlChanged = feedUrl != current.feedUrl;
    final updated = current.copyWith(
      title: normalizedTitle,
      feedUrl: feedUrl,
      titleIsAutomatic: title.trim().isEmpty,
      articleIds: urlChanged ? const <String>[] : current.articleIds,
      lastFetchedAt: urlChanged ? null : current.lastFetchedAt,
      lastError: urlChanged ? null : current.lastError,
    );
    await box.put(id, updated.toMap());
    _bump();
    return updated;
  });

  Future<void> deleteSubscription(String id) => _write(() async {
    final box = _requireSubscriptions();
    if (!box.containsKey(id)) return;
    await box.delete(id);
    await _trimArticleCache();
    _bump();
  });

  Future<void> markRead(String articleId, bool isRead) => _write(() async {
    final box = _openArticles;
    final current = article(articleId);
    if (box == null || current == null || current.isRead == isRead) return;
    await box.put(articleId, current.copyWith(isRead: isRead).toMap());
    _bump();
  });

  /// Atomically commits a successful feed refresh. Existing read states are
  /// copied to matching ids. Failed refreshes never call this method, so prior
  /// articles remain visible.
  Future<bool> replaceArticles(
    String subscriptionId,
    List<RssArticle> incoming, {
    required String feedTitle,
    required DateTime fetchedAt,
    required String expectedFeedUrl,
  }) => _write(() async {
    final subscriptions = _requireSubscriptions();
    final articles = _requireArticles();
    final current = subscription(subscriptionId);
    if (current == null || current.feedUrl != expectedFeedUrl) return false;

    final nextTitle = current.titleIsAutomatic && feedTitle.trim().isNotEmpty
        ? feedTitle.trim()
        : current.title;
    final unique = <String, RssArticle>{};
    for (final article in incoming.take(maxArticlesPerFeed)) {
      if (article.subscriptionId != subscriptionId ||
          !article.id.startsWith('rss_')) {
        continue;
      }
      final oldRaw = articles.get(article.id);
      final oldRead = oldRaw is Map && oldRaw['isRead'] == true;
      unique[article.id] = article.copyWith(
        subscriptionTitle: nextTitle,
        isRead: oldRead,
        fetchedAt: fetchedAt,
      );
    }
    if (unique.isNotEmpty) {
      await articles.putAll({
        for (final entry in unique.entries) entry.key: entry.value.toMap(),
      });
    }
    final updated = current.copyWith(
      title: nextTitle,
      articleIds: unique.keys.toList(growable: false),
      lastFetchedAt: fetchedAt,
      lastError: null,
    );
    await subscriptions.put(subscriptionId, updated.toMap());
    await _trimArticleCache();
    _bump();
    return true;
  });

  Future<void> recordRefreshError(String subscriptionId, String message) =>
      _write(() async {
        final box = _requireSubscriptions();
        final current = subscription(subscriptionId);
        if (current == null) return;
        // The caller supplies a fixed/localized message, never an URL, header,
        // or server response body.
        final trimmedMessage = message.trim();
        final safeMessage = trimmedMessage.isEmpty
            ? '刷新失败，请检查网络或订阅地址后重试。'
            : trimmedMessage.substring(
                0,
                trimmedMessage.length < 160 ? trimmedMessage.length : 160,
              );
        await box.put(
          subscriptionId,
          current.copyWith(lastError: safeMessage).toMap(),
        );
        _bump();
      });

  Box<dynamic> _requireSubscriptions() =>
      _openSubscriptions ?? (throw StateError('RSS 订阅存储尚未初始化'));

  Box<dynamic> _requireArticles() =>
      _openArticles ?? (throw StateError('RSS 文章存储尚未初始化'));

  Future<void> _trimArticleCache() async {
    final box = _openArticles;
    if (box == null || box.length <= maxCachedArticles) return;

    final activeIds = <String>{
      for (final sub in subscriptions()) ...sub.articleIds,
    };
    if (!ShelfStore.instance.isReady) return;
    final candidates = <RssArticle>[];
    for (final id in box.keys.whereType<String>()) {
      if (activeIds.contains(id)) continue;
      final item = article(id);
      if (item == null ||
          ShelfStore.instance.containsItem(item.toMediaItem())) {
        continue;
      }
      candidates.add(item);
    }
    candidates.sort((a, b) => a.fetchedAt.compareTo(b.fetchedAt));
    final removeCount = box.length - maxCachedArticles;
    final remove = candidates.take(removeCount).map((article) => article.id);
    await box.deleteAll(remove);
  }

  static String _subscriptionTitle(String title, String feedUrl) {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) {
      return trimmed.substring(0, trimmed.length < 300 ? trimmed.length : 300);
    }
    final host = Uri.tryParse(feedUrl)?.host;
    return host == null || host.isEmpty ? 'RSS 订阅' : host;
  }

  void _bump() => _revision.value++;

  Future<T> _write<T>(Future<T> Function() action) {
    final next = _writeTail.then((_) => action());
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}
