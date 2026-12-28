import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';

/// Identifying summary of a locally imported book carried alongside its
/// bookmarks and underlines so another device can recognize and rebind them.
class LocalBookMarksInfo {
  const LocalBookMarksInfo({
    required this.sourceBookId,
    required this.title,
    this.author = '',
    this.format = '',
    this.chapterCount = 0,
  });

  final String sourceBookId;
  final String title;
  final String author;
  final String format;
  final int chapterCount;

  Map<String, Object> toJson() => {
    'sourceBookId': sourceBookId,
    'title': title,
    if (author.isNotEmpty) 'author': author,
    if (format.isNotEmpty) 'format': format,
    if (chapterCount > 0) 'chapterCount': chapterCount,
  };

  static LocalBookMarksInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sourceBookId = raw['sourceBookId'];
    final title = raw['title'];
    final author = raw['author'] ?? '';
    final format = raw['format'] ?? '';
    final chapterCount = raw['chapterCount'] ?? 0;
    if (sourceBookId is! String ||
        !sourceBookId.startsWith('local_') ||
        title is! String ||
        author is! String ||
        format is! String ||
        chapterCount is! int ||
        chapterCount < 0) {
      return null;
    }
    return LocalBookMarksInfo(
      sourceBookId: sourceBookId,
      title: title,
      author: author,
      format: format,
      chapterCount: chapterCount,
    );
  }
}

/// Optional section of a local file export. The three mark types keep their
/// source coordinates so restoring does not depend on the current layout.
class ReaderMarksBackup {
  ReaderMarksBackup({
    required Iterable<ReaderBookmark> bookmarks,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> selections,
    Map<String, LocalBookMarksInfo> localBooks = const {},
  }) : bookmarks = List.unmodifiable(bookmarks),
       paragraphs = List.unmodifiable(paragraphs),
       selections = List.unmodifiable(selections),
       localBooks = Map.unmodifiable(localBooks);

  final List<ReaderBookmark> bookmarks;
  final List<ReaderUnderline> paragraphs;
  final List<ReaderRangeUnderline> selections;
  final Map<String, LocalBookMarksInfo> localBooks;

  int get underlineCount => paragraphs.length + selections.length;
  bool get isEmpty => bookmarks.isEmpty && underlineCount == 0;
  bool get hasLocalMarks =>
      bookmarks.any((item) => item.bookId.startsWith('local_')) ||
      paragraphs.any((item) => item.bookId.startsWith('local_')) ||
      selections.any((item) => item.bookId.startsWith('local_'));

  Map<String, Object> toJson() => {
    'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'selections': selections.map((item) => item.toMap()).toList(),
    if (localBooks.isNotEmpty)
      'localBooks': [for (final info in localBooks.values) info.toJson()],
  };

  factory ReaderMarksBackup.fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('备份中的阅读标记分段无效');
    final rawLocalBooks = raw['localBooks'];
    final localBooks = <String, LocalBookMarksInfo>{};
    if (rawLocalBooks != null) {
      if (rawLocalBooks is! List || rawLocalBooks.length > 2000) {
        throw const FormatException('备份中的本地书籍元信息格式无效');
      }
      for (final entry in rawLocalBooks) {
        final info = LocalBookMarksInfo.fromJson(entry);
        if (info == null || localBooks.containsKey(info.sourceBookId)) {
          throw const FormatException('备份中的本地书籍元信息无效或重复');
        }
        localBooks[info.sourceBookId] = info;
      }
    }
    return ReaderMarksBackup(
      bookmarks: _decode(
        raw['bookmarks'],
        ReaderBookmark.fromMap,
        (item) => item.key,
      ),
      paragraphs: _decode(raw['paragraphs'], (raw) {
        if (raw is! Map ||
            !_position(raw['blockIndex']) ||
            (raw['paraIndex'] != null && !_position(raw['paraIndex']))) {
          return null;
        }
        return ReaderUnderline.fromMap(raw);
      }, (item) => item.key),
      selections: _decode(raw['selections'], (raw) {
        if (raw is! Map || !_position(raw['start']) || !_position(raw['end'])) {
          return null;
        }
        return ReaderRangeUnderline.fromMap(raw);
      }, (item) => item.key),
      localBooks: localBooks,
    );
  }

  static bool _position(Object? value) => value is int && value >= 0;

  static List<T> _decode<T>(
    Object? raw,
    T? Function(Object?) parse,
    String Function(T) key,
  ) {
    if (raw is! List || raw.length > 10000) {
      throw const FormatException('备份中的阅读标记数量或格式无效');
    }
    final result = <T>[];
    final seen = <String>{};
    for (final entry in raw) {
      final item = parse(entry);
      if (item == null || !seen.add(key(item))) {
        throw const FormatException('备份中有无效或重复的阅读标记');
      }
      result.add(item);
    }
    return result;
  }
}
