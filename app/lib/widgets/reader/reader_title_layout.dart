part of 'reader_chapter_layout.dart';

@immutable
class ReaderTitlePiece {
  const ReaderTitlePiece({
    required this.text,
    required this.sourceStart,
    required this.top,
    required this.span,
    this.ruleDecorations = const ReaderRuleDecorations(),
    this.ruleMatches = const [],
    this.gapBefore = 0,
  });
  final String text;
  final int sourceStart;
  final double top;
  final TextSpan span;
  final ReaderRuleDecorations ruleDecorations;
  final List<ReaderRuleMatch> ruleMatches;
  final double gapBefore;
}

List<int> _readerTitleCuts(String text, ReaderPreferences prefs) {
  final type = prefs.style.integer('titleSegType');
  final cuts = <int>{0, text.length};
  if (type == 1) {
    final count = prefs.style.integer('titleSegDistance', 4);
    final prefix = text.characters.take(count).toString();
    if (prefix.length < text.length) cuts.add(prefix.length);
  } else if (type >= 2) {
    final flag = prefs.style.text('titleSegFlag');
    String pattern;
    if (type == 4) {
      pattern =
          r'^[\t\s　]*第[\t\s　]*(?:[0-9０-９]+|[零〇一二两兩三四五六七八九十百千万萬亿億壹贰貳叁參肆伍陆陸柒捌玖拾佰仟]+)[\t\s　]*[章节節篇回集话話]';
    } else if (type == 2) {
      final flags = flag
          .split(',')
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty);
      pattern = flags.map(RegExp.escape).join('|');
    } else {
      pattern = flag;
    }
    if (pattern.isNotEmpty) {
      try {
        for (final match in RegExp(pattern).allMatches(text)) {
          if (match.end > 0 && match.end < text.length) cuts.add(match.end);
        }
      } on FormatException {
        // An imported invalid expression keeps the original title intact.
      }
    }
  }
  return cuts.toList()..sort();
}

