import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';

/// Optional section of a portable backup. The three mark types keep their
/// source coordinates so restoring does not depend on the current layout.
class ReaderMarksBackup {
  ReaderMarksBackup({
    required Iterable<ReaderBookmark> bookmarks,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> selections,
  }) : bookmarks = List.unmodifiable(bookmarks),
       paragraphs = List.unmodifiable(paragraphs),
       selections = List.unmodifiable(selections);

  final List<ReaderBookmark> bookmarks;
  final List<ReaderUnderline> paragraphs;
  final List<ReaderRangeUnderline> selections;

  int get underlineCount => paragraphs.length + selections.length;
  bool get isEmpty => bookmarks.isEmpty && underlineCount == 0;

  Map<String, Object> toJson() => {
    'bookmarks': bookmarks.map((item) => item.toMap()).toList(),
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'selections': selections.map((item) => item.toMap()).toList(),
  };

  factory ReaderMarksBackup.fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('备份中的阅读标记分段无效');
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
