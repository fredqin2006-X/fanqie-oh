import 'package:flutter/foundation.dart' show compute;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:flutter/material.dart' show InlineSpan, TextSpan, TextStyle;

import '../widgets/reader/reader_chapter_layout.dart';
import 'chapter_text_formatter.dart';
import 'reader_epub_document.dart';
import 'reader_highlight_rules.dart';
import 'text_replacement_engine.dart';

class ReaderEpubProjectionException implements Exception {
  const ReaderEpubProjectionException(this.message);
  final String message;
  @override
  String toString() => 'EPUB 正文映射失败：$message';
}

/// A prepared DOM and its exact final-display -> reader-source projection.
///
/// [html] keeps the original text nodes so HTML serialization cannot discard
/// emptied nodes or change their ordinals. Before indexing or displaying it,
/// the EPUB runtime must bind every node, check `original`, and set `text`.
class ReaderEpubProjection {
  ReaderEpubProjection._({
    required this.html,
    required this.sourceLength,
    required this.displayLength,
    required List<Map<String, dynamic>> nodes,
    required List<Map<String, dynamic>> media,
    required this.title,
  }) : nodes = List.unmodifiable(nodes),
       media = List.unmodifiable(media);

  final String html;
  final int sourceLength;
  final int displayLength;
  final List<Map<String, dynamic>> nodes;
  final List<Map<String, dynamic>> media;
  final Map<String, dynamic> title;

  Map<String, dynamic> toJson() => {
    'sourceLength': sourceLength,
    'displayLength': displayLength,
    'nodes': nodes,
    'media': media,
    'title': title,
  };

  static Future<ReaderEpubProjection> prepare({
    required String html,
    required ReaderChapterLayout layout,
    required String sectionPath,
    bool legacySource = false,
    bool allowEditedSource = false,
    String Function(String uri)? mediaSourceResolver,
  }) async {
    final input = (html, sectionPath, legacySource);
    final parsed = html.length < 32 * 1024
        ? _parseSource(input)
        : await compute(_parseSource, input);
    return _ProjectionBuilder(
      html,
      layout,
      sectionPath,
      legacySource,
      allowEditedSource,
      mediaSourceResolver,
    ).build(parsed);
  }

  static ReaderEpubProjection build({
    required String html,
    required ReaderChapterLayout layout,
    required String sectionPath,
    bool legacySource = false,
    bool allowEditedSource = false,
    String Function(String uri)? mediaSourceResolver,
  }) => _ProjectionBuilder(
    html,
    layout,
    sectionPath,
    legacySource,
    allowEditedSource,
    mediaSourceResolver,
  ).build();
}

// Keep Flutter layout and asset handles on the UI isolate. The worker only
// receives source strings and returns the sanitized DOM and logical blocks.
(dom.Document, ChapterContent) _parseSource((String, String, bool) input) {
  final (source, sectionPath, legacySource) = input;
  final document = html.parse(source, generateSpans: true);
  final body =
      document.body ?? (throw const ReaderEpubProjectionException('缺少 body'));
  for (final element in document.querySelectorAll(
    'script,iframe,object,embed,base,nav',
  )) {
    element.remove();
  }
  for (final element in document.querySelectorAll('*')) {
    element.attributes.removeWhere((key, value) {
      final name = key.toString().toLowerCase();
      return name.startsWith('on') ||
          name == 'srcdoc' ||
          const {
                'href',
                'src',
                'xlink:href',
                'action',
                'formaction',
              }.contains(name) &&
              value
                  .replaceAll(RegExp(r'[\x00-\x20]'), '')
                  .toLowerCase()
                  .startsWith('javascript:');
    });
  }
  final parsed = parseChapterContent(
    source,
    parsedBody: body,
    imageUrlResolver: legacySource
        ? null
        : (raw) => readerEpubImageUrl(sectionPath, raw),
  );
  return (document, parsed);
}

class _TextSlot {
  _TextSlot(this.node, this.original, this.order);
  final dom.Text node;
  final String original;
  final int order;
  final output = StringBuffer();
  final runs = <List<int>>[];
  final styles = <Map<String, dynamic>>[];
  int? anchor;
  int? _blockStart;
  int? _lastSourceEnd;

  void beginBlock(int sourceStart) {
    if (_blockStart != null &&
        _blockStart != sourceStart &&
        output.isNotEmpty) {
      final from = (_lastSourceEnd ?? sourceStart).clamp(0, sourceStart);
      append('\n', from, sourceStart, linear: sourceStart - from == 1);
    }
    _blockStart = sourceStart;
  }