ReaderContentBlock _measureReaderTitle(
  String text, {
  required int start,
  required int legacyStart,
  required double top,
  required ReaderLayoutSpec spec,
  required String documentText,
  ReaderRuleResolver? ruleResolver,
}) {
  if (text.trim().isEmpty ||
      spec.preferences.titleAlignment == ReaderTitleAlignment.hidden) {
    return ReaderContentBlock(
      index: 0,
      text: text,
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: 0,
      span: TextSpan(text: text, style: spec.titleStyle),
      align: spec.titleAlign,
      lines: const [],
      documentText: documentText,
    );
  }
  if (spec.isVertical) {
    final double cell = math.max<double>(
      1.0,
      spec.textScaler.scale(spec.titleStyle.fontSize ?? 22) *
          (spec.titleStyle.height ?? 1),
    );
    final count = math.max(1, (spec.pageHeight / cell).floor());
    final lines = <ReaderTextLine>[];
    var offset = 0;
    var column = 0;
    var columnCount = 0;
    for (final grapheme in text.characters) {
      if (columnCount == count) {
        column++;
        columnCount = 0;
      }
      final previous = offset;
      offset += grapheme.length;
      if (columnCount == 0) {
        lines.add(
          ReaderTextLine(previous, offset, column * cell, (column + 1) * cell),
        );
      } else {
        final current = lines.removeLast();
        lines.add(
          ReaderTextLine(current.start, offset, current.top, current.bottom),
        );
      }
      columnCount++;
    }
    final resolver =
        ruleResolver ?? ReaderRuleResolver(preferences: spec.preferences);
    final matches = resolver.matches(
      text,
      title: true,
      sourceStart: start,
      documentText: documentText,
    );
    final span = buildReaderRuleSpanFromMatches(
      text,
      spec.titleStyle,
      spec.preferences,
      matches,
    );
    final immutableLines = List<ReaderTextLine>.unmodifiable(lines);
    final ruleDecorations = _buildReaderVerticalRuleDecorations(
      text: text,
      lines: immutableLines,
      matches: matches,
      preferences: spec.preferences,
      title: true,
      blockHeight: lines.last.bottom,
      paddingTop: spec.paddingTop,
      cell: cell,
    );
    return ReaderContentBlock(
      index: 0,
      text: text,
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: lines.last.bottom,
      span: span,
      align: spec.titleAlign,
      lines: immutableLines,
      documentText: documentText,
      ruleDecorations: ruleDecorations,
      ruleMatches: matches,
    );
  }
  final cuts = _readerTitleCuts(text, spec.preferences);
  final resolver =
      ruleResolver ?? ReaderRuleResolver(preferences: spec.preferences);
  final pieces = <ReaderTitlePiece>[];
  final lines = <ReaderTextLine>[];
  var y = spec.preferences.style.number('titleTopSpacing');
  var gapBefore = 0.0;
  for (var i = 0; i + 1 < cuts.length; i++) {
    final raw = text.substring(cuts[i], cuts[i + 1]);
    final visible = raw.trim();
    if (visible.isEmpty) continue;
    final sourceStart = cuts[i] + raw.indexOf(visible);
    final scale = pieces.isEmpty
        ? 1.0
        : spec.preferences.style.number('titleSegScaling', 1);
    final style = spec.titleStyle.copyWith(
      fontSize: spec.titleStyle.fontSize! * scale,
      letterSpacing: (spec.titleStyle.letterSpacing ?? 0) * scale,
    );
    final matches = resolver.matches(
      visible,
      title: true,
      sourceStart: start + sourceStart,
      documentText: documentText,
    );
    final span = buildReaderRuleSpanFromMatches(
      visible,
      style,
      spec.preferences,
      matches,
    );
    final painter = TextPainter(
      text: span,
      textAlign: spec.titleAlign,
      textDirection: TextDirection.ltr,
      textScaler: spec.textScaler,
      locale: AppLocaleService.instance.effectiveLocale,
    )..layout(minWidth: spec.width, maxWidth: spec.width);
    final ruleDecorations = buildReaderRuleDecorations(
      painter: painter,
      matches: matches,
      preferences: spec.preferences,
      title: true,
      textLength: visible.length,
    );
    final metrics = painter.computeLineMetrics();
    final starts = <int>[];
    var cursor = 0;
    for (final metric in metrics) {
      final range = painter.getLineBoundary(TextPosition(offset: cursor));
      starts.add(range.start);
      cursor = range.end;
      if (cursor < visible.length && visible.codeUnitAt(cursor) == 10) cursor++;
      final first = starts.length == 1;
      lines.add(
        ReaderTextLine(
          first ? cuts[i] : sourceStart + range.start,
          sourceStart + range.end,
          lines.isEmpty ? 0 : y + (first ? 0 : metric.baseline - metric.ascent),
          y + metric.baseline + metric.descent,
        ),
      );
    }
    pieces.add(
      ReaderTitlePiece(
        text: visible,
        sourceStart: sourceStart,
        top: y,
        span: span,
        ruleDecorations: ruleDecorations,
        ruleMatches: matches,
        gapBefore: gapBefore,
      ),
    );
    y += painter.height;
    painter.dispose();
    if (i + 2 < cuts.length) {
      gapBefore =
          _readerGlyphHeight(
            style.fontSize!,
            style.fontFamily,
            spec.textScaler,
          ) *
          spec.preferences.style.number('titleLineSpacingSub', 12) /
          10;
      y += gapBefore;
    }
  }
  y += spec.preferences.style.number('titleBottomSpacing');
  // Title whitespace and segment gaps belong to adjacent original offsets;
  // no synthetic newline enters the source/display mapping.
  final contiguous = <ReaderTextLine>[
    for (var i = 0; i < lines.length; i++)
      ReaderTextLine(
        i == 0 ? 0 : lines[i].start,
        i + 1 < lines.length ? lines[i + 1].start : text.length,
        lines[i].top,
        i + 1 < lines.length ? lines[i + 1].top : y,
      ),
  ];
  return ReaderContentBlock(
    index: 0,
    text: text,
    start: start,
    legacyStart: legacyStart,
    top: top,
    height: y,
    span: TextSpan(text: text, style: spec.titleStyle),
    align: spec.titleAlign,
    lines: List.unmodifiable(contiguous),
    titlePieces: List.unmodifiable(pieces),
    documentText: documentText,
  );
}

class _ReaderTitleDecorationPainter extends CustomPainter {
  const _ReaderTitleDecorationPainter(this.block, this.spec);
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  @override
  void paint(Canvas canvas, Size size) {
    for (final piece in block.titlePieces) {
      if (piece.ruleDecorations.isEmpty) continue;
      paintReaderRuleDecorationLayout(
        canvas,
        piece.ruleDecorations,
        spec.preferences,
        offset: Offset(0, piece.top),
        fullWidth: spec.width,
      );
    }
  }

  @override
  bool shouldRepaint(_ReaderTitleDecorationPainter oldDelegate) =>
      oldDelegate.block != block || oldDelegate.spec.differsForRender(spec);
}
