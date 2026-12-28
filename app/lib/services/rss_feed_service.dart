import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models/rss_subscription.dart';
import 'rss_feed_parser.dart';
import 'rss_subscription_store.dart';

class RssRefreshResult {
  const RssRefreshResult({
    required this.succeeded,
    required this.message,
    this.articleCount = 0,
  });

  final bool succeeded;
  final String message;
  final int articleCount;
}

class RssFetchedDocument {
  const RssFetchedDocument({required this.finalUrl, required this.xml});

  final String finalUrl;
  final String xml;
}

class RssFeedException implements Exception {
  const RssFeedException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Fetches a feed through an isolated `http.Client` with explicit redirect,
/// timeout, scheme and response-size limits. It never forwards cookies or
/// caller credentials.
class RssFeedFetcher {
  RssFeedFetcher({
    http.Client? client,
    this.maxBytes = 1024 * 1024,
    this.maxRedirects = 5,
    this.timeout = const Duration(seconds: 25),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;
  final int maxBytes;
  final int maxRedirects;
  final Duration timeout;

  String get _tooLargeMessage =>
      '订阅内容超过 ${maxBytes == 1024 * 1024 ? '1 MiB' : '$maxBytes 字节'}，已停止下载';

  void close() {
    if (_ownsClient) _client.close();
  }

  Future<RssFetchedDocument> fetch(String rawFeedUrl) async {
    final initialUrl = RssUrlPolicy.feedUrl(rawFeedUrl).url!;
    var current = Uri.parse(initialUrl);
    for (var redirectCount = 0; ; redirectCount++) {
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..maxRedirects = 0
        ..headers.addAll(const <String, String>{
          'Accept':
              'application/atom+xml, application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.1',
          'User-Agent': 'LegadoRSS/1.0',
        });

      final http.StreamedResponse response;
      try {
        response = await _client.send(request).timeout(timeout);
      } on TimeoutException {
        throw const RssFeedException('请求超时，请检查网络后重试');
      } on Object {
        throw const RssFeedException('网络请求失败，请检查网络后重试');
      }

      if (_isRedirect(response.statusCode)) {
        final location = _header(response.headers, 'location');
        await _cancelBody(response);
        if (location == null || location.trim().isEmpty) {
          throw const RssFeedException('订阅服务器返回了无效跳转');
        }
        if (redirectCount >= maxRedirects) {
          throw const RssFeedException('订阅跳转次数过多，请检查订阅地址');
        }
        final target = current.resolve(location.trim());
        final safeTarget = RssUrlPolicy.feedUrl(target.toString());
        current = Uri.parse(safeTarget.url!);
        continue;
      }

      if (response.statusCode != 200) {
        await _cancelBody(response);
        throw RssFeedException('订阅服务器返回 HTTP ${response.statusCode}');
      }

      final contentLength = int.tryParse(
        _header(response.headers, 'content-length') ?? '',
      );
      if (contentLength != null && contentLength > maxBytes) {
        await _cancelBody(response);
        throw RssFeedException(_tooLargeMessage);
      }

      final bytes = await _readBounded(
        response.stream.timeout(timeout),
      ).timeout(timeout);
      final xml = utf8.decode(bytes, allowMalformed: true);
      return RssFetchedDocument(finalUrl: current.toString(), xml: xml);
    }
  }

  Future<Uint8List> _readBounded(Stream<List<int>> stream) async {
    final bytes = BytesBuilder(copy: false);
    var count = 0;
    try {
      await for (final chunk in stream) {
        count += chunk.length;
        if (count > maxBytes) {
          throw RssFeedException(_tooLargeMessage);
        }
        bytes.add(chunk);
      }
    } on RssFeedException {
      rethrow;
    } on TimeoutException {
      throw const RssFeedException('下载订阅内容超时，请稍后重试');
    } on Object {
      throw const RssFeedException('下载订阅内容失败，请检查网络后重试');
    }
    return bytes.takeBytes();
  }

  static bool _isRedirect(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  static String? _header(Map<String, String> headers, String name) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == name) return entry.value;
    }
    return null;
  }