  void addSourceAnchor(int from, int to) {
    final last = runs.lastOrNull;
    if (last != null && last[0] == last[1] && last[3] == from) {
      last[3] = to;
      return;
    }
    final following = runs.where((run) => run[2] >= to).toList()
      ..sort((a, b) => a[2].compareTo(b[2]));
    final preceding = runs.where((run) => run[3] <= from).toList()
      ..sort((a, b) => b[3].compareTo(a[3]));
    final offset = following.firstOrNull?[0] ?? preceding.firstOrNull?[1] ?? 0;
    runs.add([offset, offset, from, to, 0]);
  }

  void addStyle(int start, int end, Map<String, String> style) {
    if (style.isEmpty || end <= start) return;
    final last = styles.lastOrNull;
    if (last != null &&
        last['end'] == start &&
        last['style'].toString() == style.toString()) {
      last['end'] = end;
    } else {
      styles.add({'start': start, 'end': end, 'style': style});
    }
  }

  void append(String text, int from, int to, {required bool linear}) {
    if (text.isEmpty && from == to) return;
    final start = output.length;
    output.write(text);
    final end = output.length;
    _lastSourceEnd = to;
    if (runs.isNotEmpty) {
      final last = runs.last;
      if (linear && last[4] == 1 && last[1] == start && last[3] == from) {
        last[1] = end;
        last[3] = to;
        return;
      }
      if (!linear &&
          last[4] == 0 &&
          last[1] == start &&
          last[2] == from &&
          last[3] == to) {
        last[1] = end;
        return;
      }
    }
    runs.add([start, end, from, to, linear ? 1 : 0]);
  }
}

class _Unit {
  const _Unit(this.text, this.slot);
  final String text;
  // Null units are structural separators, already represented by DOM layout.
  final _TextSlot? slot;
}

class _DomBlock {
  _DomBlock(this.kind, this.units, this.element, this.order, {this.media});
  final String kind;
  final List<_Unit> units;
  final dom.Element element;
  final int order;
  final dom.Element? media;
  String get text =>
      kind == 'image' ? '\uFFFC' : units.map((unit) => unit.text).join();
}

class _Binding {
  const _Binding(this.domBlock, this.source);
  final _DomBlock domBlock;
  final ReaderSourceProjectionBlock source;
}

class _ProjectionBuilder {
  _ProjectionBuilder(
    this.source,
    this.layout,
    this.sectionPath,
    this.legacySource,
    this.allowEditedSource,
    this.mediaSourceResolver,
  );

  final String source;
  final ReaderChapterLayout layout;
  final String sectionPath;
  final bool legacySource;
  final bool allowEditedSource;
  final String Function(String uri)? mediaSourceResolver;
  final _slots = <dom.Text, _TextSlot>{};
  final _orders = <dom.Node, int>{};
  final _blocks = <_DomBlock>[];
  final _pending = <_Unit>[];
  final _media = <dom.Element>[];
  final _mediaRanges = <dom.Element, (int, int)>{};
  final _bindings = <_Binding>[];
  final _fallbackSlots = <dom.Element, _TextSlot>{};
  late dom.Document _document;
  late dom.Element _body;
  var _nextOrder = 0;

  static const _hidden = {
    'head',
    'script',
    'style',
    'template',
    'noscript',
    'title',
    'nav',
  };
  static const _paragraphs = {
    'address',
    'article',
    'aside',
    'blockquote',
    'dd',
    'div',
    'dl',
    'dt',
    'figcaption',
    'figure',
    'footer',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'li',
    'main',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'tr',
    'ul',
  };

