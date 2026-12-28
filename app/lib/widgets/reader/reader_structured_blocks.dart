part of 'reader_chapter_layout.dart';

TextStyle _codeStyle(ReaderLayoutSpec spec) => spec.bodyStyle.copyWith(
  fontFamily: switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => 'Menlo',
    TargetPlatform.windows => 'Consolas',
    _ => 'monospace',
  },
  letterSpacing: 0,
  fontWeight: FontWeight.normal,
);

ReaderContentBlock _measureCode(
  ChapterCodeBlock code, {
  required int index,
  required int start,
  required int legacyStart,
  required double top,
  required ReaderLayoutSpec spec,
}) {
  final span = TextSpan(text: code.text, style: _codeStyle(spec));
  final painter = TextPainter(
    text: span,
    textDirection: TextDirection.ltr,
    textScaler: spec.textScaler,
    locale: AppLocaleService.instance.effectiveLocale,
  )..layout(minWidth: spec.width, maxWidth: spec.width);
  try {
    final metrics = painter.computeLineMetrics();
    final lines = <ReaderTextLine>[];
    var cursor = 0;
    for (var i = 0; i < metrics.length; i++) {
      final range = painter.getLineBoundary(TextPosition(offset: cursor));
      var end = range.end;
      // The newline belongs to the line before it, including blank lines and
      // the final newline. Page fragments then concatenate to the exact source.
      if (end < code.text.length && code.text.codeUnitAt(end) == 10) end++;
      final lineTop = i == 0 ? 0.0 : metrics[i].baseline - metrics[i].ascent;
      final bottom = i + 1 < metrics.length
          ? metrics[i + 1].baseline - metrics[i + 1].ascent
          : painter.height;
      lines.add(ReaderTextLine(cursor, end, lineTop, bottom));
      cursor = end;
    }
    return ReaderContentBlock(
      index: index,
      text: code.text,
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: painter.height,
      span: span,
      align: TextAlign.start,
      lines: List.unmodifiable(lines),
      code: code,
    );
  } finally {
    painter.dispose();
  }
}

double _tableCellWidth(ReaderLayoutSpec spec, int columns) => math.max(
  spec.textScaler.scale(spec.bodyStyle.fontSize!) * 7,
  spec.pageWidth / columns,
);

List<double> _tableRowHeights(ChapterTableBlock table, ReaderLayoutSpec spec) {
  final width = _tableCellWidth(spec, table.rows.first.length) - 17;
  return [
    for (var row = 0; row < table.rows.length; row++)
      table.rows[row].fold<double>(0, (height, cell) {
        final painter = TextPainter(
          text: TextSpan(
            text: cell,
            style: spec.bodyStyle.copyWith(
              fontWeight: table.headerRows.contains(row)
                  ? FontWeight.bold
                  : spec.bodyStyle.fontWeight,
            ),
          ),
          textDirection: TextDirection.ltr,
          textScaler: spec.textScaler,
          locale: AppLocaleService.instance.effectiveLocale,
        )..layout(maxWidth: width);
        final measured = painter.height + 17;
        painter.dispose();
        return math.max(height, measured);
      }),
  ];
}

ReaderContentBlock _measureTable(
  ChapterTableBlock table, {
  required int index,
  required int start,
  required int legacyStart,
  required double top,
  required ReaderLayoutSpec spec,
}) {
  final naturalHeight = _tableRowHeights(
    table,
    spec,
  ).fold<double>(1, (a, b) => a + b);
  final height = spec.paged ? spec.pageHeight : naturalHeight;
  return ReaderContentBlock(
    index: index,
    text: table.readerText,
    start: start,
    legacyStart: legacyStart,
    top: top,
    height: height,
    span: const TextSpan(),
    align: TextAlign.start,
    lines: [ReaderTextLine(0, table.readerText.length, 0, height)],
    table: table,
  );
}

class _ReaderTable extends StatefulWidget {
  const _ReaderTable({
    required this.table,
    required this.spec,
    this.selection,
    required this.highlightColor,
  });
  final ChapterTableBlock table;
  final ReaderLayoutSpec spec;
  final (int, int)? selection;
  final Color highlightColor;

  @override
  State<_ReaderTable> createState() => _ReaderTableState();
}

class _ReaderTableState extends State<_ReaderTable> {
  final _targetCell = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealSelection();
  }

  @override
  void didUpdateWidget(_ReaderTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection ||
        oldWidget.spec.differsForRender(widget.spec)) {
      _revealSelection();
    }
  }

  void _revealSelection() {
    if (widget.selection == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _targetCell.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target, alignment: 0.5).ignore();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final table = widget.table;
    final spec = widget.spec;
    final columns = table.rows.first.length;
    final cellWidth = _tableCellWidth(spec, columns);
    final heights = _tableRowHeights(table, spec);
    var offset = 0;
    var targetAssigned = false;
    Widget cellContent(String cell, int row) {
      final range = widget.selection;
      final selected =
          range != null && range.$1 < offset + cell.length && range.$2 > offset;
      offset += cell.length + 1; // Same tab/newline separators as readerText.
      final target = selected && !targetAssigned;
      if (target) targetAssigned = true;
      return SizedBox(
        key: target ? _targetCell : null,
        height: heights[row],
        child: ColoredBox(
          key: selected ? const ValueKey('reader-table-match') : null,
          color: selected ? widget.highlightColor : Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              cell,
              style: spec.bodyStyle.copyWith(
                fontWeight: table.headerRows.contains(row)
                    ? FontWeight.bold
                    : spec.bodyStyle.fontWeight,
              ),
              textScaler: spec.textScaler,
              textDirection: TextDirection.ltr,
              locale: AppLocaleService.instance.effectiveLocale,
            ),
          ),
        ),
      );
    }

    final grid = Table(
      key: const ValueKey('reader-table-grid'),
      defaultColumnWidth: FixedColumnWidth(cellWidth),
      border: TableBorder.all(color: spec.blockBorder),
      children: [
        for (var row = 0; row < table.rows.length; row++)
          TableRow(
            decoration: table.headerRows.contains(row)
                ? BoxDecoration(color: spec.blockBackground)
                : null,
            children: [
              for (final cell in table.rows[row]) cellContent(cell, row),
            ],
          ),
      ],
    );
    final horizontal = SingleChildScrollView(
      key: const ValueKey('reader-table-horizontal'),
      primary: false,
      scrollDirection: Axis.horizontal,
      child: SizedBox(width: cellWidth * columns, child: grid),
    );
    return ClipRect(
      child: spec.paged
          ? SingleChildScrollView(
              key: const ValueKey('reader-table-vertical'),
              primary: false,
              child: horizontal,
            )
          : horizontal,
    );
  }
}