  static Future<void> _cancelBody(http.StreamedResponse response) async {
    final subscription = response.stream.listen((_) {});
    await subscription.cancel();
  }
}

/// Coordinates downloading, parsing and preserving per-entry read state.
class RssFeedService {
  RssFeedService({
    required this.store,
    RssFeedFetcher? fetcher,
    this.parser = const RssFeedParser(),
    DateTime Function()? clock,
  }) : _fetcher = fetcher ?? RssFeedFetcher(),
       _clock = clock ?? DateTime.now;

  static final RssFeedService instance = RssFeedService(
    store: RssSubscriptionStore.instance,
  );

  final RssSubscriptionStore store;
  final RssFeedFetcher _fetcher;
  final RssFeedParser parser;
  final DateTime Function() _clock;
  final Map<String, Future<RssRefreshResult>> _pending = {};

  Future<RssSubscription> addSubscription({
    required String feedUrl,
    String title = '',
  }) async {
    await store.init();
    final safeUrl = RssUrlPolicy.feedUrl(feedUrl).url!;
    return store.createSubscription(feedUrl: safeUrl, title: title);
  }

  Future<RssSubscription?> editSubscription({
    required String id,
    required String feedUrl,
    required String title,
  }) async {
    await store.init();
    final safeUrl = RssUrlPolicy.feedUrl(feedUrl).url!;
    return store.updateSubscription(id: id, feedUrl: safeUrl, title: title);
  }

  Future<RssRefreshResult> refresh(String subscriptionId) {
    final running = _pending[subscriptionId];
    if (running != null) return running;
    final future = _refresh(subscriptionId);
    _pending[subscriptionId] = future;
    return future.whenComplete(() {
      if (identical(_pending[subscriptionId], future)) {
        _pending.remove(subscriptionId);
      }
    });
  }

  Future<RssRefreshResult> _refresh(String subscriptionId) async {
    RssSubscription? subscription;
    try {
      await store.init();
      subscription = store.subscription(subscriptionId);
      if (subscription == null) {
        return const RssRefreshResult(
          succeeded: false,
          message: '订阅已删除，请返回订阅列表重试',
        );
      }
      final fetched = await _fetcher.fetch(subscription.feedUrl);
      final feed = parser.parse(fetched.xml, baseUrl: fetched.finalUrl);
      final fetchedAt = _clock();
      final incoming = feed.entries
          .map((entry) {
            final remoteIdentity = entry.remoteId.isNotEmpty
                ? 'id:${entry.remoteId}'
                : 'fallback:${entry.link ?? ''}|${entry.title}|${entry.publishedAt}';
            final digest = sha256
                .convert(
                  utf8.encode(
                    '${subscription!.id}\n${subscription.feedUrl}\n$remoteIdentity',
                  ),
                )
                .toString();
            return RssArticle(
              id: 'rss_$digest',
              subscriptionId: subscription.id,
              subscriptionTitle: subscription.title,
              feedUrl: subscription.feedUrl,
              title: entry.title,
              summary: entry.summary,
              bodyText: entry.bodyText,
              publishedAt: entry.publishedAt,
              link: entry.link,
              linkIssue: entry.linkIssue,
              isRead: false,
              fetchedAt: fetchedAt,
            );
          })
          .toList(growable: false);

      final applied = await store.replaceArticles(
        subscription.id,
        incoming,
        feedTitle: feed.title,
        fetchedAt: fetchedAt,
        expectedFeedUrl: subscription.feedUrl,
      );
      if (!applied) {
        return const RssRefreshResult(
          succeeded: false,
          message: '订阅已更改或删除，请重新刷新',
        );
      }
      return RssRefreshResult(
        succeeded: true,
        message: '已更新 ${incoming.length} 篇文章',
        articleCount: incoming.length,
      );
    } on FormatException catch (error) {
      final message = error.message.toString();
      await store.recordRefreshError(subscriptionId, message);
      return RssRefreshResult(succeeded: false, message: message);
    } on RssFeedException catch (error) {
      await store.recordRefreshError(subscriptionId, error.message);
      return RssRefreshResult(succeeded: false, message: error.message);
    } on Object {
      const message = '刷新失败，请检查网络或订阅地址后重试';
      if (store.isReady) {
        await store.recordRefreshError(subscriptionId, message);
      }
      return const RssRefreshResult(succeeded: false, message: message);
    }
  }
}