  ReaderEpubProjection build([(dom.Document, ChapterContent)? prepared]) {
    final (document, parsed) =
        prepared ?? _parseSource((source, sectionPath, legacySource));
    _document = document;
    _body = document.body!;
    _index(_body);
    for (final child in _body.nodes.toList()) {
      _walk(child);
    }
    _flush();
    _verifyParsed(parsed);
    final sources = layout.projectionSourceBlocks;
    if (sources.isEmpty) {
      throw const ReaderEpubProjectionException('阅读器没有源块描述');
    }
    final used = <int>{};
    for (final block in sources.where((block) => block.sourceIndex != null)) {
      final index = block.sourceIndex!;
      if (index < 0 || index >= _blocks.length || !used.add(index)) {
        throw const ReaderEpubProjectionException('源块标识与原书不一致');
      }
      final original = _blocks[index];
      if (_kind(block.block) != original.kind) {
        throw ReaderEpubProjectionException('第 ${index + 1} 块类型与原书不一致');
      }
      if (original.text != block.sourceText &&
          !(allowEditedSource && original.kind == 'paragraph')) {
        throw ReaderEpubProjectionException('第 ${index + 1} 块源文本已变化');
      }
      _bind(original, block);
    }
    final title = sources.first;
    final omitted = [
      for (var i = 0; i < _blocks.length; i++)
        if (!used.contains(i)) i,
    ];
    if (omitted.isNotEmpty) {
      if (omitted.length != 1 ||
          _blocks[omitted.single].kind != 'paragraph' ||
          _blocks[omitted.single].text.replaceAll(RegExp(r'\s+'), '') !=
              title.sourceText.replaceAll(RegExp(r'\s+'), '')) {
        throw const ReaderEpubProjectionException('原书存在未对应的正文块');
      }
      _bind(_blocks[omitted.single], title);
    } else if (title.sourceText.isNotEmpty) {
      final heading = dom.Element.tag('h1')..text = title.sourceText;
      _body.nodes.insert(0, heading);
      _index(heading);
      final slot = _slots[heading.nodes.whereType<dom.Text>().single]!;
      _bind(_DomBlock('paragraph', _units(slot), heading, -1), title);
    }
    _bindings.sort(
      (a, b) => a.source.sourceStart.compareTo(b.source.sourceStart),
    );
    for (final binding in _bindings) {
      _projectBinding(binding);
    }
    _anchorSeparators();
    _insertGeneratedImages(sources);
    _anchorUnmappedMedia();
    _prepareOriginalMedia();
    _anchorUnmappedText();
    final elements = _body.querySelectorAll('*');
    _body.attributes['data-fq-epub-node'] = 'fq-epub-body';
    for (var i = 0; i < elements.length; i++) {
      elements[i].attributes['data-fq-epub-node'] = 'fq-epub-$i';
    }
    final nodes = <Map<String, dynamic>>[];
    for (final slot in _slots.values) {
      final parent = slot.node.parent;
      if (parent is! dom.Element || !_belongsToBody(slot.node)) continue;
      final siblings = parent.nodes.whereType<dom.Text>().toList();
      final ordinal = siblings.indexOf(slot.node);
      if (ordinal < 0) throw const ReaderEpubProjectionException('文本节点已脱离原书');
      final text = slot.output.toString();
      slot.runs.sort((a, b) {
        final position = a[0].compareTo(b[0]);
        return position != 0 ? position : a[2].compareTo(b[2]);
      });
      if (text.contains('\n') && parent.localName != 'pre') {
        final old = parent.attributes['style'] ?? '';
        parent.attributes['style'] = '$old;white-space:pre-wrap';
      }
      nodes.add({
        'element': parent.attributes['data-fq-epub-node'],
        'ordinal': ordinal,
        'original': slot.original,
        'text': text,
        'runs': slot.runs,
        if (slot.styles.isNotEmpty) 'styles': slot.styles,
      });
    }
    return ReaderEpubProjection._(
      html: _document.outerHtml,
      sourceLength: layout.sourceTextLength,
      displayLength: layout.textLength,
      nodes: nodes,
      title: _titleMetadata(),
      media: [
        for (final entry in _mediaRanges.entries)
          {
            'element': entry.key.attributes['data-fq-epub-node'],
            'start': entry.value.$1,
            'end': entry.value.$2,
          },
      ],
    );
  }

  void _index(dom.Node node) {
    _orders[node] = _nextOrder++;
    if (node is dom.Text) {
      _slots[node] = _TextSlot(node, node.data, _orders[node]!);
      return;
    }
    if (node is dom.Element && _hidden.contains(node.localName)) return;
    if (node is dom.Element &&
        const {'img', 'image', 'svg'}.contains(node.localName)) {
      _media.add(node);
    }
    for (final child in node.nodes) {
      _index(child);
    }
  }

  List<_Unit> _units(_TextSlot slot) => [
    for (var i = 0; i < slot.original.length; i++)
      _Unit(slot.original[i], slot),
  ];

  dom.Element _container(_TextSlot? slot) {
    var node = slot?.node.parent;
    while (node is dom.Element && node != _body) {
      if (_paragraphs.contains(node.localName)) return node;
      node = node.parent;
    }
    return _body;
  }

  void _flush() {
    if (_pending.isEmpty) return;
    for (final units in _normalize(_pending)) {
      final slot = units
          .map((unit) => unit.slot)
          .whereType<_TextSlot>()
          .firstOrNull;
      _blocks.add(
        _DomBlock('paragraph', units, _container(slot), slot?.order ?? 0),
      );
    }
    _pending.clear();
  }

