//! Launch recommendation from `GET /reading/bookapi/read_progress/recommend/`.
//!
//! This is the book the upstream client puts behind its「继续阅读」row on a cold
//! start. It returns one full book object (~195 fields); the reader only needs
//! the card fields below, so this model keeps that subset explicit.
//!
//! Core forwards it as `GET /api/v1/recommend/read-progress`.
library;

import 'media_item.dart';

/// One recommended book, normalised into the fields a shelf card needs.
class ReadingRecommendation {
  const ReadingRecommendation({
    this.bookId = '',
    this.title = '',
    this.author = '',
    this.cover = '',
    this.abstract = '',
    this.category = '',
    this.tags = '',
    this.subInfo = '',
    this.lastChapterTitle = '',
    this.readCount = 0,
    this.wordNumber = 0,
    this.creationStatus = -1,
    this.score = 0,
  });

  final String bookId;
  final String title;
  final String author;
  final String cover;

  /// Upstream `abstract`; empty when the payload carries none.
  final String abstract;

  /// `category_fm`, a comma-separated list of category ids.
  final String category;

  /// `tags`, already comma-joined by the upstream.
  final String tags;

  /// Human-readable read-count line such as `372万人在读`.
  final String subInfo;

  /// Latest chapter title, used as the card caption.
  final String lastChapterTitle;

  final int readCount;
  final int wordNumber;

  /// `creation_status`: 0 finished, 1 serial, 4 paused, -1 unknown.
  final int creationStatus;

  /// Rating on a 0–10 scale, 0 when unknown.
  final double score;

  bool get isEmpty => bookId.isEmpty || title.isEmpty;

  /// Card item for [openBookDetail]. Only the fields the recommendation carries
  /// are filled; `badge` stays empty because the payload has no badge string.
  MediaItem toMediaItem() => MediaItem(
    id: bookId,
    title: title,
    cover: cover,
    author: author,
    badge: '',
    ep: lastChapterTitle,
    kind: 'book',
    readCount: readCount > 0 ? '$readCount' : '',
    creationStatus: creationStatus,
    wordNumber: wordNumber,
    score: score > 0 ? score : null,
  );

  static ReadingRecommendation? fromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! Map) return null;
    final bookId = _string(data['book_id']);
    final title = _string(data['book_name']);
    if (bookId.isEmpty || title.isEmpty) return null;
    return ReadingRecommendation(
      bookId: bookId,
      title: title,
      author: _string(data['author']),
      cover: _string(data['thumb_url']),
      abstract: _string(data['abstract']),
      category: _string(data['category_fm']),
      tags: _string(data['tags']),
      subInfo: _string(data['sub_info']),
      lastChapterTitle: _string(data['last_chapter_title']),
      readCount: _int(data['read_count']),
      wordNumber: _int(data['word_number']),
      creationStatus: data.containsKey('creation_status')
          ? _int(data['creation_status'])
          : -1,
      score: _double(data['score']),
    );
  }

  static String _string(Object? value) {
    if (value is String) return value;
    if (value == null) return '';
    return '$value';
  }

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  static double _double(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? 0;
  }
}
