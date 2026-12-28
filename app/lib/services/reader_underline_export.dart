import 'dart:convert';

import 'reader_underline_store.dart';

/// Portable export for manual underlines. Bookmarks and AI display marks are
/// intentionally outside this format.
class ReaderUnderlineExport {
  const ReaderUnderlineExport._();

  static String toJson({
    required String bookId,
    required String title,
    required String author,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> ranges,
  }) => const JsonEncoder.withIndent('  ').convert({
    'format': 'fqapp-reader-underlines',
    'version': 1,
    'bookId': bookId,
    'title': title,
    'author': author,
    'paragraphs': paragraphs.map((item) => item.toMap()).toList(),
    'ranges': ranges.map((item) => item.toMap()).toList(),
  });

  static String toMarkdown({
    required String title,
    required String author,
    required Iterable<ReaderUnderline> paragraphs,
    required Iterable<ReaderRangeUnderline> ranges,
    required Map<String, String> chapterTitles,
    List<String> chapterOrder = const [],
  }) {
    final marks = <_MarkdownUnderline>[
      for (final mark in paragraphs) _MarkdownUnderline.paragraph(mark),
      for (final mark in ranges) _MarkdownUnderline.range(mark),
    ];
    final order = {
      for (var index = 0; index < chapterOrder.length; index++)
        chapterOrder[index]: index,
    };
    marks.sort((a, b) {
      final chapter = (order[a.chapterId] ?? order.length).compareTo(
        order[b.chapterId] ?? order.length,
      );
      if (chapter != 0) return chapter;
      final chapterId = a.chapterId.compareTo(b.chapterId);
      if (chapterId != 0) return chapterId;
      // Legacy paragraph marks only store an ordinal, while range marks use
      // source character offsets. Group the types before comparing positions.
      final kind = a.kindOrder.compareTo(b.kindOrder);
      if (kind != 0) return kind;
      final offset = a.offset.compareTo(b.offset);
      if (offset != 0) return offset;
      return a.createdAt.compareTo(b.createdAt);
    });
    final heading = author.trim().isEmpty ? title : '$title · ${author.trim()}';
    final output = StringBuffer('# $heading\n\n');
    if (marks.isEmpty) return output.toString();
    output.writeln('每章先列段落划线（按段落顺序），再列选文划线（按原文位置）。\n');
    String? currentChapter;
    for (final item in marks) {
      if (currentChapter != item.chapterId) {
        currentChapter = item.chapterId;
        output.writeln('\n## ${chapterTitles[currentChapter] ?? '目录外章节'}\n');
      }
      output.writeln('### ${item.kind} · ${_colorLabel(item.color)}\n');
      for (final line in item.text.split('\n')) {
        output.writeln('> $line');
      }
      if (item.note.trim().isNotEmpty) {
        output.writeln('\n备注：${item.note.trim()}');
      }
      output.writeln();
    }
    return output.toString();
  }

  static String _colorLabel(int? color) {
    if (color == null) return '跟随主题';
    return '#${color.toRadixString(16).padLeft(8, '0').toUpperCase()}';
  }
}

class _MarkdownUnderline {
  const _MarkdownUnderline({
    required this.chapterId,
    required this.offset,
    required this.createdAt,
    required this.kindOrder,
    required this.kind,
    required this.text,
    required this.note,
    required this.color,
  });

  factory _MarkdownUnderline.paragraph(ReaderUnderline mark) =>
      _MarkdownUnderline(
        chapterId: mark.chapterId,
        offset: mark.blockIndex,
        createdAt: mark.createdAt,
        kindOrder: 0,
        kind: '段落划线',
        text: mark.text,
        note: mark.note,
        color: mark.color,
      );

  factory _MarkdownUnderline.range(ReaderRangeUnderline mark) =>
      _MarkdownUnderline(
        chapterId: mark.chapterId,
        offset: mark.start,
        createdAt: mark.createdAt,
        kindOrder: 1,
        kind: '选文划线',
        text: mark.text,
        note: mark.note,
        color: mark.color,
      );

  final String chapterId;
  final int offset;
  final int createdAt;
  final int kindOrder;
  final String kind;
  final String text;
  final String note;
  final int? color;
}