  void _walk(dom.Node node) {
    if (node is dom.Text) {
      _pending.addAll(_units(_slots[node]!));
      return;
    }
    if (node is! dom.Element || _hidden.contains(node.localName)) return;
    final tag = node.localName;
    if (tag == 'pre') {
      _flush();
      _blocks.add(
        _DomBlock('code', _flatten(node, code: true), node, _orders[node]!),
      );
      return;
    }
    if (tag == 'table') {
      _flush();
      for (final caption in node.children.where(
        (child) => child.localName == 'caption',
      )) {
        final units = _normalizedElement(caption);
        if (units.isNotEmpty) {
          _blocks.add(
            _DomBlock('paragraph', units, caption, _orders[caption]!),
          );
        }
      }
      final units = _table(node);
      if (units != null) {
        _blocks.add(_DomBlock('table', units, node, _orders[node]!));
      }
      return;
    }
    if (tag == 'img' || tag == 'image' && !legacySource) {
      _flush();
      final single = parseChapterContent(
        tag == 'image' ? '<svg>${node.outerHtml}</svg>' : node.outerHtml,
        imageUrlResolver: legacySource
            ? null
            : (raw) => readerEpubImageUrl(sectionPath, raw),
      );
      if (single.blocks.isNotEmpty) {
        final block = single.blocks.single;
        if (block is ChapterImage) {
          _blocks.add(
            _DomBlock('image', const [], node, _orders[node]!, media: node),
          );
        } else if (block is ChapterParagraph) {
          final caption = dom.Element.tag('span')..text = block.text;
          final parent = node.parent;
          if (parent == null) {
            throw const ReaderEpubProjectionException('图片没有父节点');
          }
          parent.nodes.insert(parent.nodes.indexOf(node) + 1, caption);
          _index(caption);
          final slot = _slots[caption.nodes.whereType<dom.Text>().single]!;
          _blocks.add(
            _DomBlock('paragraph', _units(slot), caption, _orders[node]!),
          );
        }
      }
      return;
    }
    final paragraph = _paragraphs.contains(tag);
    if (paragraph || tag == 'br' || tag == 'hr') _flush();
    for (final child in node.nodes.toList()) {
      _walk(child);
    }
    if (paragraph) _flush();
    if (tag == 'td' || tag == 'th') _pending.add(const _Unit(' ', null));
  }

  List<_Unit> _flatten(dom.Node node, {bool code = false}) {
    if (node is dom.Text) return _units(_slots[node]!);
    if (node is! dom.Element || _hidden.contains(node.localName)) {
      return const [];
    }
    if (node.localName == 'br') return const [_Unit('\n', null)];
    if (node.localName == 'img' || node.localName == 'image' && !legacySource) {
      return const [];
    }
    final paragraph = !code && _paragraphs.contains(node.localName);
    return [
      if (paragraph) const _Unit('\n', null),
      for (final child in node.nodes) ..._flatten(child, code: code),
      if (paragraph) const _Unit('\n', null),
      if (!code && const {'td', 'th'}.contains(node.localName))
        const _Unit(' ', null),
    ];
  }

  List<_Unit> _normalizedElement(dom.Element element) {
    final paragraphs = _normalize(_flatten(element));
    return [
      for (var i = 0; i < paragraphs.length; i++) ...[
        if (i > 0) const _Unit('\n', null),
        ...paragraphs[i],
      ],
    ];
  }

