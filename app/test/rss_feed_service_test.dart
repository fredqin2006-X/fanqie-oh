import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/rss_feed_service.dart';
import 'package:fqapp/services/rss_subscription_store.dart';

void main() {
  late Directory directory;
  late RssSubscriptionStore store;

  setUp(() async {
    await Hive.close();
    directory = await Directory.systemTemp.createTemp('rss-feed-test-');
    Hive.init(directory.path);
    store = RssSubscriptionStore();
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('read and unread state survive closing and reopening Hive', () async {
    var requestHeaders = <String, String>{};
    final client = MockClient((request) async {
      requestHeaders = request.headers;
      return http.Response(_rssFeed('Stable article'), 200);
    });
    final service = _service(store, client);
    final subscription = await service.addSubscription(
      feedUrl: 'https://example.test/feed.xml',
      title: 'Example',
    );

    final refresh = await service.refresh(subscription.id);
    expect(refresh.succeeded, isTrue);
    expect(
      requestHeaders.keys.map((key) => key.toLowerCase()),
      isNot(contains('authorization')),
    );
    expect(
      requestHeaders.keys.map((key) => key.toLowerCase()),
      isNot(contains('cookie')),
    );

    final article = store.articlesFor(subscription.id).single;
    await store.markRead(article.id, true);
    await Hive.close();

    Hive.init(directory.path);
    store = RssSubscriptionStore();
    await store.init();
    expect(store.articlesFor(subscription.id).single.isRead, isTrue);

    await store.markRead(article.id, false);
    await Hive.close();
    Hive.init(directory.path);
    store = RssSubscriptionStore();
    await store.init();
    expect(store.articlesFor(subscription.id).single.isRead, isFalse);
  });

  test(
    'failed refresh reports a retry hint and preserves prior articles',
    () async {
      var status = 200;
      var body = _rssFeed('First version');
      final client = MockClient((_) async => http.Response(body, status));
      final service = _service(store, client);
      final subscription = await service.addSubscription(
        feedUrl: 'https://example.test/feed.xml',
      );
      expect((await service.refresh(subscription.id)).succeeded, isTrue);
      final before = store.articlesFor(subscription.id).single;
      await store.markRead(before.id, true);

      status = 503;
      body = 'server error';
      final result = await service.refresh(subscription.id);
      final afterSubscription = store.subscription(subscription.id)!;
      final afterArticles = store.articlesFor(subscription.id);

      expect(result.succeeded, isFalse);
      expect(result.message, contains('HTTP 503'));
      expect(afterSubscription.lastError, contains('HTTP 503'));
      expect(afterArticles, hasLength(1));
      expect(afterArticles.single.id, before.id);
      expect(afterArticles.single.bodyText, 'First version');
      expect(afterArticles.single.isRead, isTrue);
    },
  );

  test(
    'redirect to a dangerous scheme is stopped before another request',
    () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          '',
          302,
          headers: const {'location': 'javascript:alert(1)'},
        );
      });
      final service = _service(store, client);
      final subscription = await service.addSubscription(
        feedUrl: 'https://example.test/feed.xml',
      );

      final result = await service.refresh(subscription.id);

      expect(result.succeeded, isFalse);
      expect(result.message, contains('HTTP 或 HTTPS'));
      expect(requests, 1);
      expect(store.articlesFor(subscription.id), isEmpty);
    },
  );

  test('oversized response is rejected before XML parsing', () async {
    final client = MockClient(
      (_) async => http.Response(List.filled(100, 'x').join(), 200),
    );
    final fetcher = RssFeedFetcher(client: client, maxBytes: 32);
    final service = RssFeedService(store: store, fetcher: fetcher);
    final subscription = await service.addSubscription(
      feedUrl: 'https://example.test/feed.xml',
    );

    final result = await service.refresh(subscription.id);

    expect(result.succeeded, isFalse);
    expect(result.message, contains('超过 32 字节'));
    expect(store.articlesFor(subscription.id), isEmpty);
  });
}

RssFeedService _service(RssSubscriptionStore store, http.Client client) =>
    RssFeedService(
      store: store,
      fetcher: RssFeedFetcher(client: client),
      clock: () => DateTime.utc(2026, 12, 14),
    );

String _rssFeed(String content) =>
    '''<?xml version="1.0"?>
<rss version="2.0"><channel><title>Example Feed</title><item>
<guid>article-1</guid><title>$content</title><link>/article/1</link>
<description>$content</description></item></channel></rss>''';
