import 'media_item.dart';

/// A feed has its own identity and storage; its id is never a novel/book id.
class RssSubscription {
  const RssSubscription({
    required this.id,
    required this.title,
    required this.feedUrl,
    this.titleIsAutomatic = true,
    this.articleIds = const <String>[],
    this.lastFetchedAt,
    this.lastError,
  });

  final String id;
  final String title;
  final String feedUrl;
  final bool titleIsAutomatic;
  final List<String> articleIds;
  final DateTime? lastFetchedAt;
  final String? lastError;

  RssSubscription copyWith({
    String? title,
    String? feedUrl,
    bool? titleIsAutomatic,
    List<String>? articleIds,
    Object? lastFetchedAt = _rssUnset,
    Object? lastError = _rssUnset,
  }) => RssSubscription(
    id: id,
    title: title ?? this.title,
    feedUrl: feedUrl ?? this.feedUrl,
    titleIsAutomatic: titleIsAutomatic ?? this.titleIsAutomatic,
    articleIds: List.unmodifiable(articleIds ?? this.articleIds),
    lastFetchedAt: identical(lastFetchedAt, _rssUnset)
        ? this.lastFetchedAt
        : lastFetchedAt as DateTime?,
    lastError: identical(lastError, _rssUnset)
        ? this.lastError
        : lastError as String?,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'feedUrl': feedUrl,
    'titleIsAutomatic': titleIsAutomatic,
    'articleIds': articleIds,
    'lastFetchedAt': lastFetchedAt?.millisecondsSinceEpoch,
    'lastError': lastError,
  };

  factory RssSubscription.fromMap(Map<dynamic, dynamic> map) {
    final rawDate = map['lastFetchedAt'];
    return RssSubscription(
      id: '${map['id'] ?? ''}',
      title: '${map['title'] ?? ''}',
      feedUrl: '${map['feedUrl'] ?? ''}',
      titleIsAutomatic: map['titleIsAutomatic'] != false,
      articleIds: List.unmodifiable(
        (map['articleIds'] is List ? map['articleIds'] as List : const [])
            .whereType<String>()
            .take(1000),
      ),
      lastFetchedAt: rawDate is int
          ? DateTime.fromMillisecondsSinceEpoch(rawDate)
          : null,
      lastError: map['lastError'] is String ? map['lastError'] as String : null,
    );
  }
}

/// An article as received from one RSS/Atom document, before it is assigned a
/// stable local id and subscription/read state.
class RssFeedEntry {
  const RssFeedEntry({
    required this.remoteId,
    required this.title,
    required this.summary,
    required this.bodyText,
    required this.link,
    required this.linkIssue,
    this.publishedAt = '',
  });

  final String remoteId;
  final String title;
  final String summary;
  final String bodyText;
  final String? link;
  final String? linkIssue;
  final String publishedAt;

  bool get isReadable => bodyText.trim().isNotEmpty;
}

class RssFeedDocument {
  const RssFeedDocument({
    required this.title,
    required this.entries,
    required this.isAtom,
  });

  final String title;
  final List<RssFeedEntry> entries;
  final bool isAtom;
}

/// A persisted, independently identified RSS/Atom article snapshot.
class RssArticle {
  const RssArticle({
    required this.id,
    required this.subscriptionId,
    required this.subscriptionTitle,
    required this.feedUrl,
    required this.title,
    required this.summary,
    required this.bodyText,
    required this.publishedAt,
    required this.isRead,
    required this.fetchedAt,
    this.link,
    this.linkIssue,
  });

  static const sourceId = 'rss';

  final String id;
  final String subscriptionId;
  final String subscriptionTitle;
  final String feedUrl;
  final String title;
  final String summary;
  final String bodyText;
  final String publishedAt;
  final String? link;
  final String? linkIssue;
  final bool isRead;
  final DateTime fetchedAt;

  bool get isReadable => bodyText.trim().isNotEmpty;

  MediaItem toMediaItem() => MediaItem(
    id: id,
    title: title,
    cover: '',
    author: subscriptionTitle,
    badge: 'RSS',
    ep: publishedAt,
    kind: 'book',
    source: sourceId,
  );

  RssArticle copyWith({
    String? subscriptionTitle,
    bool? isRead,
    DateTime? fetchedAt,
  }) => RssArticle(
    id: id,
    subscriptionId: subscriptionId,
    subscriptionTitle: subscriptionTitle ?? this.subscriptionTitle,
    feedUrl: feedUrl,
    title: title,
    summary: summary,
    bodyText: bodyText,
    publishedAt: publishedAt,
    link: link,
    linkIssue: linkIssue,
    isRead: isRead ?? this.isRead,
    fetchedAt: fetchedAt ?? this.fetchedAt,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'subscriptionId': subscriptionId,
    'subscriptionTitle': subscriptionTitle,
    'feedUrl': feedUrl,
    'title': title,
    'summary': summary,
    'bodyText': bodyText,
    'publishedAt': publishedAt,
    'link': link,
    'linkIssue': linkIssue,
    'isRead': isRead,
    'fetchedAt': fetchedAt.millisecondsSinceEpoch,
  };

  factory RssArticle.fromMap(Map<dynamic, dynamic> map) {
    final rawFetched = map['fetchedAt'];
    return RssArticle(
      id: '${map['id'] ?? ''}',
      subscriptionId: '${map['subscriptionId'] ?? ''}',
      subscriptionTitle: '${map['subscriptionTitle'] ?? 'RSS 订阅'}',
      feedUrl: '${map['feedUrl'] ?? ''}',
      title: '${map['title'] ?? '（无标题）'}',
      summary: '${map['summary'] ?? ''}',
      bodyText: '${map['bodyText'] ?? ''}',
      publishedAt: '${map['publishedAt'] ?? ''}',
      link: map['link'] is String ? map['link'] as String : null,
      linkIssue: map['linkIssue'] is String ? map['linkIssue'] as String : null,
      isRead: map['isRead'] == true,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        rawFetched is int ? rawFetched : 0,
      ),
    );
  }
}

const Object _rssUnset = Object();