  List<_Unit>? _table(dom.Element table) {
    final sourceRows = <List<dom.Element>>[];
    void visit(dom.Element element) {
      if (element != table && element.localName == 'table') return;
      if (element.localName == 'tr') {
        sourceRows.add(
          element.children
              .where((cell) => const {'td', 'th'}.contains(cell.localName))
              .toList(),
        );
        return;
      }
      for (final child in element.children) {
        visit(child);
      }
    }

    visit(table);
    if (sourceRows.isEmpty || sourceRows.every((row) => row.isEmpty)) {
      return null;
    }
    final rows = List.generate(sourceRows.length, (_) => <List<_Unit>?>[]);
    for (var row = 0; row < sourceRows.length; row++) {
      var column = 0;
      for (final cell in sourceRows[row]) {
        final columns = (int.tryParse(cell.attributes['colspan'] ?? '') ?? 1)
            .clamp(1, 1000);
        final rawRows = int.tryParse(cell.attributes['rowspan'] ?? '') ?? 1;
        final rowCount = (rawRows == 0 ? rows.length - row : rawRows).clamp(
          1,
          rows.length - row,
        );
        while (rows[row]
            .skip(column)
            .take(columns)
            .any((cell) => cell != null)) {
          column++;
        }
        for (var r = row; r < row + rowCount; r++) {
          while (rows[r].length < column + columns) {
            rows[r].add(null);
          }
          for (var c = column; c < column + columns; c++) {
            rows[r][c] = r == row && c == column
                ? _normalizedElement(cell)
                : const [];
          }
        }
        column += columns;
      }
    }
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    return [
      for (var row = 0; row < rows.length; row++) ...[
        if (row > 0) const _Unit('\n', null),
        for (var column = 0; column < columns; column++) ...[
          if (column > 0) const _Unit('\t', null),
          if (column < rows[row].length) ...?rows[row][column],
        ],
      ],
    ];
  }

  List<List<_Unit>> _normalize(List<_Unit> input) {
    var units = input.toList();
    var text = units.map((unit) => unit.text).join();
    for (final regex in [
      RegExp(r'\{!--.*?--\}'),
      RegExp(r'<!--.*?-->'),
      RegExp(r'\{!--\s*PGC_[A-Z_]+:[^\n]*$', multiLine: true),
    ]) {
      final next = <_Unit>[];
      var cursor = 0;
      for (final match in regex.allMatches(text)) {
        next.addAll(units.sublist(cursor, match.start));
        next.add(_Unit(' ', units[match.start].slot));
        cursor = match.end;
      }
      next.addAll(units.sublist(cursor));
      units = next;
      text = units.map((unit) => unit.text).join();
    }
    final lines = <List<_Unit>>[[]];
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      if (const {
        '\r',
        '\n',
        '\u0085',
        '\u2028',
        '\u2029',
      }.contains(unit.text)) {
        if (unit.text == '\r' &&
            i + 1 < units.length &&
            units[i + 1].text == '\n') {
          i++;
        }
        lines.add([]);
      } else {
        lines.last.add(unit.text == '\u00a0' ? _Unit(' ', unit.slot) : unit);
      }
    }
    final result = <List<_Unit>>[];
    for (var line in lines) {
      String value() => line.map((unit) => unit.text).join();
      void trim() {
        final raw = value();
        final start = raw.length - raw.trimLeft().length;
        final end = raw.trimRight().length;
        line = end <= start ? [] : line.sublist(start, end);
      }

      trim();
      while (line.isNotEmpty &&
          const {'\u200b', '\ufeff'}.contains(line.first.text)) {
        line = line.sublist(1);
      }
      while (line.isNotEmpty &&
          const {'\u200b', '\ufeff'}.contains(line.last.text)) {
        line = line.sublist(0, line.length - 1);
      }
      trim();
      if (line.isNotEmpty) result.add(line);
    }
    return result;
  }

  void _verifyParsed(ChapterContent parsed) {
    if (parsed.blocks.length != _blocks.length) {
      throw const ReaderEpubProjectionException('DOM 与章节解析器的块数不一致');
    }
    for (var i = 0; i < _blocks.length; i++) {
      final block = parsed.blocks[i];
      final actual = _blocks[i];
      if (block is ChapterImage && actual.kind == 'image') continue;
      if (block is ChapterCodeBlock && block.text == '\n${actual.text}') {
        final slot = _ownerAt(actual.units, 0, actual.element);
        actual.units.insert(0, _Unit('\n', slot));
      }
      final kind = switch (block) {
        ChapterParagraph() => 'paragraph',
        ChapterImage() => 'image',
        ChapterCodeBlock() => 'code',
        ChapterTableBlock() => 'table',
      };
      if (actual.kind != kind || actual.text != block.readerText) {
        throw ReaderEpubProjectionException('第 ${i + 1} 块无法精确还原原书文本');
      }
    }
  }

  String _kind(ReaderContentBlock block) => block.isImage
      ? 'image'
      : block.isCode
      ? 'code'
      : block.isTable
      ? 'table'
      : 'paragraph';

  void _bind(_DomBlock original, ReaderSourceProjectionBlock block) {
    _bindings.add(_Binding(original, block));
  }

  void _projectBinding(_Binding binding) {
    final original = binding.domBlock;
    final block = binding.source;
    if (original.media case final media?) {
      _mediaRanges[media] = (block.sourceStart, block.sourceEnd);
      return;
    }
    var units = original.units;
    if (original.text != block.sourceText) {
      // Only explicit local edits or the normalized synthetic title reach here.
      // A changed span stays on its first exact DOM anchor; it is never spread
      // proportionally across inline elements.
      final before = original.text;
      final after = block.sourceText;
      var prefix = 0;
      while (prefix < before.length &&
          prefix < after.length &&
          before[prefix] == after[prefix]) {
        prefix++;
      }
      var suffix = 0;
      while (suffix < before.length - prefix &&
          suffix < after.length - prefix &&
          before[before.length - suffix - 1] ==
              after[after.length - suffix - 1]) {
        suffix++;
      }
      final owner = _ownerAt(units, prefix, original.element);
      units = [
        ...units.take(prefix),
        for (var i = prefix; i < after.length - suffix; i++)
          _Unit(after[i], owner),
        ...units.skip(before.length - suffix),
      ];
    }
    if (units.length != block.sourceText.length) {
      throw const ReaderEpubProjectionException('正文字符来源长度不一致');
    }
    for (final slot
        in original.units.map((unit) => unit.slot).whereType<_TextSlot>()) {
      slot.anchor ??= block.sourceStart;
    }
    final styles = block.block.isProse && !block.block.isTitle
        ? _spanStyles(block.block.span, block.block.text, layout.spec.bodyStyle)
        : const <({int start, int end, Map<String, String> style})>[];
    var styleIndex = 0;
    for (var local = 0; local < block.displayText.length; local++) {
      final display = block.displayStart + local;
      final start = layout.sourceOffsetForDisplay(display);
      final end = layout.sourceOffsetForDisplay(
        display + 1,
        bias: TextBoundaryBias.end,
      );
      if (start < block.sourceStart || end > block.sourceEnd || end < start) {
        throw const ReaderEpubProjectionException('显示字符跨越了源块边界');
      }
      final sourceLocal = (start - block.sourceStart).clamp(0, units.length);
      final unit = sourceLocal < units.length ? units[sourceLocal] : null;
      if (unit?.slot == null &&
          unit?.text == block.displayText[local] &&
          end == start + 1) {
        continue;
      }
      final owner = _ownerAt(units, sourceLocal, original.element);
      owner.anchor ??= start;
      owner.beginBlock(block.sourceStart);
      final domStart = owner.output.length;
      owner.append(
        block.displayText[local],
        start,
        end,
        linear: end == start + 1,
      );
      while (styleIndex < styles.length && styles[styleIndex].end <= local) {
        styleIndex++;
      }
      if (styleIndex < styles.length && styles[styleIndex].start <= local) {
        owner.addStyle(domStart, owner.output.length, styles[styleIndex].style);
      }
    }
    // Deleted source text must retain an exact zero-width seek target.
    for (var local = 0; local < block.sourceText.length; local++) {
      final start = block.sourceStart + local;
      final from = layout.displayOffsetForSource(start);
      final to = layout.displayOffsetForSource(
        start + 1,
        bias: TextBoundaryBias.end,
      );
      if (from == to || units[local].slot == null) {
        final owner = _ownerAt(units, local, original.element);
        owner.anchor ??= start;
        owner.addSourceAnchor(start, start + 1);
      }
    }
  }

  _TextSlot _ownerAt(List<_Unit> units, int offset, dom.Element fallback) {
    for (var i = offset; i < units.length; i++) {
      if (units[i].slot case final slot?) return slot;
    }
    for (var i = offset - 1; i >= 0; i--) {
      if (units[i].slot case final slot?) return slot;
    }
    return _fallbackSlots.putIfAbsent(fallback, () {
      final text = dom.Text(' ');
      fallback.nodes.add(text);
      _index(text);
      return _slots[text]!;
    });
  }

  void _insertGeneratedImages(List<ReaderSourceProjectionBlock> sources) {
    final originals = sources.map((source) => source.block).toSet();
    final insertions = <dom.Element, dom.Element>{};
    for (final block in layout.blocks.where(
      (block) => block.isImage && !originals.contains(block),
    )) {
      final image = block.illustration!;
      final resolve = mediaSourceResolver;
      if (resolve == null) {
        throw const ReaderEpubProjectionException('正文插图缺少可供 EPUB 读取的资源地址');
      }
      final url = resolve(image.url);
      if (url.isEmpty) throw const ReaderEpubProjectionException('正文插图资源不可用');
      final anchor = layout.sourceOffsetForDisplay(block.start);
      final binding = _bindings
          .where((binding) => binding.source.displayEnd <= block.start)
          .lastOrNull;
      if (binding == null ||
          binding.domBlock.element == _body ||
          _bindings.any(
            (other) =>
                other != binding &&
                other.source.sourceStart > binding.source.sourceStart &&
                (other.domBlock.element == binding.domBlock.element ||
                    _isWithin(
                      other.domBlock.element,
                      binding.domBlock.element,
                    )),
          )) {
        throw const ReaderEpubProjectionException('正文插图没有独立且唯一的原书段落锚点');
      }
      var previous = binding.domBlock.element;
      previous = insertions[previous] ?? previous;
      final element = dom.Element.tag('img')
        ..attributes['src'] = url
        ..attributes['alt'] = image.alt
        ..attributes['data-fq-epub-generated'] = 'true';
      final parent = previous.parent;
      if (parent == null) {
        throw const ReaderEpubProjectionException('正文插图的锚点已脱离 DOM');
      }
      parent.nodes.insert(parent.nodes.indexOf(previous) + 1, element);
      insertions[binding.domBlock.element] = element;
      _index(element);
      _mediaRanges[element] = (anchor, anchor);
    }
  }

  void _anchorUnmappedMedia() {
    for (final media in _media) {
      if (_mediaRanges.containsKey(media)) continue;
      final order = _orders[media] ?? 0;
      final previous = _previousBinding(order);
      final next = _nextBinding(order);
      final anchor =
          previous?.source.sourceEnd ?? next?.source.sourceStart ?? 0;
      _mediaRanges[media] = (anchor, anchor);
    }
  }

  void _prepareOriginalMedia() {
    for (final media in _media) {
      final tag = media.localName;
      if (tag != 'img' && tag != 'image' ||
          media.attributes['data-fq-epub-generated'] == 'true') {
        continue;
      }
      for (final name in [
        'data-src',
        'data-original',
        'src',
        'href',
        'xlink:href',
      ]) {
        final raw = media.attributes.entries
            .where((entry) => entry.key.toString() == name)
            .firstOrNull
            ?.value
            .trim();
        if (raw == null || raw.isEmpty) continue;
        final resolved = readerEpubImageUrl(sectionPath, raw);
        if (resolved == null) continue;
        final url = mediaSourceResolver?.call(resolved) ?? raw;
        if (url.isEmpty) {
          throw const ReaderEpubProjectionException('原书图片资源不可用');
        }
        if (tag == 'img') {
          media.attributes['src'] = url;
        } else {
          media.attributes.removeWhere(
            (key, _) =>
                key.toString() == 'href' || key.toString() == 'xlink:href',
          );
          media.attributes['href'] = url;
        }
        break;
      }
    }
  }

  void _anchorUnmappedText() {
    for (final slot in _slots.values) {
      if (slot.runs.isNotEmpty) continue;
      final previous = _previousBinding(slot.order);
      final next = _nextBinding(slot.order);
      final anchor =
          slot.anchor ??
          previous?.source.sourceEnd ??
          next?.source.sourceStart ??
          0;
      slot.runs.add([0, 0, anchor, anchor, 0]);
    }
  }

  _Binding? _previousBinding(int order) {
    final candidates =
        _bindings.where((binding) => binding.domBlock.order <= order).toList()
          ..sort((a, b) => b.domBlock.order.compareTo(a.domBlock.order));
    return candidates.firstOrNull;
  }

  _Binding? _nextBinding(int order) {
    final candidates =
        _bindings.where((binding) => binding.domBlock.order > order).toList()
          ..sort((a, b) => a.domBlock.order.compareTo(b.domBlock.order));
    return candidates.firstOrNull;
  }

  void _anchorSeparators() {
    for (var i = 0; i + 1 < _bindings.length; i++) {
      final binding = _bindings[i];
      final from = binding.source.sourceEnd;
      final to = _bindings[i + 1].source.sourceStart;
      if (to <= from || binding.source.block.isImage) continue;
      final slot = binding.domBlock.units
          .map((unit) => unit.slot)
          .whereType<_TextSlot>()
          .lastOrNull;
      slot?.addSourceAnchor(from, to);
    }
  }

  bool _belongsToBody(dom.Node node) => _isWithin(node, _body);

  bool _isWithin(dom.Node node, dom.Node ancestor) {
    dom.Node? current = node;
    while (current != null) {
      if (identical(current, ancestor)) return true;
      current = current.parent;
    }
    return false;
  }

  Map<String, dynamic> _titleMetadata() {
    final block = layout.blocks.first;
    final binding = _bindings
        .where((binding) => binding.source.block.isTitle)
        .firstOrNull;
    if (binding != null &&
        (binding.domBlock.element == _body ||
            _bindings.any(
              (other) =>
                  other != binding &&
                  _isWithin(other.domBlock.element, binding.domBlock.element),
            ))) {
      throw const ReaderEpubProjectionException('原书标题与其他正文共用容器，无法独立设置标题');
    }
    return {
      'element': binding?.domBlock.element.attributes['data-fq-epub-node'],
      'start': layout.sourceOffsetForDisplay(block.start),
      'end': layout.sourceOffsetForDisplay(
        block.end,
        bias: TextBoundaryBias.end,
      ),
      'hidden': layout.spec.preferences.titleAlignment.name == 'hidden',
      'pieces': [
        for (final piece in block.titlePieces)
          {
            'text': piece.text,
            'start': layout.sourceOffsetForDisplay(
              block.start + piece.sourceStart,
            ),
            'end': layout.sourceOffsetForDisplay(
              block.start + piece.sourceStart + piece.text.length,
              bias: TextBoundaryBias.end,
            ),
            'top': piece.top,
            'gapBefore': piece.gapBefore,
            'scale':
                (piece.span.style?.fontSize ??
                    layout.spec.titleStyle.fontSize ??
                    1) /
                (layout.spec.titleStyle.fontSize ?? 1),
            'style': {
              ..._styleDifference(
                piece.span.style ?? layout.spec.titleStyle,
                layout.spec.titleStyle,
              ),
              if (piece.span.style?.letterSpacing != null &&
                  (piece.span.style?.fontSize ?? 0) > 0)
                'letter-spacing':
                    '${piece.span.style!.letterSpacing! / piece.span.style!.fontSize!}em',
            },
            'styles': [
              for (final range in _spanStyles(
                piece.span,
                piece.text,
                piece.span.style ?? layout.spec.titleStyle,
              ))
                {'start': range.start, 'end': range.end, 'style': range.style},
            ],
          },
      ],
    };
  }

  List<({int start, int end, Map<String, String> style})> _spanStyles(
    InlineSpan span,
    String text,
    TextStyle base,
  ) {
    final result = <({int start, int end, Map<String, String> style})>[];
    final plain = StringBuffer();
    void visit(InlineSpan node, TextStyle inherited) {
      if (node is! TextSpan) return;
      final style = inherited.merge(node.style);
      final value = node.text ?? '';
      final start = plain.length;
      plain.write(value);
      final css = _styleDifference(style, base);
      if (css.isNotEmpty && value.isNotEmpty) {
        result.add((start: start, end: plain.length, style: css));
      }
      for (final child in node.children ?? const <InlineSpan>[]) {
        visit(child, style);
      }
    }

    visit(span, base);
    if (plain.toString() != text) {
      throw const ReaderEpubProjectionException('文字样式范围与最终正文不一致');
    }
    return result;
  }

  Map<String, String> _styleDifference(TextStyle style, TextStyle base) {
    String? fontSource;
    if (style.fontFamily != null && style.fontFamily != base.fontFamily) {
      final store = ReaderHighlightRuleStore.instance;
      final rule = store
          .effective(layout.spec.preferences.style)
          .where(
            (rule) =>
                rule.config.text('fontPath').isNotEmpty &&
                store.fontFamily(rule.config.text('fontPath')) ==
                    style.fontFamily,
          )
          .firstOrNull;
      if (rule != null) {
        fontSource = mediaSourceResolver?.call(
          Uri.file(rule.config.text('fontPath')).toString(),
        );
        if (fontSource == null || fontSource.isEmpty) {
          throw const ReaderEpubProjectionException('规则字体缺少原书资源地址');
        }
      }
    }
    return {
      if (style.color != null && style.color != base.color)
        'color':
            '#${style.color!.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}',
      if (style.fontWeight != null && style.fontWeight != base.fontWeight)
        'font-weight': '${style.fontWeight!.value}',
      if (style.fontStyle != null && style.fontStyle != base.fontStyle)
        'font-style': style.fontStyle!.name,
      if (style.fontSize != null && style.fontSize != base.fontSize)
        'font-size': '${style.fontSize}px',
      if (style.letterSpacing != null &&
          style.letterSpacing != base.letterSpacing)
        'letter-spacing': '${style.letterSpacing}px',
      if (style.fontFamily != null && style.fontFamily != base.fontFamily)
        'font-family': style.fontFamily!,
      'font-src': ?fontSource,
    };
  }
}
