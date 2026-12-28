import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../services/app_locale_service.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/chapter_cache_store.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_dialogue.dart';
import '../../services/ai_reading/ai_models.dart';
import '../../services/text_replacement_engine.dart';
import '../../services/reader_underline_store.dart';
import '../../services/reader_highlight_rules.dart';
import 'reader_bubble.dart';
import 'reader_illustration.dart';
import 'reader_downloaded_illustration.dart';
import '../../models/chapter_ideas.dart';
import 'reader_text_selection.dart';
import 'reader_theme.dart';
import 'reader_rule_rendering.dart';

part 'reader_structured_blocks.dart';
part 'reader_title_layout.dart';

/// 与 AI 校对快照段落一一对应的正文块。
///
/// 快照只收录 [ChapterParagraph]，标题、图片、代码块和表格都不参与
/// paragraphIndex；跳转定位必须使用同一口径，否则含结构化块的章节会错位。
List<ReaderContentBlock> readerSnapshotBlocks(ReaderChapterLayout layout) => [
  for (final block in layout.blocks)
    if (!block.isTitle &&
        block.isProse &&
        block.index != layout.snapshotTitleBlockIndex)
      block,
];

String? readerVerticalUnsupportedReason(ChapterContent content) {
  if (content.blocks.any((block) => block is! ChapterParagraph)) {
    return '本章含图片、表格或代码块，已回退横排';
  }
  final text = content.blocks.map((block) => block.readerText).join('\n');
  if (RegExp(
    r'[\u0590-\u08ff\u200f\u202b\u202e\u2067\ufb1d-\ufdff\ufe70-\ufefc]',
  ).hasMatch(text)) {
    return '本章含 RTL 文字，已回退横排';
  }
  return null;
}

/// Layout measurement inputs. Paint-only attributes (text/title/background
/// colours, theme, page mode) are compared separately by [sameVisual] so a
/// theme or colour change reuses the measured chapter and only restyles it.
@immutable
class ReaderLayoutSpec {
  final Size viewport;
  final TextScaler textScaler;
  final ReaderPreferences preferences;
  final TextStyle bodyStyle;
  final TextStyle titleStyle;
  final TextAlign titleAlign;
  final double paddingLeft;
  final double paddingRight;
  final double paddingTop;
  final double paddingBottom;
  final double paragraphSpacing;
  final bool firstLineIndent;
  final bool justifyText;
  final int columns;
  final Color blockBackground;
  final Color blockBorder;
  final bool paged;
  final String _metricStyleSignature;
  final String _paintStyleSignature;

  ReaderLayoutSpec({
    required this.viewport,
    required this.textScaler,
    required this.preferences,
    required String? fontFamily,
  }) : paddingLeft = preferences.paddingLeft,
       paddingRight = preferences.paddingRight,
       paddingTop = preferences.paddingTop,
       paddingBottom = preferences.paddingBottom,
       blockBackground = preferences.themePreset.fieldColor,
       blockBorder = preferences.themePreset.borderColor,
       paged = preferences.pageMode == ReaderPageMode.paged,
       paragraphSpacing =
           _readerGlyphHeight(preferences.fontSize, fontFamily, textScaler) *
           preferences.paragraphSpacing /
           10,
       firstLineIndent = preferences.paragraphIndentCount > 0,
       justifyText = preferences.justifyText,
       columns = preferences.columnsFor(viewport),
       titleAlign = preferences.titleAlignment == ReaderTitleAlignment.center
           ? TextAlign.center
           : TextAlign.start,
       bodyStyle = TextStyle(
         inherit: false,
         color: preferences.effectiveTextColor,
         fontFamily: fontFamily,
         fontSize: preferences.fontSize,
         fontWeight:
             FontWeight.values[(preferences.fontWeight ~/ 100 - 1).clamp(0, 8)],
         height: preferences.lineHeight,
         letterSpacing: preferences.letterSpacing * preferences.fontSize,
         textBaseline: TextBaseline.alphabetic,
       ),
       titleStyle = TextStyle(
         inherit: false,
         color: preferences.effectiveTitleColor,
         fontFamily: preferences.style.text('titleFontFamily').isEmpty
             ? fontFamily
             : preferences.style.text('titleFontFamily'),
         fontSize: preferences.titleSize,
         fontWeight:
             FontWeight.values[((preferences.style.integer('titleBold', 400) ==
                                 0
                             ? 400
                             : preferences.style.integer('titleBold', 400)) ~/
                         100 -
                     1)
                 .clamp(0, 8)],
         height: preferences.style.number('titleLineSpacingExtra', 12) / 10,
         letterSpacing: preferences.letterSpacing * preferences.titleSize,
         textBaseline: TextBaseline.alphabetic,
       ),
       _metricStyleSignature = _readerStyleSignature(
         preferences.style.values,
         paintOnly: false,
       ),
       _paintStyleSignature = _readerStyleSignature(
         preferences.style.values,
         paintOnly: true,
       );

  double get horizontalPadding => paddingLeft;
  double get verticalPadding => paddingTop;
  double get pageWidth =>
      math.max(1, viewport.width - paddingLeft - paddingRight);
  double get columnGap => columns > 1
      ? math.min(math.max(24.0, paddingLeft + paddingRight), pageWidth * 0.25)
      : 0;
  double get width => columns > 1
      ? math.max(1, (pageWidth - columnGap * (columns - 1)) / columns)
      : pageWidth;
  double get pagePadding => paddingTop;
  double get pagePaddingBottom => paddingBottom;
  double get pageHeight =>
      math.max(1, viewport.height - pagePadding - pagePaddingBottom);
  bool get isVertical =>
      preferences.textLayoutMode == ReaderTextLayoutMode.vertical;
  double get pageFlowExtent => isVertical ? pageWidth : pageHeight;
  double get verticalCellExtent => math.max(
    1,
    textScaler.scale(bodyStyle.fontSize ?? 18) * (bodyStyle.height ?? 1),
  );
  double get navigationHeight => math.max(48, textScaler.scale(14) * 1.4 + 24);
  double get footerHeight => navigationHeight + 12;
  double spacingAfter(ReaderContentBlock block) =>
      block.isTitle ? 0 : paragraphSpacing;

  /// Whether both specs measure text identically. Page mode, theme colours,
  /// text/title colours and background/border colours do not participate.
  @override
  bool operator ==(Object other) =>
      other is ReaderLayoutSpec && _matches(other);

  /// Whether only paint-time attributes changed. Measurement is reusable and
  /// the existing layout can be restyled in place.
  bool sameVisual(ReaderLayoutSpec other) =>
      bodyStyle.color == other.bodyStyle.color &&
      titleStyle.color == other.titleStyle.color &&
      blockBackground == other.blockBackground &&
      blockBorder == other.blockBorder &&
      paged == other.paged &&
      preferences.themePreset == other.preferences.themePreset &&
      _paintStyleSignature == other._paintStyleSignature;

  /// True when geometry or paint inputs changed.
  bool differsForRender(ReaderLayoutSpec other) =>
      this != other || !sameVisual(other);

  /// A footer resize must preserve a partially visible text line. Every text
  /// and column input still has to match before reusing that pixel remainder.
  bool hasSameLayoutExceptHeight(ReaderLayoutSpec other) =>
      _matches(other, ignoreHeight: true);

  bool _matches(ReaderLayoutSpec other, {bool ignoreHeight = false}) =>
      (ignoreHeight
          ? viewport.width == other.viewport.width
          : viewport == other.viewport) &&
      textScaler == other.textScaler &&
      _sameTextMetrics(bodyStyle, other.bodyStyle) &&
      _sameTextMetrics(titleStyle, other.titleStyle) &&
      titleAlign == other.titleAlign &&
      paddingLeft == other.paddingLeft &&
      paddingRight == other.paddingRight &&
      paddingTop == other.paddingTop &&
      paddingBottom == other.paddingBottom &&
      paragraphSpacing == other.paragraphSpacing &&
      firstLineIndent == other.firstLineIndent &&
      justifyText == other.justifyText &&
      columns == other.columns &&
      paged == other.paged &&
      _metricStyleSignature == other._metricStyleSignature &&
      preferences.titleAlignment == other.preferences.titleAlignment &&
      isVertical == other.isVertical;

  @override
  int get hashCode => Object.hash(
    viewport,
    textScaler,
    _textMetricsHash(bodyStyle),
    _textMetricsHash(titleStyle),
    titleAlign,
    paddingLeft,
    paddingRight,
    paddingTop,
    paddingBottom,
    paragraphSpacing,
    firstLineIndent,
    justifyText,
    columns,
    paged,
    _metricStyleSignature,
    preferences.titleAlignment,
    isVertical,
  );
}

bool _isPaintStyleKey(String key) =>
    key.startsWith('textColor') ||
    key.startsWith('titleColor') ||
    key.startsWith('textAccentColor') ||
    key.startsWith('bgStr') ||
    key.startsWith('bgType') ||
    key == 'bgAlpha' ||
    key.startsWith('underlineColor') ||
    key == 'underlineHeight' ||
    key == 'underlinePadding' ||
    key == 'underlineExtend' ||
    key == 'dottedLine' ||
    key == 'dottedBase' ||
    key == 'dottedRatio';

String _readerStyleSignature(
  Map<String, dynamic> values, {
  required bool paintOnly,
}) => jsonEncode(<String, dynamic>{
  for (final entry in values.entries)
    if (_isPaintStyleKey(entry.key) == paintOnly) entry.key: entry.value,
});

bool _sameTextMetrics(TextStyle a, TextStyle b) =>
    a.inherit == b.inherit &&
    a.fontFamily == b.fontFamily &&
    a.fontSize == b.fontSize &&
    a.fontWeight == b.fontWeight &&
    a.fontStyle == b.fontStyle &&
    a.letterSpacing == b.letterSpacing &&
    a.wordSpacing == b.wordSpacing &&
    a.height == b.height &&
    a.textBaseline == b.textBaseline &&
    a.locale == b.locale;

int _textMetricsHash(TextStyle s) => Object.hash(
  s.inherit,
  s.fontFamily,
  s.fontSize,
  s.fontWeight,
  s.fontStyle,
  s.letterSpacing,
  s.wordSpacing,
  s.height,
  s.textBaseline,
  s.locale,
);

double _readerGlyphHeight(double size, String? family, TextScaler scaler) {
  final painter = TextPainter(
    text: TextSpan(
      text: '国',
      style: TextStyle(fontSize: size, fontFamily: family),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout();
  final height = painter.height;
  painter.dispose();
  return height;
}

@immutable
class ReaderTextLine {
  final int start;
  final int end;
  final double top;
  final double bottom;

  const ReaderTextLine(this.start, this.end, this.top, this.bottom);

  double get height => bottom - top;
}

/// Reader-local glyph bounds for vertical text. The source offset still
/// addresses UTF-16 text; iteration snaps to complete user-perceived
/// characters so emoji, combining sequences and Japanese dakuten stay whole.
Rect readerVerticalGlyphRect(
  ReaderContentBlock block,
  ReaderLayoutSpec spec,
  int offset,
) {
  for (final line in block.lines) {
    final characters = block.text
        .substring(line.start, line.end)
        .characters
        .toList(growable: false);
    var characterOffset = line.start;
    for (var index = 0; index < characters.length; index++) {
      final grapheme = characters[index];
      final end = characterOffset + grapheme.length;
      if (offset >= characterOffset && offset < end) {
        final double cell = block.isTitle
            ? math.max<double>(
                1.0,
                spec.textScaler.scale(spec.titleStyle.fontSize ?? 22) *
                    (spec.titleStyle.height ?? 1),
              )
            : spec.verticalCellExtent;
        return Rect.fromLTWH(
          block.height - line.bottom,
          spec.paddingTop + index * cell,
          line.height,
          cell,
        );
      }
      characterOffset = end;
    }
  }
  return Rect.zero;
}

@immutable
class ReaderContentBlock {
  final int index;
  final String text;
  final int start;
  final int legacyStart;
  final double top;
  final double height;
  final TextSpan span;
  final TextAlign align;
  final List<ReaderTextLine> lines;
  final ChapterImage? illustration;
  final ChapterCodeBlock? code;
  final ChapterTableBlock? table;
  final String? documentText;
  final int ruleContextStart;
  final List<ReaderTitlePiece> titlePieces;
  final ReaderRuleDecorations ruleDecorations;
  final List<ReaderRuleMatch> ruleMatches;
  final ChapterIllustrationScope? illustrationScope;

  /// Upstream paragraph id, when the source carried one. Paragraph-comment
  /// bubbles are keyed by this, not by the block's ordinal position.
  ///
  /// The 听书 timeline addresses text by this id too, so listen-along
  /// highlighting resolves through it rather than through [index].
  final int? paraIndex;

  /// Inline `<blk>` boundaries of this paragraph, in reading order.
  ///
  /// `positionV2` from the audio timeline addresses text as
  /// `(element index, offset inside that element)`, so turning it into a
  /// paragraph offset needs these. Empty when the markup had no `<blk>` or the
  /// paragraph was rewritten while parsing; callers then use the paragraph-level
  /// offsets, which every point carries as well.
  final List<ChapterBlkSpan> blkSpans;

  /// Identity of this paragraph for local features (划线, the long-press menu):
  /// [paraIndex] when the markup carried one, else an ordinal-derived id. The
  /// title block has none — it is not a paragraph the user edits.
  final int? textId;

  /// Start of this paragraph's audio in the chapter, in milliseconds, when the
  /// chapter shipped a spoken timeline. 从本段听 seeks to this.
  final int? startMs;

  /// Paragraph-comment count rendered as a bubble at the end of the last line;
  /// null when the paragraph has none or the upstream gate did not pass.
  final int? bubbleCount;

  /// Which official mask the bubble uses; see [bubbleCount].
  final ParagraphBubbleVariant? bubbleVariant;

  /// Whether this paragraph carries a locally saved 划线.
  final bool underlined;

  /// Resolved manual underline color, including the theme fallback.
  final Color? underlineColor;

  /// Whether [underlineColor] came from the theme fallback rather than an
  /// explicit user-selected color. Explicit colors are preserved across theme
  /// switches even when they happen to equal the old theme default.
  final bool underlineUsesThemeColor;

  const ReaderContentBlock({
    required this.index,
    required this.text,
    required this.start,
    required this.legacyStart,
    required this.top,
    required this.height,
    required this.span,
    required this.align,
    required this.lines,
    this.illustration,
    this.code,
    this.table,
    this.documentText,
    this.ruleContextStart = 0,
    this.titlePieces = const [],
    this.ruleDecorations = const ReaderRuleDecorations(),
    this.ruleMatches = const [],
    this.illustrationScope,
    this.paraIndex,
    this.textId,
    this.startMs,
    this.bubbleCount,
    this.bubbleVariant,
    this.underlined = false,
    this.underlineColor,
    this.underlineUsesThemeColor = false,
    this.blkSpans = const [],
  });

  int get end => start + text.length;
  bool get isTitle => index == 0;
  bool get isImage => illustration != null;
  bool get isCode => code != null;
  bool get isTable => table != null;
  bool get isProse => !isImage && !isCode && !isTable;
  bool get hasBubble => bubbleCount != null;
}

/// Translates a TTS sentence range into layout display-text coordinates.
///
/// TTS text is the chapter title (when [spokenTitleLength] > 0) and the body
/// paragraphs (title stripped, images excluded) joined by '\n'; the layout
/// blocks are `[title, ...body]` with image blocks consuming layout space
/// only (placeholder + separator). Walking the blocks while tracking the TTS
/// cursor aligns the two spaces exactly, including chapters with
/// illustrations. A range landing on a paragraph separator clamps to the
/// previous paragraph's end; a range with no overlap returns null.
({int start, int end})? narrationLayoutRange(
  ReaderChapterLayout layout,
  ({int start, int end}) ttsRange, {
  int spokenTitleLength = 0,
}) {
  var ttsCursor = 0;
  var layoutStart = -1;
  var layoutEnd = -1;
  if (spokenTitleLength > 0 && layout.blocks.isNotEmpty) {
    final titleBlock = layout.blocks[0];
    final from = math.max(ttsRange.start, 0);
    final to = math.min(ttsRange.end, spokenTitleLength);
    if (to > from) {
      final localStart = from.clamp(0, titleBlock.text.length);
      final localEnd = to.clamp(localStart, titleBlock.text.length);
      if (localEnd > localStart) {
        layoutStart = titleBlock.start + localStart;
        layoutEnd = titleBlock.start + localEnd;
      }
    }
    ttsCursor = spokenTitleLength + 1; // '\n' separator after the title.
  }
  for (var i = 1; i < layout.blocks.length; i++) {
    final block = layout.blocks[i];
    if (!block.isProse) continue;
    final ttsStart = ttsCursor;
    final ttsEnd = ttsCursor + block.text.length;
    final from = math.max(ttsRange.start, ttsStart) - ttsStart;
    final to = math.min(ttsRange.end, ttsEnd) - ttsStart;
    if (to > from) {
      final start = block.start + from;
      final end = block.start + to;
      if (layoutStart < 0) layoutStart = start;
      layoutEnd = end;
    }
    ttsCursor = ttsEnd + 1; // '\n' separator in TTS text.
  }
  if (layoutStart < 0) return null;
  return (start: layoutStart, end: layoutEnd);
}

/// Maps a 听书 time-point range onto the layout's absolute character offsets.
///
/// The upstream addresses text by **paragraph id** (`<p idx="N">`, which the
/// official client calls `IDragonParagraph.getId()`), not by display order, so
/// the match goes through [ReaderContentBlock.paraIndex]. Display order and id
/// order disagree whenever the markup holds marker-only or empty paragraphs —
/// which is why counting paragraphs here lit the wrong text.
/// Replacement maps translate the original paragraph offsets into display text.
///
/// Offsets are half-open here: the caller passes `endOffset + 1` because the
/// upstream end offset is inclusive (official `toTargetTextBlock` does the same
/// `+1`).
///
/// When [startElementIndex]/[startElementOffset] are supplied and the paragraph
/// recorded its `<blk>` spans, the start is narrowed to that element:
/// `positionV2` addresses text one level deeper than the paragraph.
///
/// Returns `null` when the point addresses nothing in this layout — a stale
/// timeline, a title-only point, or a paragraph this chapter does not render.
/// Callers treat that as "no highlight": a wrong highlight is worse than none.
({int start, int end})? audioTimePointLayoutRange(
  ReaderChapterLayout layout,
  int startPara,
  int startParaOff,
  int endPara,
  int endParaOff, {
  int? startElementIndex,
  int? startElementOffset,
}) {
  final from = _blockByParaId(layout, startPara);
  final to = endPara == startPara ? from : _blockByParaId(layout, endPara);
  if (from == null || to == null) return null;

  final fromSource = layout._sourceBlockAtDisplayOffset(from.start);
  final toSource = layout._sourceBlockAtDisplayOffset(to.start);
  final startInPara = _paraOffset(
    from,
    startParaOff,
    startElementIndex,
    startElementOffset,
  ).clamp(0, fromSource.text.length);
  // A range that spans paragraphs lights from this paragraph's start offset to
  // the last one's end offset; the single absolute span covers everything
  // between them, which is what the reader paints.
  final endInPara = endParaOff.clamp(0, toSource.text.length);

  final start =
      from.start +
      (fromSource.map?.toDisplay(startInPara, bias: TextBoundaryBias.start) ??
          startInPara);
  final end =
      to.start +
      (toSource.map?.toDisplay(endInPara, bias: TextBoundaryBias.end) ??
          endInPara);
  if (end <= start) return null;
  return (start: start, end: end);
}

/// The block whose upstream paragraph id is [paraId], if this layout renders it.
ReaderContentBlock? _blockByParaId(ReaderChapterLayout layout, int paraId) {
  for (final block in layout.blocks) {
    if (block.isImage) continue;
    if (block.paraIndex == paraId) return block;
  }
  return null;
}

/// Paragraph offset for a point, preferring the `positionV2` element when the
/// paragraph recorded its `<blk>` boundaries.
int _paraOffset(
  ReaderContentBlock block,
  int paraOffset,
  int? elementIndex,
  int? elementOffset,
) {
  final spans = block.blkSpans;
  // element_index < 0 means the upstream sent no element coordinate, and in that
  // case element_offset already is the paragraph offset (official `S(-1, x)`
  // returns x unchanged).
  if (spans.isEmpty || elementIndex == null || elementIndex < 0) {
    return paraOffset;
  }
  final offset = elementOffset ?? 0;
  for (final span in spans) {
    if (span.elementIndex < elementIndex) continue;
    if (span.elementIndex == elementIndex) {
      return span.start + offset.clamp(0, span.length);
    }
    break;
  }
  // The element is not in this paragraph: trust the paragraph-level offset,
  // which the upstream sends alongside every positionV2.
  return paraOffset;
}

/// A slice retains its original paragraph layout, including justification.
/// Reflowing a substring here would change line breaks and repeat indentation.
@immutable
class ReaderPageFragment {
  final ReaderContentBlock block;
  final int firstLine;
  final int lastLine;
  final double top;
  final int column;

  const ReaderPageFragment({
    required this.block,
    required this.firstLine,
    required this.lastLine,
    required this.top,
    this.column = 0,
  });

  double get sourceTop => block.lines[firstLine].top;
  double get height => block.lines[lastLine].bottom - sourceTop;
  int get start => block.start + block.lines[firstLine].start;
  int get end => block.start + block.lines[lastLine].end;
  String get text =>
      block.text.substring(start - block.start, end - block.start);
}

@immutable
class ReaderTextPage {
  final List<ReaderPageFragment> fragments;

  const ReaderTextPage(this.fragments);

  int get start => fragments.first.start;
  int get end => fragments.last.end;
  double get height {
    var maxBottom = 0.0;
    for (final fragment in fragments) {
      final bottom = fragment.top + fragment.height;
      if (bottom > maxBottom) maxBottom = bottom;
    }
    return maxBottom;
  }
}

// Note: 两种阅读方式共用行测量，进度保存规范化正文的文字偏移；见
// .agents/notes/implemented/feature/2026-09-10-reader-pagination.md
class _SourceBlock {
  const _SourceBlock(
    this.start,
    this.text,
    this.displayStart,
    this.displayLength,
    this.map,
    this.sourceIndex,
  );
  final int start, displayStart, displayLength;
  final String text;
  final int? sourceIndex;
  final TextOffsetMap? map;
  int get end => start + text.length;
}

/// Read-only content coordinates, independent of Flutter line/page geometry.
class ReaderSourceProjectionBlock {
  const ReaderSourceProjectionBlock({
    required this.sourceStart,
    required this.sourceText,
    required this.displayStart,
    required this.displayText,
    required this.sourceIndex,
    required this.block,
  });

  final int sourceStart;
  final String sourceText;
  final int displayStart;
  final String displayText;
  final int? sourceIndex;
  final ReaderContentBlock block;
  int get sourceEnd => sourceStart + sourceText.length;
  int get displayEnd => displayStart + displayText.length;
}

/// Resumable counterpart of the [ReaderChapterLayout] factory.
///
/// The synchronous factory measures every paragraph in one go, which is where
/// the reader spends its frame budget when a chapter changes. This builder
/// runs the same steps in the same order, but [step] stops after a caller
/// chosen number of source elements so the work can be spread over frames.
class ReaderChapterLayoutBuilder {
  ReaderChapterLayoutBuilder({
    required this.title,
    required ChapterContent content,
    required this.spec,
    this.replacement,
    this.illustrationScope,
    this.paragraphBubbles = const {},
    this.paragraphBubbleVariants = const {},
    this.underlinedParagraphs = const {},
    this.paragraphUnderlineColors = const {},
    this.defaultParagraphUnderlineColor,
    this.inlineImages = const {},
    this.inlineImageHeight = .65,
    this.bubbleBuilder,
  }) {
    final source = replacement?.source ?? content;
    final removeSameTitle = spec.preferences.style.flag(
      '_removeSameTitle',
      true,
    );
    final body = removeSameTitle ? source.withoutLeadingTitle(title) : source;
    // AI 快照始终剔除开头的同标题正文段；关闭「移除重复标题」时该段仍
    // 显示在布局里，但跳转映射必须依旧跳过它，否则段落下标会错位一段。
    if (!removeSameTitle) {
      final titleKey = title.replaceAll(RegExp(r'\s+'), '');
      if (titleKey.isNotEmpty) {
        for (var i = 0; i < source.blocks.length; i++) {
          final block = source.blocks[i];
          if (block is! ChapterParagraph || block.isImageCaption) continue;
          if (block.text.replaceAll(RegExp(r'\s+'), '') == titleKey) {
            _snapshotTitleElementIndex = i + 1;
          }
          break;
        }
      }
    }
    _sourceIndices = {
      for (var i = 0; i < source.blocks.length; i++) source.blocks[i]: i,
    };
    _legacyText = [
      if (title.isNotEmpty) title,
      ...splitChapterParagraphs(body.legacyText),
    ].join('\n');
    final effectiveTitle = replacement?.displayTitle ?? title;
    _elements = [ChapterParagraph(title), ...body.blocks];
    _display = [
      for (var i = 0; i < _elements.length; i++)
        i == 0
            ? ChapterParagraph(effectiveTitle)
            : (_sourceIndices[_elements[i]] == null
                  ? _elements[i]
                  : replacement
                            ?.content
                            .blocks[_sourceIndices[_elements[i]]!] ??
                        _elements[i]),
    ];
    final ruleContexts = <int, ({String text, int start})>{
      0: (text: effectiveTitle, start: 0),
    };
    var ruleCursor = 0;
    var groupStart = 0;
    final groupIndices = <int>[];
    final groupTexts = <String>[];
    void flushRuleContext() {
      final context = (text: groupTexts.join('\n'), start: groupStart);
      for (final index in groupIndices) {
        ruleContexts[index] = context;
      }
      groupIndices.clear();
      groupTexts.clear();
    }

    for (var i = 0; i < _elements.length; i++) {
      if (i > 0 && _display[i] is ChapterParagraph) {
        if (groupIndices.isEmpty) groupStart = ruleCursor;
        groupIndices.add(i);
        groupTexts.add(_display[i].readerText);
      } else {
        flushRuleContext();
      }
      ruleCursor +=
          _display[i].readerText.length + (i == 0 && title.isEmpty ? 0 : 1);
    }
    flushRuleContext();
    _ruleContexts = ruleContexts;
    _ruleResolver = ReaderRuleResolver(preferences: spec.preferences);
    highlightRuleRevision = _ruleResolver.highlightRuleRevision;
    characterRuleRevision = _ruleResolver.characterRuleRevision;
  }

  final String title;
  final ReaderLayoutSpec spec;
  final TextReplacementResult? replacement;
  final ChapterIllustrationScope? illustrationScope;
  final Map<int, int> paragraphBubbles;
  final Map<int, ParagraphBubbleVariant> paragraphBubbleVariants;
  final Set<int> underlinedParagraphs;
  final Map<int, Color> paragraphUnderlineColors;
  final Color? defaultParagraphUnderlineColor;
  final Map<int, List<ChapterImage>> inlineImages;
  final double inlineImageHeight;
  final Widget Function(
    int paraIndex,
    int count,
    ParagraphBubbleVariant variant,
  )?
  bubbleBuilder;

  late final Map<ChapterBlock, int> _sourceIndices;
  final List<_SourceBlock> _sourceBlocks = <_SourceBlock>[];
  late final String _legacyText;
  late final List<ChapterBlock> _elements;
  late final List<ChapterBlock> _display;
  late final Map<int, ({String text, int start})> _ruleContexts;
  int? _snapshotTitleElementIndex;
  int? _snapshotTitleBlockIndex;
  late final ReaderRuleResolver _ruleResolver;
  late final int highlightRuleRevision;
  late final int characterRuleRevision;

  final List<ReaderContentBlock> _blocks = <ReaderContentBlock>[];
  int _elementIndex = 0;
  int _sourceOffset = 0;
  int _offset = 0;
  int _legacyCursor = 0;
  double _top = 0.0;
  int _generatedTextLength = 0;
  int _paragraphIndex = 0;
  ReaderChapterLayout? _result;

  bool get isDone => _result != null;

  /// 0..1 progress through the source elements.
  double get progress =>
      _elements.isEmpty ? 1 : _elementIndex / _elements.length;

  ReaderChapterLayout? get result => _result;

  void measureAll() {
    while (!step(maxElements: 1 << 30)) {
      // Keep running until the whole chapter is measured.
    }
  }

  /// Measures at most [maxElements] source elements.
  ///
  /// Returns true once the layout is complete and [result] is available.
  bool step({int maxElements = 4}) {
    if (_result != null) return true;
    final end = math.min(_elements.length, _elementIndex + maxElements);
    for (; _elementIndex < end; _elementIndex++) {
      final elementIndex = _elementIndex;
      final element = _elements[elementIndex];
      final sourceText = element.readerText;
      final originalIndex = _sourceIndices[element];
      final transformed = elementIndex == 0
          ? _display[0]
          : (originalIndex == null
                ? element
                : replacement?.content.blocks[originalIndex] ?? element);
      final text = transformed.readerText;
      _sourceBlocks.add(
        _SourceBlock(
          _sourceOffset,
          sourceText,
          _offset,
          text.length,
          elementIndex == 0
              ? replacement?.titleMap
              : (originalIndex == null
                    ? null
                    : replacement?.paragraphMaps[originalIndex]),
          originalIndex,
        ),
      );
      _sourceOffset +=
          sourceText.length + (elementIndex == 0 && sourceText.isEmpty ? 0 : 1);
      var legacyStart = _legacyCursor;
      if (element is ChapterParagraph) {
        if (_legacyText.startsWith(sourceText, _legacyCursor)) {
          legacyStart = _legacyCursor;
        } else {
          final found = _legacyText.indexOf(sourceText, _legacyCursor);
          if (found >= 0) legacyStart = found;
        }
        _legacyCursor = (legacyStart + sourceText.length).clamp(
          0,
          _legacyText.length,
        );
      }
      final paraIndex = element is ChapterParagraph ? element.paraIndex : null;
      final startMs = element is ChapterParagraph ? element.startMs : null;
      final blkSpans = element is ChapterParagraph
          ? element.blkSpans
          : const <ChapterBlkSpan>[];
      final bubbleCount = paraIndex == null
          ? null
          : paragraphBubbles[paraIndex];
      final bubbleVariant = paraIndex == null
          ? ParagraphBubbleVariant.plain
          : paragraphBubbleVariants[paraIndex] ?? ParagraphBubbleVariant.plain;
      final bubble = bubbleCount == null || bubbleBuilder == null
          ? null
          : bubbleBuilder!(paraIndex!, bubbleCount, bubbleVariant);
      final blockIndex = _blocks.length;
      if (elementIndex == _snapshotTitleElementIndex) {
        _snapshotTitleBlockIndex = blockIndex;
      }
      // The title is block 0 and is not an editable paragraph, so the ordinal
      // used for identity starts at the first body paragraph. The title itself
      // must not take a textId: its ordinal fallback would be -(-1 + 1) = 0,
      // colliding with an upstream idx="0" on the first body paragraph.
      final textId = element is ChapterParagraph && elementIndex > 0
          ? paragraphUnderlineId(
              paraIndex: paraIndex,
              blockIndex: elementIndex - 1,
            )
          : null;
      final underlined =
          textId != null && underlinedParagraphs.contains(textId);
      final explicitUnderlineColor = underlined
          ? paragraphUnderlineColors[textId]
          : null;
      final underlineColor = underlined
          ? explicitUnderlineColor ?? defaultParagraphUnderlineColor
          : null;
      final underlineUsesThemeColor =
          underlined && explicitUnderlineColor == null;
      final block = element is ChapterImage
          ? ReaderChapterLayout._measureImage(
              element,
              index: blockIndex,
              start: _offset,
              legacyStart: legacyStart,
              top: _top,
              spec: spec,
              illustrationScope: illustrationScope,
            )
          : element is ChapterTableBlock
          ? _measureTable(
              element,
              index: blockIndex,
              start: _offset,
              legacyStart: legacyStart,
              top: _top,
              spec: spec,
            )
          : element is ChapterCodeBlock
          ? _measureCode(
              element,
              index: blockIndex,
              start: _offset,
              legacyStart: legacyStart,
              top: _top,
              spec: spec,
            )
          : ReaderChapterLayout._measureBlock(
              text,
              documentText: _ruleContexts[elementIndex]?.text ?? text,
              ruleContextStart: _ruleContexts[elementIndex] == null
                  ? _offset
                  : _ruleContexts[elementIndex]!.start + _generatedTextLength,
              index: blockIndex,
              start: _offset,
              legacyStart: legacyStart,
              top: _top,
              spec: spec,
              paraIndex: paraIndex,
              textId: textId,
              startMs: startMs,
              blkSpans: blkSpans,
              bubbleCount: bubbleCount,
              bubbleVariant: bubbleVariant,
              bubble: bubble,
              underlined: underlined,
              underlineColor: underlineColor,
              underlineUsesThemeColor: underlineUsesThemeColor,
              ruleResolver: _ruleResolver,
            );
      _blocks.add(block);
      // An absent title contributes neither text nor a leading newline.
      _offset += text.length + (block.isTitle && text.isEmpty ? 0 : 1);
      if (block.lines.isNotEmpty) {
        _top += block.height + spec.spacingAfter(block);
      }
      // Paragraph actions count every body element except source images.
      // Generated images affect layout only, never source indices or identities.
      if (elementIndex > 0 && element is! ChapterImage) {
        for (final image
            in inlineImages[_paragraphIndex] ?? const <ChapterImage>[]) {
          final illustration = ReaderChapterLayout._measureImage(
            image,
            index: _blocks.length,
            start: _offset,
            legacyStart: (legacyStart + sourceText.length).clamp(
              0,
              _legacyText.length,
            ),
            top: _top,
            spec: spec,
            heightFraction: inlineImageHeight,
            illustrationScope: illustrationScope,
          );
          _blocks.add(illustration);
          final length = illustration.text.length + 1;
          _offset += length;
          _generatedTextLength += length;
          _top += illustration.height + spec.spacingAfter(illustration);
        }
        _paragraphIndex++;
      }
    }
    if (_elementIndex < _elements.length) return false;
    final pages = ReaderChapterLayout._paginate(_blocks, spec);
    _result = ReaderChapterLayout._(
      spec,
      List.unmodifiable(_blocks),
      List.unmodifiable(pages),
      math.max(0, _offset - 1),
      _top,
      _legacyText.length,
      List.unmodifiable(_sourceBlocks),
      math.max(0, _sourceOffset - 1),
      snapshotTitleBlockIndex: _snapshotTitleBlockIndex,
      bubbleBuilder: bubbleBuilder,
      highlightRuleRevision: highlightRuleRevision,
      characterRuleRevision: characterRuleRevision,
      ruleSnapshot: _ruleResolver.rules,
    );
    return true;
  }
}

List<ReaderRuleMatch> _remapReaderRuleMatches(
  List<ReaderRuleMatch> matches,
  Map<ReaderHighlightRule, ReaderHighlightRule>? ruleRemap,
) {
  if (ruleRemap == null || ruleRemap.isEmpty || matches.isEmpty) return matches;
  return List.unmodifiable([
    for (final match in matches)
      ReaderRuleMatch(
        match.start,
        match.end,
        ruleRemap[match.rule] ?? match.rule,
      ),
  ]);
}

ReaderRuleDecorations _remapReaderRuleDecorations(
  ReaderRuleDecorations decorations,
  Map<ReaderHighlightRule, ReaderHighlightRule>? ruleRemap,
) {
  if (ruleRemap == null ||
      ruleRemap.isEmpty ||
      decorations.decorations.isEmpty) {
    return decorations;
  }
  return ReaderRuleDecorations(
    decorations: List.unmodifiable([
      for (final item in decorations.decorations)
        ReaderRuleBoxDecoration(
          rule: ruleRemap[item.rule] ?? item.rule,
          character: item.character,
          boxes: item.boxes,
        ),
    ]),
    underlineGlyphs: decorations.underlineGlyphs,
    underlineLines: decorations.underlineLines,
    underlineVerticalLines: decorations.underlineVerticalLines,
  );
}

ReaderContentBlock _restyleReaderBlock(
  ReaderContentBlock block,
  ReaderLayoutSpec oldSpec,
  ReaderLayoutSpec next, {
  required Widget Function(
    int paraIndex,
    int count,
    ParagraphBubbleVariant variant,
  )?
  bubbleBuilder,
  Map<ReaderHighlightRule, ReaderHighlightRule>? ruleRemap,
}) {
  if (block.isImage || block.isTable) return block;
  final title = block.isTitle;
  final newDefaultUnderline =
      next.preferences.themePreset.selectionUnderlineColor;
  var underlineColor = block.underlineColor;
  if (block.underlined && block.underlineUsesThemeColor) {
    underlineColor = newDefaultUnderline;
  } else if (block.underlined && underlineColor == null) {
    underlineColor = newDefaultUnderline;
  }
  final underlineUsesThemeColor =
      block.underlined &&
      (block.underlineUsesThemeColor || block.underlineColor == null);
  TextStyle baseStyle = title ? next.titleStyle : next.bodyStyle;
  if (block.isCode) {
    return ReaderContentBlock(
      index: block.index,
      text: block.text,
      start: block.start,
      legacyStart: block.legacyStart,
      top: block.top,
      height: block.height,
      span: TextSpan(text: block.text, style: _codeStyle(next)),
      align: block.align,
      lines: block.lines,
      code: block.code,
      documentText: block.documentText,
      ruleContextStart: block.ruleContextStart,
      paraIndex: block.paraIndex,
      textId: block.textId,
      startMs: block.startMs,
      blkSpans: block.blkSpans,
      underlined: block.underlined,
      underlineColor: block.underlined ? underlineColor : null,
      underlineUsesThemeColor: underlineUsesThemeColor,
    );
  }
  if (!title && block.underlined) {
    baseStyle = baseStyle.copyWith(
      decoration: TextDecoration.underline,
      decorationColor: underlineColor ?? baseStyle.color,
      decorationStyle: TextDecorationStyle.solid,
      decorationThickness: 1.6,
    );
  }
  final ruleMatches = _remapReaderRuleMatches(block.ruleMatches, ruleRemap);
  final ruleDecorations = _remapReaderRuleDecorations(
    block.ruleDecorations,
    ruleRemap,
  );
  TextSpan span;
  var titlePieces = block.titlePieces;
  if (title && block.titlePieces.isNotEmpty) {
    final oldTitleSize = oldSpec.titleStyle.fontSize ?? 1;
    final pieces = <ReaderTitlePiece>[];
    for (final piece in block.titlePieces) {
      final oldSize = piece.span.style?.fontSize ?? oldTitleSize;
      final scale = oldSize / oldTitleSize;
      final style = next.titleStyle.copyWith(
        fontSize: next.titleStyle.fontSize! * scale,
        letterSpacing: (next.titleStyle.letterSpacing ?? 0) * scale,
      );
      final pieceMatches = _remapReaderRuleMatches(
        piece.ruleMatches,
        ruleRemap,
      );
      pieces.add(
        ReaderTitlePiece(
          text: piece.text,
          sourceStart: piece.sourceStart,
          top: piece.top,
          span: buildReaderRuleSpanFromMatches(
            piece.text,
            style,
            next.preferences,
            pieceMatches,
          ),
          ruleDecorations: _remapReaderRuleDecorations(
            piece.ruleDecorations,
            ruleRemap,
          ),
          ruleMatches: pieceMatches,
          gapBefore: piece.gapBefore,
        ),
      );
    }
    titlePieces = List.unmodifiable(pieces);
    span = TextSpan(text: block.text, style: next.titleStyle);
  } else if (title) {
    span = buildReaderRuleSpanFromMatches(
      block.text,
      next.titleStyle,
      next.preferences,
      ruleMatches,
    );
  } else {
    final children = <InlineSpan>[
      WidgetSpan(
        child: SizedBox(
          width: ReaderChapterLayout._indentWidth(next.bodyStyle, next),
          height: 0,
        ),
      ),
      buildReaderRuleSpanFromMatches(
        block.text,
        baseStyle,
        next.preferences,
        ruleMatches,
      ),
      if (bubbleBuilder != null &&
          block.bubbleCount != null &&
          block.paraIndex != null)
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: bubbleBuilder(
            block.paraIndex!,
            block.bubbleCount!,
            block.bubbleVariant ?? ParagraphBubbleVariant.plain,
          ),
        ),
    ];
    span = TextSpan(style: baseStyle, children: children);
  }
  return ReaderContentBlock(
    index: block.index,
    text: block.text,
    start: block.start,
    legacyStart: block.legacyStart,
    top: block.top,
    height: block.height,
    span: span,
    align: block.align,
    lines: block.lines,
    documentText: block.documentText,
    ruleContextStart: block.ruleContextStart,
    titlePieces: titlePieces,
    ruleDecorations: ruleDecorations,
    ruleMatches: ruleMatches,
    illustrationScope: block.illustrationScope,
    paraIndex: block.paraIndex,
    textId: block.textId,
    startMs: block.startMs,
    bubbleCount: block.bubbleCount,
    bubbleVariant: block.bubbleVariant,
    underlined: block.underlined,
    underlineColor: block.underlined ? underlineColor : null,
    underlineUsesThemeColor: underlineUsesThemeColor,
    blkSpans: block.blkSpans,
  );
}

class ReaderChapterLayout {
  final ReaderLayoutSpec spec;
  final List<ReaderContentBlock> blocks;
  final List<ReaderTextPage> pages;
  final int textLength;
  final double contentHeight;
  final int legacyTextLength;
  final List<_SourceBlock> _sourceBlocks;
  final int sourceTextLength;

  /// 布局中保留显示、但 AI 快照已将其作为标题剔除的正文块下标。
  final int? snapshotTitleBlockIndex;

  /// Rule store revisions captured when this layout was measured. Joined
  /// scrolling compares these to refresh preloaded neighbours after rule edits.
  final int highlightRuleRevision;
  final int characterRuleRevision;
  final List<ReaderHighlightRule> _ruleSnapshot;
  final Widget Function(
    int paraIndex,
    int count,
    ParagraphBubbleVariant variant,
  )?
  bubbleBuilder;

  /// The existing source axis includes the synthetic title and media markers.
  /// EPUB must use these coordinates rather than legacy/AI/TTS text offsets.
  List<ReaderSourceProjectionBlock> get projectionSourceBlocks {
    var cursor = 0;
    final result = <ReaderSourceProjectionBlock>[];
    for (final source in _sourceBlocks) {
      while (cursor < blocks.length &&
          blocks[cursor].start < source.displayStart) {
        cursor++;
      }
      if (cursor >= blocks.length ||
          blocks[cursor].start != source.displayStart ||
          blocks[cursor].text.length != source.displayLength) {
        throw StateError('Reader source/display block invariant failed');
      }
      final block = blocks[cursor++];
      result.add(
        ReaderSourceProjectionBlock(
          sourceStart: source.start,
          sourceText: source.text,
          displayStart: source.displayStart,
          displayText: block.text,
          sourceIndex: source.sourceIndex,
          block: block,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  /// Lazy, presentation-only ranges: toggling marks never reflows the text.
  late final Map<int, List<(int, int)>> dialogueRangesByBlock =
      _dialogueRangesByBlock();

  ReaderChapterLayout._(
    this.spec,
    this.blocks,
    this.pages,
    this.textLength,
    this.contentHeight,
    this.legacyTextLength,
    this._sourceBlocks,
    this.sourceTextLength, {
    required this.snapshotTitleBlockIndex,
    this.bubbleBuilder,
    this.highlightRuleRevision = 0,
    this.characterRuleRevision = 0,
    this._ruleSnapshot = const [],
  });

  factory ReaderChapterLayout({
    required String title,
    required ChapterContent content,
    required ReaderLayoutSpec spec,
    TextReplacementResult? replacement,
    ChapterIllustrationScope? illustrationScope,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Set<int> underlinedParagraphs = const {},
    Map<int, Color> paragraphUnderlineColors = const {},
    Color? defaultParagraphUnderlineColor,
    Map<int, List<ChapterImage>> inlineImages = const {},
    double inlineImageHeight = .65,
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
  }) {
    final builder = ReaderChapterLayoutBuilder(
      title: title,
      content: content,
      spec: spec,
      replacement: replacement,
      illustrationScope: illustrationScope,
      paragraphBubbles: paragraphBubbles,
      paragraphBubbleVariants: paragraphBubbleVariants,
      underlinedParagraphs: underlinedParagraphs,
      paragraphUnderlineColors: paragraphUnderlineColors,
      defaultParagraphUnderlineColor: defaultParagraphUnderlineColor,
      inlineImages: inlineImages,
      inlineImageHeight: inlineImageHeight,
      bubbleBuilder: bubbleBuilder,
    );
    builder.measureAll();
    return builder.result!;
  }

  Map<int, List<(int, int)>> _dialogueRangesByBlock() {
    if (blocks.length <= 1) return const {};
    final body = blocks.skip(1);
    final base = blocks[1].start;
    final ranges = readerDialogueRanges(
      body.map((block) => block.text).join('\n'),
    );
    if (ranges.isEmpty) return const {};
    final byBlock = <int, List<(int, int)>>{};
    var first = 0;
    for (final block in body) {
      if (!block.isProse || block.text.isEmpty) continue;
      while (first < ranges.length && ranges[first].$2 + base <= block.start) {
        first++;
      }
      final local = <(int, int)>[];
      for (var index = first; index < ranges.length; index++) {
        final range = ranges[index];
        if (range.$1 + base >= block.end) break;
        local.add((
          math.max(range.$1 + base, block.start) - block.start,
          math.min(range.$2 + base, block.end) - block.start,
        ));
      }
      if (local.isNotEmpty) byBlock[block.index] = List.unmodifiable(local);
    }
    return Map.unmodifiable(byBlock);
  }

  /// Maps a final display offset to the AI canonical paragraph/requestText
  /// offset. The layout includes a synthetic title block and image blocks; the
  /// AI snapshot excludes both, so using sourceOffsetForDisplay directly would
  /// shift a selection by the title length or land on the wrong paragraph.
  ({int paragraph, int offset})? snapshotLocationForDisplayOffset(
    int offset,
    AiChapterSnapshot snapshot, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    final sourceOffset = sourceOffsetForDisplay(offset, bias: bias);
    final index = _floorIndex(
      _sourceBlocks.length,
      (i) => _sourceBlocks[i].start <= sourceOffset,
    );
    final block = _sourceBlocks[index];
    final sourceIndex = block.sourceIndex;
    if (sourceIndex == null) return null;
    final paragraph = snapshot.paragraphBlockIndices.indexOf(sourceIndex);
    if (paragraph < 0) return null;
    final local = (sourceOffset - block.start).clamp(0, block.text.length);
    return (
      paragraph: paragraph,
      offset: snapshot.paragraphStarts[paragraph] + local,
    );
  }

  _SourceBlock _sourceBlockAtDisplayOffset(int offset) =>
      _sourceBlocks[_floorIndex(
        _sourceBlocks.length,
        (i) => _sourceBlocks[i].displayStart <= offset,
      )];

  int sourceOffsetForDisplay(
    int offset, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    final block = _sourceBlockAtDisplayOffset(offset);
    // Generated image placeholders belong to the preceding source paragraph's
    // end, including paragraphs whose display text was removed by a rewrite.
    if (offset > block.displayStart + block.displayLength) return block.end;
    final local = (offset - block.displayStart).clamp(0, block.displayLength);
    return (block.start + (block.map?.toSource(local, bias: bias) ?? local))
        .clamp(0, sourceTextLength);
  }

  int displayOffsetForSource(
    int offset, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    var index = _floorIndex(
      _sourceBlocks.length,
      (i) => _sourceBlocks[i].start <= offset,
    );
    final block = _sourceBlocks[index];
    if (block.displayLength == 0) {
      while (++index < _sourceBlocks.length) {
        final next = _sourceBlocks[index];
        if (next.displayLength > 0) return next.displayStart;
      }
      for (final previous in _sourceBlocks.reversed) {
        if (previous.displayLength > 0) {
          return previous.displayStart + previous.displayLength;
        }
      }
      return 0;
    }
    final local = (offset - block.start).clamp(0, block.text.length);
    return (block.displayStart +
            (block.map?.toDisplay(local, bias: bias) ?? local))
        .clamp(0, textLength);
  }

  /// 把 AI 快照段落下标与段内原文偏移换算成最终显示偏移。
  ///
  /// 本章被 AI 修改或自定义规则改写后，显示文本与原文长度可能不同；
  /// 直接用原文偏移会在查找面板里错位或零命中。返回 null 表示该段不在
  /// 当前布局中，由调用方退回按块起点定位。
  int? displayOffsetForSnapshotParagraph(
    int paragraph,
    int offset,
    List<int> paragraphBlockIndices, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    if (paragraph < 0 || paragraph >= paragraphBlockIndices.length) {
      return null;
    }
    final sourceIndex = paragraphBlockIndices[paragraph];
    for (final source in _sourceBlocks) {
      if (source.sourceIndex != sourceIndex) continue;
      final local = offset.clamp(0, source.text.length);
      return (source.displayStart +
              (source.map?.toDisplay(local, bias: bias) ?? local))
          .clamp(0, textLength);
    }
    return null;
  }

  String sourceTextInRange(int start, int end) {
    final out = StringBuffer();
    for (final block in _sourceBlocks) {
      final from = math.max(start, block.start) - block.start;
      final to = math.min(end, block.end) - block.start;
      if (to > from) {
        out.write(block.text.substring(from, to).replaceAll('\uFFFC', ''));
      }
    }
    return out.toString();
  }

  double get maxScroll => math.max(
    0,
    contentHeight +
        (spec.isVertical ? spec.paddingLeft : spec.paddingTop) +
        (spec.isVertical ? spec.paddingRight : spec.paddingBottom) +
        (spec.isVertical ? spec.viewport.height : spec.footerHeight) +
        32 -
        (spec.isVertical ? spec.viewport.width : spec.viewport.height),
  );

  int pageForOffset(int offset) =>
      _floorIndex(pages.length, (index) => pages[index].start <= offset);

  ReaderChapterLayout withPageStartAt(int offset) {
    if (offset <= 0 || offset >= textLength || pages.isEmpty) return this;
    final block =
        blocks[_floorIndex(
          blocks.length,
          (index) => blocks[index].start <= offset,
        )];
    if (block.lines.isEmpty) return this;
    final line =
        block.lines[_floorIndex(
          block.lines.length,
          (index) => block.start + block.lines[index].start <= offset,
        )];
    final start = block.start + line.start;
    if (pages[pageForOffset(start)].start == start) return this;
    return ReaderChapterLayout._(
      spec,
      blocks,
      List.unmodifiable(_paginate(blocks, spec, pageStart: start)),
      textLength,
      contentHeight,
      legacyTextLength,
      _sourceBlocks,
      sourceTextLength,
      snapshotTitleBlockIndex: snapshotTitleBlockIndex,
      bubbleBuilder: bubbleBuilder,
      highlightRuleRevision: highlightRuleRevision,
      characterRuleRevision: characterRuleRevision,
      ruleSnapshot: _ruleSnapshot,
    );
  }

  /// Reuses all measured geometry when only paint attributes changed.
  ///
  /// Rule backgrounds and underlines keep their precomputed boxes; spans are
  /// rebuilt from the captured rule matches so theme/colour changes take effect
  /// without laying out the chapter again.
  ReaderChapterLayout withVisualSpec(ReaderLayoutSpec next) {
    if (identical(spec, next) || (spec == next && spec.sameVisual(next))) {
      return this;
    }
    if (spec != next) {
      throw StateError('Reader layout geometry cannot be restyled');
    }
    final restyledBlocks = <ReaderContentBlock>[];
    final remap = <ReaderContentBlock, ReaderContentBlock>{};
    for (final block in blocks) {
      final restyled = _restyleReaderBlock(
        block,
        spec,
        next,
        bubbleBuilder: bubbleBuilder,
      );
      restyledBlocks.add(restyled);
      remap[block] = restyled;
    }
    final restyledPages = <ReaderTextPage>[];
    for (final page in pages) {
      restyledPages.add(
        ReaderTextPage(
          List.unmodifiable([
            for (final fragment in page.fragments)
              ReaderPageFragment(
                block: remap[fragment.block]!,
                firstLine: fragment.firstLine,
                lastLine: fragment.lastLine,
                top: fragment.top,
                column: fragment.column,
              ),
          ]),
        ),
      );
    }
    return ReaderChapterLayout._(
      next,
      List.unmodifiable(restyledBlocks),
      List.unmodifiable(restyledPages),
      textLength,
      contentHeight,
      legacyTextLength,
      _sourceBlocks,
      sourceTextLength,
      snapshotTitleBlockIndex: snapshotTitleBlockIndex,
      bubbleBuilder: bubbleBuilder,
      highlightRuleRevision: highlightRuleRevision,
      characterRuleRevision: characterRuleRevision,
      ruleSnapshot: _ruleSnapshot,
    );
  }

  /// Restyles paint-only rule edits when the same text ranges and glyph
  /// metrics are affected. Returns null when matches or layout metrics changed.
  ReaderChapterLayout? withRuleRestyle(ReaderRuleResolver resolver) {
    final nextRules = resolver.rules;
    if (!sameReaderRuleMatchPlan(_ruleSnapshot, nextRules)) return null;
    final remap = <ReaderHighlightRule, ReaderHighlightRule>{
      for (var i = 0; i < _ruleSnapshot.length; i++)
        _ruleSnapshot[i]: nextRules[i],
    };
    final restyledBlocks = <ReaderContentBlock>[];
    final blockRemap = <ReaderContentBlock, ReaderContentBlock>{};
    for (final block in blocks) {
      final restyled = _restyleReaderBlock(
        block,
        spec,
        spec,
        bubbleBuilder: bubbleBuilder,
        ruleRemap: remap,
      );
      restyledBlocks.add(restyled);
      blockRemap[block] = restyled;
    }
    final restyledPages = <ReaderTextPage>[];
    for (final page in pages) {
      restyledPages.add(
        ReaderTextPage(
          List.unmodifiable([
            for (final fragment in page.fragments)
              ReaderPageFragment(
                block: blockRemap[fragment.block]!,
                firstLine: fragment.firstLine,
                lastLine: fragment.lastLine,
                top: fragment.top,
                column: fragment.column,
              ),
          ]),
        ),
      );
    }
    return ReaderChapterLayout._(
      spec,
      List.unmodifiable(restyledBlocks),
      List.unmodifiable(restyledPages),
      textLength,
      contentHeight,
      legacyTextLength,
      _sourceBlocks,
      sourceTextLength,
      snapshotTitleBlockIndex: snapshotTitleBlockIndex,
      bubbleBuilder: bubbleBuilder,
      highlightRuleRevision: resolver.highlightRuleRevision,
      characterRuleRevision: resolver.characterRuleRevision,
      ruleSnapshot: nextRules,
    );
  }

  int offsetFromLegacyText(int offset) {
    if (offset <= 0) return 0;
    final target = offset.clamp(0, legacyTextLength);
    var block = blocks.first;
    for (final candidate in blocks) {
      if (candidate.isImage || candidate.text.isEmpty) continue;
      if (candidate.legacyStart > target) break;
      block = candidate;
    }
    final raw = _sourceBlockAtDisplayOffset(block.start);
    return displayOffsetForSource(
      raw.start + (target - block.legacyStart).clamp(0, raw.text.length),
    );
  }

  int legacyOffsetForText(int offset) {
    if (offset <= 0) return 0;
    final block =
        blocks[_floorIndex(blocks.length, (i) => blocks[i].start <= offset)];
    final raw = _sourceBlockAtDisplayOffset(block.start);
    return (block.legacyStart +
            (block.isImage
                ? 0
                : (sourceOffsetForDisplay(offset) - raw.start).clamp(
                    0,
                    raw.text.length,
                  )))
        .clamp(0, legacyTextLength);
  }

  /// The first visible line is the anchor, even when its top is partly clipped.
  int textOffsetAtScroll(double scroll) {
    final leading = spec.isVertical ? spec.paddingRight : spec.verticalPadding;
    if (scroll <= leading) return 0;
    var index = _floorIndex(
      blocks.length,
      (index) => leading + blocks[index].top <= scroll,
    );
    var block = blocks[index];
    final top = leading + block.top;
    if (scroll >= top + block.height) {
      if (++index >= blocks.length) return textLength;
      block = blocks[index];
      return block.start;
    }
    final line = _floorIndex(
      block.lines.length,
      // Use the same additions as scrollForTextOffset: subtracting a large
      // block top can round an exact line boundary into the preceding line.
      (index) => top + block.lines[index].top <= scroll,
    );
    return block.start + block.lines[line].start;
  }

  /// Positions the line below [leadingInset] when the scroll extent allows it.
  double scrollForTextOffset(int offset, {double leadingInset = 0}) {
    if (offset <= 0) return 0;
    if (offset >= textLength) return maxScroll;
    final block =
        blocks[_floorIndex(
          blocks.length,
          (index) => blocks[index].start <= offset,
        )];
    if (block.lines.isEmpty) {
      final visible = blocks.where(
        (b) => b.lines.isNotEmpty && b.start >= offset,
      );
      return visible.isEmpty
          ? maxScroll
          : ((spec.isVertical ? spec.paddingRight : spec.verticalPadding) +
                    visible.first.top -
                    leadingInset)
                .clamp(0, maxScroll);
    }
    final line =
        block.lines[_floorIndex(
          block.lines.length,
          (index) => block.start + block.lines[index].start <= offset,
        )];
    return ((spec.isVertical ? spec.paddingRight : spec.verticalPadding) +
            block.top +
            line.top -
            leadingInset)
        .clamp(0, maxScroll);
  }

  /// New positions are independent of font, page count and viewport size.
  /// Old records remain readable; pixel ratios are used only for migration.
  ({int textOffset, double scroll}) restore(
    Map<String, dynamic>? saved, {
    required String chapterId,
    required bool startAtEnd,
    required bool paged,
  }) {
    if (startAtEnd) {
      return (
        textOffset: paged ? pages.last.start : textOffsetAtScroll(maxScroll),
        scroll: maxScroll,
      );
    }
    if (saved?['chapterId']?.toString() != chapterId ||
        (saved?['kind'] != null && saved?['kind'] != 'book')) {
      return (textOffset: 0, scroll: 0);
    }
    final rawOffset = saved?['textOffset'];
    if ((saved?['positionVersion'] == 1 || saved?['positionVersion'] == 2) &&
        rawOffset is num &&
        rawOffset.isFinite &&
        rawOffset >= 0 &&
        rawOffset == rawOffset.truncateToDouble()) {
      final offset = saved?['positionVersion'] == 1
          ? offsetFromLegacyText(rawOffset.clamp(0, legacyTextLength).toInt())
          : displayOffsetForSource(
              rawOffset.clamp(0, sourceTextLength).toInt(),
            );
      return (textOffset: offset, scroll: scrollForTextOffset(offset));
    }
    final rawPosition = saved?['position'];
    final rawMax = saved?['maxScroll'];
    var scroll = 0.0;
    if (rawPosition is num && rawPosition.isFinite && rawPosition > 0) {
      scroll = rawMax is num && rawMax.isFinite && rawMax > 0
          ? maxScroll * (rawPosition / rawMax).clamp(0, 1)
          : rawPosition.toDouble().clamp(0, maxScroll);
    }
    return (textOffset: textOffsetAtScroll(scroll), scroll: scroll);
  }

  /// First-line indent width. Shared by [_measureBlock] and [blockPainter] so
  /// hit-testing and glyph boxes wrap exactly like the rendered text.
  static double _indentWidth(TextStyle style, ReaderLayoutSpec spec) {
    if (!spec.firstLineIndent) return 0;
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    return math.min(
      (style.fontSize! + (style.letterSpacing ?? 0)) *
          spec.preferences.paragraphIndentCount,
      math.max(0.0, spec.width / scale - style.fontSize!),
    );
  }

  /// The indent placeholder: one per body block, bottom-aligned with zero
  /// height (the indent only eats width).
  static PlaceholderDimensions _indentPlaceholder(
    TextStyle style,
    ReaderLayoutSpec spec,
  ) {
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    return PlaceholderDimensions(
      size: Size(_indentWidth(style, spec) * scale, 0),
      alignment: PlaceholderAlignment.bottom,
    );
  }

  /// The bubble placeholder sized so the trailing glyph and the bubble never
  /// overlap; null when the block carries no bubble.
  static PlaceholderDimensions? _bubblePlaceholder({
    required TextStyle style,
    required ReaderLayoutSpec spec,
    required ParagraphBubbleVariant? variant,
    required int? count,
  }) {
    if (count == null) return null;
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    final metrics = ReaderBubbleMetrics.forFontSize(
      spec.textScaler.scale(style.fontSize!),
      variant: variant ?? ParagraphBubbleVariant.plain,
    ).forCount(count).configured();
    // The bubble's own left gap is inside the widget, so its placeholder
    // width has to include it. RenderParagraph wraps the WidgetSpan child in
    // an auto-scaling box (the same `scale` the indent placeholder uses), so
    // the measured box must be scaled too or the last line is measured short
    // and the bubble is clipped.
    return PlaceholderDimensions(
      size: Size(
        (metrics.width + ReaderBubbleMetrics.gap) * scale,
        metrics.height * scale,
      ),
      alignment: PlaceholderAlignment.middle,
    );
  }

  /// A laid-out painter matching what [ReaderBlockText] renders, for
  /// selection hit-testing and per-glyph boxes. Placeholders mirror the
  /// measured span exactly (indent, plus the bubble when the block carries
  /// one) — [TextPainter.setPlaceholderDimensions] asserts the counts match.
  /// The caller owns and disposes the painter.
  static TextPainter blockPainter(
    ReaderContentBlock block,
    ReaderLayoutSpec spec,
  ) {
    final title = block.isTitle;
    final style = title ? spec.titleStyle : spec.bodyStyle;
    var placeholders = 0;
    block.span.visitChildren((span) {
      if (span is PlaceholderSpan) placeholders++;
      return true;
    });
    final painter = TextPainter(
      text: block.span,
      textAlign: block.align,
      textDirection: TextDirection.ltr,
      textScaler: spec.textScaler,
      locale: AppLocaleService.instance.effectiveLocale,
    );
    if (!title && block.isProse) {
      painter.setPlaceholderDimensions([
        _indentPlaceholder(style, spec),
        if (placeholders >= 2)
          ?_bubblePlaceholder(
            style: style,
            spec: spec,
            variant: block.bubbleVariant,
            count: block.bubbleCount,
          ),
      ]);
    }
    painter.layout(minWidth: spec.width, maxWidth: spec.width);
    return painter;
  }

  /// Chapter display text inside [start]..[end], assembled block by block.
  /// Image placeholders (`\uFFFC`, one per illustration for offset math only)
  /// are dropped so copied or underlined text is what a reader would quote.
  String textInRange(int start, int end) {
    final buffer = StringBuffer();
    for (final block in blocks) {
      if (block.start >= end) break;
      if (block.end <= start) continue;
      final from = math.max(start, block.start) - block.start;
      final to = math.min(end, block.end) - block.start;
      if (to <= from) continue;
      buffer.write(block.text.substring(from, to).replaceAll('\uFFFC', ''));
    }
    return buffer.toString();
  }

  /// Bounds a selection may move within: the first editable text block's
  /// start through the last one's end (the title and image-only chapters are
  /// excluded — a selection cannot begin on a title).
  (int, int)? get selectableTextRange {
    for (final block in blocks) {
      if (block.isTitle || !block.isProse || block.lines.isEmpty) continue;
      var last = block;
      for (final candidate in blocks.reversed) {
        if (candidate.isTitle ||
            !candidate.isProse ||
            candidate.lines.isEmpty) {
          continue;
        }
        last = candidate;
        break;
      }
      return (block.start, last.end);
    }
    return null;
  }

  /// The text block holding [offset], or null past the last block.
  ReaderContentBlock? blockAtOffset(int offset) {
    for (final block in blocks) {
      if (block.start <= offset && offset < block.end) return block;
    }
    return null;
  }

  /// The text block a selection bound at [offset] anchors its handle to: the
  /// block holding [offset], or — when [offset] sits on the '\n' separator
  /// between two blocks — the next block for a start bound, the previous one
  /// for an end bound.
  ReaderContentBlock? blockForAnchor(int offset, {required bool isStart}) {
    final holding = blockAtOffset(offset);
    if (holding != null) return holding;
    ReaderContentBlock? previous;
    for (final block in blocks) {
      if (block.isTitle || !block.isProse || block.lines.isEmpty) continue;
      if (block.start >= offset) return isStart ? block : previous;
      previous = block;
    }
    return previous;
  }

  static ReaderContentBlock _measureBlock(
    String text, {
    required String documentText,
    required int ruleContextStart,
    required int index,
    required int start,
    required int legacyStart,
    required double top,
    required ReaderLayoutSpec spec,
    int? paraIndex,
    int? textId,
    int? startMs,
    List<ChapterBlkSpan> blkSpans = const [],
    int? bubbleCount,
    ParagraphBubbleVariant? bubbleVariant,
    Widget? bubble,
    bool underlined = false,
    Color? underlineColor,
    bool underlineUsesThemeColor = false,
    ReaderRuleResolver? ruleResolver,
  }) {
    final title = index == 0;
    if (title) {
      return _measureReaderTitle(
        text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        spec: spec,
        documentText: documentText,
        ruleResolver: ruleResolver,
      );
    }
    final style = title ? spec.titleStyle : spec.bodyStyle;
    final decoration = underlined && !title
        ? TextDecoration.underline
        : TextDecoration.none;
    final bodyStyle = style.copyWith(
      decoration: decoration,
      decorationColor: underlineColor ?? style.color,
      decorationStyle: TextDecorationStyle.solid,
      decorationThickness: 1.6,
    );
    final align = title
        ? spec.titleAlign
        : spec.justifyText
        ? TextAlign.justify
        : TextAlign.start;
    final indent = _indentWidth(style, spec);
    // The bubble rides at the very end of the paragraph's text, so it follows
    // the last line and wraps only when that line has no room left. Measuring it
    // as a placeholder keeps paint and measurement in agreement.
    final bubbleSpan = bubble == null || bubbleCount == null
        ? null
        : WidgetSpan(alignment: PlaceholderAlignment.middle, child: bubble);
    final ruleMatches =
        (ruleResolver ?? ReaderRuleResolver(preferences: spec.preferences))
            .matches(
              text,
              title: title,
              sourceStart: start - ruleContextStart,
              documentText: documentText,
            );
    final span = TextSpan(
      style: underlined && !title ? bodyStyle : style,
      children: [
        // RenderParagraph wraps inline children in an auto-scaling box
        // (_AutoScaleInlineWidget) using the surrounding span's font size, so
        // the child stays in unscaled em and still paints at indent * scale.
        // Note: 别把这里改成 indent * scale——会双重缩放。
        // 见 .agents/notes/implemented/bug-fix/2026-09-13-code-review-fixes.md
        if (!title) WidgetSpan(child: SizedBox(width: indent, height: 0)),
        buildReaderRuleSpanFromMatches(
          text,
          underlined ? bodyStyle : style,
          spec.preferences,
          ruleMatches,
        ),
        ?bubbleSpan,
      ],
    );
    if (spec.isVertical && text.isNotEmpty) {
      final graphemes = text.characters;
      final charactersPerColumn = math.max(
        1,
        (spec.pageHeight / spec.verticalCellExtent).floor(),
      );
      final lines = <ReaderTextLine>[];
      var characterOffset = 0;
      var column = 0;
      var inColumn = 0;
      final columnWidth = spec.verticalCellExtent;
      for (final character in graphemes) {
        if (inColumn == charactersPerColumn) {
          column++;
          inColumn = 0;
        }
        if (inColumn == 0) {
          lines.add(
            ReaderTextLine(
              characterOffset,
              characterOffset,
              column * columnWidth,
              (column + 1) * columnWidth,
            ),
          );
        }
        final previous = lines.removeLast();
        characterOffset += character.length;
        lines.add(
          ReaderTextLine(
            previous.start,
            characterOffset,
            previous.top,
            previous.bottom,
          ),
        );
        inColumn++;
      }
      final immutableLines = List<ReaderTextLine>.unmodifiable(lines);
      final ruleDecorations = _buildReaderVerticalRuleDecorations(
        text: text,
        lines: immutableLines,
        matches: ruleMatches,
        preferences: spec.preferences,
        title: false,
        blockHeight: lines.last.bottom,
        paddingTop: spec.paddingTop,
        cell: spec.verticalCellExtent,
      );
      return ReaderContentBlock(
        documentText: documentText,
        ruleContextStart: ruleContextStart,
        index: index,
        text: text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        height: lines.last.bottom,
        span: span,
        align: align,
        lines: immutableLines,
        paraIndex: paraIndex,
        textId: textId,
        startMs: startMs,
        blkSpans: blkSpans,
        bubbleCount: bubbleCount,
        bubbleVariant: bubbleVariant,
        underlined: underlined,
        underlineColor: underlined ? (underlineColor ?? style.color) : null,
        underlineUsesThemeColor: underlined && underlineUsesThemeColor,
        ruleDecorations: ruleDecorations,
        ruleMatches: ruleMatches,
      );
    }
    if (text.isEmpty) {
      return ReaderContentBlock(
        documentText: documentText,
        ruleContextStart: ruleContextStart,
        index: index,
        text: text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        height: 0,
        span: span,
        align: align,
        lines: const [],
        paraIndex: paraIndex,
        textId: textId,
        startMs: startMs,
        blkSpans: blkSpans,
        bubbleCount: bubbleCount,
        bubbleVariant: bubbleVariant,
        underlined: underlined,
        underlineColor: underlined ? (underlineColor ?? style.color) : null,
        underlineUsesThemeColor: underlined && underlineUsesThemeColor,
        ruleMatches: ruleMatches,
      );
    }
    final painter = TextPainter(
      text: span,
      textAlign: align,
      textDirection: TextDirection.ltr,
      textScaler: spec.textScaler,
      locale: AppLocaleService.instance.effectiveLocale,
    );
    try {
      if (!title) {
        painter.setPlaceholderDimensions([
          _indentPlaceholder(style, spec),
          ?_bubblePlaceholder(
            style: style,
            spec: spec,
            variant: bubbleVariant,
            count: bubbleCount,
          ),
        ]);
      }
      painter.layout(minWidth: spec.width, maxWidth: spec.width);
      final ruleDecorations = buildReaderRuleDecorations(
        painter: painter,
        matches: ruleMatches,
        preferences: spec.preferences,
        title: title,
        textLength: text.length,
      );
      final metricsList = painter.computeLineMetrics();
      final starts = <int>[];
      final tops = <double>[];
      // One placeholder per `\uFFFC`: the paragraph indent, then the bubble.
      final leading = title ? 0 : 1;
      final plainText =
          '${title ? '' : '\uFFFC'}$text${bubbleSpan == null ? '' : '\uFFFC'}';
      var cursor = 0;
      for (final line in metricsList) {
        // Hit-testing by y can jump into another line's emoji/RTL glyph box.
        // Walking logical line boundaries keeps offsets ordered in all fonts.
        var range = painter.getLineBoundary(TextPosition(offset: cursor));
        if (range.end <= cursor && cursor < plainText.length) {
          range = painter.getLineBoundary(TextPosition(offset: ++cursor));
        }
        starts.add((range.start - leading).clamp(0, text.length));
        tops.add(tops.isEmpty ? 0 : line.baseline - line.ascent);
        cursor = range.end;
        if (cursor < plainText.length && plainText.codeUnitAt(cursor) == 10) {
          cursor++;
        }
      }
      // Even an empty title has one measurable line in Flutter.
      if (starts.isEmpty) {
        starts.add(0);
        tops.add(0);
      }
      final boundaries = <int>{0};
      var characterOffset = 0;
      for (final character in text.characters) {
        boundaries.add(characterOffset += character.length);
      }
      // Some fallback fonts wrap a multi-codepoint emoji onto several lines.
      // Such a cluster, and any indent-only line, must stay on the same page.
      // A line holding only the bubble also has no cut of its own: it keeps
      // riding with the previous line so the bubble never lands alone.
      final cuts = <int>[0];
      for (var i = 1; i < starts.length; i++) {
        if (starts[i] > starts[cuts.last] &&
            starts[i] < text.length &&
            boundaries.contains(starts[i])) {
          cuts.add(i);
        }
      }
      return ReaderContentBlock(
        documentText: documentText,
        ruleContextStart: ruleContextStart,
        index: index,
        text: text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        height: painter.height,
        span: span,
        align: align,
        lines: List.unmodifiable([
          for (var i = 0; i < cuts.length; i++)
            ReaderTextLine(
              starts[cuts[i]],
              i + 1 < cuts.length ? starts[cuts[i + 1]] : text.length,
              tops[cuts[i]],
              i + 1 < cuts.length ? tops[cuts[i + 1]] : painter.height,
            ),
        ]),
        paraIndex: paraIndex,
        textId: textId,
        startMs: startMs,
        blkSpans: blkSpans,
        bubbleCount: bubbleCount,
        bubbleVariant: bubbleVariant,
        underlined: underlined,
        underlineColor: underlined ? (underlineColor ?? style.color) : null,
        underlineUsesThemeColor: underlined && underlineUsesThemeColor,
        ruleDecorations: ruleDecorations,
        ruleMatches: ruleMatches,
      );
    } finally {
      painter.dispose();
    }
  }

  static ReaderContentBlock _measureImage(
    ChapterImage image, {
    required int index,
    required int start,
    required int legacyStart,
    required double top,
    required ReaderLayoutSpec spec,
    double heightFraction = 1,
    required ChapterIllustrationScope? illustrationScope,
  }) {
    final ratio = image.aspectRatio;
    final usableRatio = ratio != null && ratio.isFinite && ratio > 0
        ? ratio
        : 3 / 4;
    // Reserve the full slot before loading. A decoded image never repaginates
    // the chapter or shifts saved text, and a tall image stays on one page.
    final height = math.min(
      spec.pageHeight * heightFraction,
      spec.width / usableRatio,
    );
    return ReaderContentBlock(
      index: index,
      text: '\uFFFC',
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: height,
      span: const TextSpan(),
      align: TextAlign.center,
      lines: [ReaderTextLine(0, 1, 0, height)],
      illustration: image,
      illustrationScope: illustrationScope,
    );
  }

  static List<ReaderTextPage> _paginate(
    List<ReaderContentBlock> blocks,
    ReaderLayoutSpec spec, {
    int? pageStart,
  }) {
    final pages = <ReaderTextPage>[];
    var fragments = <ReaderPageFragment>[];
    var column = 0;
    var used = 0.0;
    void finishPage() {
      if (fragments.isEmpty) return;
      pages.add(ReaderTextPage(List.unmodifiable(fragments)));
      fragments = [];
      column = 0;
      used = 0;
    }

    for (final block in blocks) {
      if (block.lines.isEmpty) continue;
      if (block.isTable) {
        finishPage();
        fragments.add(
          ReaderPageFragment(block: block, firstLine: 0, lastLine: 0, top: 0),
        );
        finishPage();
        continue;
      }
      for (var i = 0; i < block.lines.length; i++) {
        final line = block.lines[i];
        if (block.start + line.start == pageStart) finishPage();
        if (fragments.isNotEmpty &&
            used + line.height > spec.pageFlowExtent + .001) {
          if (column + 1 < spec.columns) {
            column++;
            used = 0;
          } else {
            finishPage();
          }
        }
        if (fragments.isNotEmpty &&
            identical(fragments.last.block, block) &&
            fragments.last.column == column) {
          final previous = fragments.removeLast();
          fragments.add(
            ReaderPageFragment(
              block: block,
              firstLine: previous.firstLine,
              lastLine: i,
              top: previous.top,
              column: column,
            ),
          );
        } else {
          fragments.add(
            ReaderPageFragment(
              block: block,
              firstLine: i,
              lastLine: i,
              top: spec.isVertical
                  ? spec.pageFlowExtent - used - line.height
                  : used,
              column: column,
            ),
          );
        }
        used += line.height;
      }
      used += spec.spacingAfter(block);
    }
    finishPage();
    return pages;
  }
}

ReaderRuleDecorations _buildReaderVerticalRuleDecorations({
  required String text,
  required List<ReaderTextLine> lines,
  required List<ReaderRuleMatch> matches,
  required ReaderPreferences preferences,
  required bool title,
  required double blockHeight,
  required double paddingTop,
  required double cell,
}) {
  final underline = !title && preferences.style.flag('underline');
  if (matches.isEmpty && !underline) return const ReaderRuleDecorations();
  final glyphs =
      <
        ({
          int start,
          int end,
          double left,
          double width,
          double top,
          double bottom,
        })
      >[];
  for (final column in lines) {
    final left = blockHeight - column.bottom;
    final width = column.height;
    var offset = column.start;
    var index = 0;
    for (final grapheme
        in text.substring(column.start, column.end).characters) {
      final start = offset;
      final end = offset + grapheme.length;
      if (grapheme != '\uFFFC') {
        final top = paddingTop + index * cell;
        glyphs.add((
          start: start,
          end: end,
          left: left,
          width: width,
          top: top,
          bottom: top + cell,
        ));
      }
      offset = end;
      index++;
    }
  }
  List<Rect> boxesFor(int start, int end) {
    final boxes = <Rect>[];
    (double, double)? column;
    var top = 0.0;
    var bottom = 0.0;
    void flush() {
      final active = column;
      if (active == null) return;
      boxes.add(Rect.fromLTRB(active.$1, top, active.$1 + active.$2, bottom));
    }

    for (final glyph in glyphs) {
      if (glyph.start >= end || glyph.end <= start) continue;
      final key = (glyph.left, glyph.width);
      if (column != key) {
        flush();
        column = key;
        top = glyph.top;
        bottom = glyph.bottom;
      } else {
        if (glyph.top < top) top = glyph.top;
        if (glyph.bottom > bottom) bottom = glyph.bottom;
      }
    }
    flush();
    return boxes;
  }

  final decorations = <ReaderRuleBoxDecoration>[];
  for (final match in readerRuleDecorationMatches(matches)) {
    decorations.add(
      ReaderRuleBoxDecoration(
        rule: match.rule,
        character: match.character,
        boxes: List.unmodifiable(boxesFor(match.start, match.end)),
      ),
    );
  }
  var underlineLines = const <ReaderRuleVerticalLine>[];
  if (underline && glyphs.isNotEmpty) {
    final byColumn = <(double, double), ({double top, double bottom})>{};
    for (final glyph in glyphs) {
      final key = (glyph.left, glyph.width);
      final existing = byColumn[key];
      if (existing == null) {
        byColumn[key] = (top: glyph.top, bottom: glyph.bottom);
      } else {
        byColumn[key] = (
          top: math.min(existing.top, glyph.top),
          bottom: math.max(existing.bottom, glyph.bottom),
        );
      }
    }
    underlineLines = List.unmodifiable([
      for (final entry in byColumn.entries)
        (
          left: entry.key.$1,
          width: entry.key.$2,
          top: entry.value.top,
          bottom: entry.value.bottom,
        ),
    ]);
  }
  return ReaderRuleDecorations(
    decorations: List.unmodifiable(decorations),
    underlineVerticalLines: underlineLines,
  );
}

int _floorIndex(int length, bool Function(int) atOrBefore) {
  var low = 0;
  var high = length - 1;
  while (low < high) {
    final middle = (low + high + 1) ~/ 2;
    if (atOrBefore(middle)) {
      low = middle;
    } else {
      high = middle - 1;
    }
  }
  return low;
}

/// Shared by the scroll list and clipped page fragments.
TextStyle _readerVerticalStyleAt(TextSpan span, int offset) {
  var cursor = 0;
  TextStyle find(TextSpan current, TextStyle inherited) {
    final style = current.style?.merge(inherited) ?? inherited;
    final textEnd = cursor + (current.text?.length ?? 0);
    if (offset >= cursor && offset < textEnd) return style;
    cursor = textEnd;
    for (final child in current.children ?? const <InlineSpan>[]) {
      if (child is TextSpan) {
        final result = find(child, style);
        if (result != style) return result;
      } else if (child is PlaceholderSpan) {
        if (offset == cursor) return style;
        cursor++;
      }
    }
    return style;
  }

  return find(span, const TextStyle());
}

class ReaderVerticalBlockText extends StatefulWidget {
  const ReaderVerticalBlockText({
    super.key,
    required this.block,
    required this.spec,
    this.semanticLabel,
  });

  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  final String? semanticLabel;

  @override
  State<ReaderVerticalBlockText> createState() =>
      _ReaderVerticalBlockTextState();
}

class _ReaderVerticalGlyphRecord {
  const _ReaderVerticalGlyphRecord({
    required this.grapheme,
    required this.style,
    required this.center,
    required this.sideways,
  });

  final String grapheme;
  final TextStyle style;
  final Offset center;
  final bool sideways;
}

bool _isVerticalSidewaysGrapheme(String grapheme) {
  if (grapheme.isEmpty) return false;
  for (final unit in grapheme.codeUnits) {
    final ascii =
        (unit >= 48 && unit <= 57) ||
        (unit >= 65 && unit <= 90) ||
        (unit >= 97 && unit <= 122);
    if (!ascii) return false;
  }
  return true;
}

class _ReaderVerticalBlockTextState extends State<ReaderVerticalBlockText> {
  final Map<(String, TextStyle), TextPainter> _painters = {};
  List<_ReaderVerticalGlyphRecord> _glyphs = const [];

  @override
  void initState() {
    super.initState();
    _prepareGlyphs();
  }

  void _prepareGlyphs() {
    final block = widget.block;
    final spec = widget.spec;
    final cell = block.isTitle
        ? math.max(
            1.0,
            spec.textScaler.scale(spec.titleStyle.fontSize ?? 22) *
                (spec.titleStyle.height ?? 1),
          )
        : spec.verticalCellExtent;
    final leading = block.isTitle ? 0 : 1;
    final glyphs = <_ReaderVerticalGlyphRecord>[];
    for (final column in block.lines) {
      final left = block.height - column.bottom;
      var offset = column.start;
      var index = 0;
      for (final grapheme
          in block.text.substring(column.start, column.end).characters) {
        if (grapheme != '\uFFFC') {
          final style = _readerVerticalStyleAt(block.span, offset + leading);
          final top = spec.paddingTop + index * cell;
          final center = Offset(left + column.height / 2, top + cell / 2);
          glyphs.add(
            _ReaderVerticalGlyphRecord(
              grapheme: grapheme,
              style: style,
              center: center,
              sideways: _isVerticalSidewaysGrapheme(grapheme),
            ),
          );
        }
        offset += grapheme.length;
        index++;
      }
    }
    _glyphs = List.unmodifiable(glyphs);
  }

  @override
  void didUpdateWidget(covariant ReaderVerticalBlockText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.block, widget.block) ||
        oldWidget.spec.differsForRender(widget.spec)) {
      for (final painter in _painters.values) {
        painter.dispose();
      }
      _painters.clear();
      _prepareGlyphs();
    }
  }

  @override
  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final block = widget.block;
    final spec = widget.spec;
    return Semantics(
      label: widget.semanticLabel ?? block.text,
      excludeSemantics: true,
      child: CustomPaint(
        key: ValueKey(
          block.isTitle
              ? 'reader-vertical-title'
              : 'reader-vertical-paragraph-${block.index - 1}',
        ),
        size: Size(block.height, spec.viewport.height),
        painter: _ReaderVerticalGlyphPainter(
          block: block,
          spec: spec,
          painters: _painters,
          glyphs: _glyphs,
        ),
      ),
    );
  }
}

class _ReaderVerticalGlyphPainter extends CustomPainter {
  const _ReaderVerticalGlyphPainter({
    required this.block,
    required this.spec,
    required this.painters,
    required this.glyphs,
  });

  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  final Map<(String, TextStyle), TextPainter> painters;
  final List<_ReaderVerticalGlyphRecord> glyphs;

  TextPainter _painterFor(_ReaderVerticalGlyphRecord glyph) {
    final key = (glyph.grapheme, glyph.style);
    return painters.putIfAbsent(key, () {
      final painter = TextPainter(
        text: TextSpan(text: glyph.grapheme, style: glyph.style),
        textDirection: TextDirection.ltr,
        textScaler: spec.textScaler,
        locale: AppLocaleService.instance.effectiveLocale,
        maxLines: 1,
      )..layout();
      return painter;
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (block.ruleDecorations.isNotEmpty) {
      paintReaderVerticalRuleDecorations(
        canvas,
        block.ruleDecorations,
        spec.preferences,
        fullHeight: spec.viewport.height,
      );
    }
    for (final glyph in glyphs) {
      final painter = _painterFor(glyph);
      canvas.save();
      canvas.translate(glyph.center.dx, glyph.center.dy);
      if (glyph.sideways) canvas.rotate(-math.pi / 2);
      painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ReaderVerticalGlyphPainter oldDelegate) =>
      !identical(oldDelegate.block, block) ||
      !identical(oldDelegate.glyphs, glyphs) ||
      oldDelegate.spec.differsForRender(spec);
}

class ReaderBlockContent extends StatelessWidget {
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  final ReaderImageProviderFactory? imageProviderFactory;

  /// Long-press target for a text paragraph (复制 / 从本段听 / 划线). The offset is
  /// the touch point in global coordinates, which the floating action bar
  /// anchors itself to.
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;

  /// 官方的不抬手拖动: while the finger stays down after a long press these
  /// deliver its moves and release, so the selection reshapes without ever
  /// grabbing a handle. Global coordinates.
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;

  /// Selection plumbing. Null = no selection support (marks layer skipped).
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;

  /// The sentence being narrated, in chapter display-text coordinates.
  final (int, int)? narrationRange;

  const ReaderBlockContent({
    super.key,
    required this.block,
    required this.spec,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.narrationRange,
  });

  @override
  Widget build(BuildContext context) {
    if (spec.isVertical && block.isProse) {
      return ReaderVerticalBlockText(block: block, spec: spec);
    }
    if (block.table case final table?) {
      return _ReaderTable(
        table: table,
        spec: spec,
        selection: selection == null
            ? null
            : blockSelectionRange(block, selection!.start, selection!.end),
        highlightColor: selectionScope?.washColor ?? spec.blockBorder,
      );
    }
    final image = block.illustration;
    if (image != null) {
      final scope = block.illustrationScope;
      if (scope != null && imageProviderFactory == null) {
        return ReaderDownloadedIllustration(
          key: ValueKey('reader-illustration-${block.index}'),
          image: image,
          scope: scope,
        );
      }
      return ReaderIllustration(
        key: ValueKey('reader-illustration-${block.index}'),
        image: image,
        providerFactory: imageProviderFactory,
      );
    }
    Widget text = ReaderBlockText(
      block: block,
      spec: spec,
      selection: selection,
      highlightColor: selectionScope?.washColor,
    );
    if (block.isCode) return text;
    // Marks live in the block's own coordinate space, so they scroll with the
    // text; the title never takes part in a selection.
    if (selectionScope != null && !block.isTitle && block.lines.isNotEmpty) {
      text = ReaderBlockMarkLayer(
        key: ValueKey('reader-block-marks-${block.index}'),
        block: block,
        spec: spec,
        scope: selectionScope!,
        selection: selection,
        rangeUnderlines: rangeUnderlines,
        narrationRange: narrationRange,
        child: text,
      );
    }
    if (block.isTitle || onParagraphLongPress == null) return text;
    return GestureDetector(
      key: ValueKey('reader-paragraph-press-${block.index - 1}'),
      behavior: HitTestBehavior.translucent,
      onLongPressStart: (details) =>
          onParagraphLongPress!(block, details.globalPosition),
      onLongPressMoveUpdate: onParagraphLongPressMoveUpdate == null
          ? null
          : (details) =>
                onParagraphLongPressMoveUpdate!(details.globalPosition),
      onLongPressEnd: onParagraphLongPressEnd == null
          ? null
          : (details) => onParagraphLongPressEnd!(details.globalPosition),
      child: text,
    );
  }
}

class ReaderBlockText extends StatelessWidget {
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  final ReaderTextSelection? selection;
  final Color? highlightColor;

  const ReaderBlockText({
    super.key,
    required this.block,
    required this.spec,
    this.selection,
    this.highlightColor,
  });

  @override
  Widget build(BuildContext context) {
    if (spec.isVertical && block.isProse) {
      return ReaderVerticalBlockText(block: block, spec: spec);
    }
    if (block.isCode) {
      final range = selection == null
          ? null
          : blockSelectionRange(block, selection!.start, selection!.end);
      final span = range == null
          ? block.span
          : TextSpan(
              style: block.span.style,
              children: [
                TextSpan(text: block.text.substring(0, range.$1)),
                TextSpan(
                  text: block.text.substring(range.$1, range.$2),
                  style: TextStyle(
                    backgroundColor: highlightColor ?? spec.blockBorder,
                  ),
                ),
                TextSpan(text: block.text.substring(range.$2)),
              ],
            );
      return ColoredBox(
        key: ValueKey('reader-code-${block.index}'),
        color: spec.blockBackground,
        child: Text.rich(
          span,
          textAlign: TextAlign.start,
          textScaler: spec.textScaler,
          textDirection: TextDirection.ltr,
          locale: AppLocaleService.instance.effectiveLocale,
          softWrap: true,
        ),
      );
    }
    final key = block.isTitle
        ? const ValueKey('reader-chapter-title')
        : ValueKey('reader-paragraph-${block.index - 1}');
    if (block.isTitle) {
      if (block.lines.isEmpty) return const SizedBox.shrink();
      final content = Stack(
        children: [
          for (final piece in block.titlePieces)
            Positioned(
              left: 0,
              top: piece.top,
              width: spec.width,
              child: Text.rich(
                piece.span,
                style: spec.titleStyle.copyWith(inherit: false),
                textAlign: spec.titleAlign,
                textDirection: TextDirection.ltr,
                textScaler: spec.textScaler,
                locale: AppLocaleService.instance.effectiveLocale,
              ),
            ),
        ],
      );
      final hasDecorations = block.titlePieces.any(
        (piece) => piece.ruleDecorations.isNotEmpty,
      );
      return Semantics(
        label: block.text,
        header: true,
        excludeSemantics: true,
        child: SizedBox(
          key: key,
          width: spec.width,
          height: block.height,
          child: hasDecorations
              ? CustomPaint(
                  painter: _ReaderTitleDecorationPainter(block, spec),
                  child: content,
                )
              : content,
        ),
      );
    }
    final text = Text.rich(
      block.span,
      key: key,
      style: block.span.style,
      textAlign: block.align,
      textScaler: spec.textScaler,
      textDirection: TextDirection.ltr,
      locale: AppLocaleService.instance.effectiveLocale,
      semanticsLabel: block.text,
    );
    if (block.ruleDecorations.isEmpty) return text;
    return CustomPaint(painter: _ReaderRulePainter(block, spec), child: text);
  }
}

class _ReaderRulePainter extends CustomPainter {
  const _ReaderRulePainter(this.block, this.spec);
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  @override
  void paint(Canvas canvas, Size size) {
    paintReaderRuleDecorationLayout(
      canvas,
      block.ruleDecorations,
      spec.preferences,
      fullWidth: spec.width,
    );
  }

  @override
  bool shouldRepaint(_ReaderRulePainter oldDelegate) =>
      oldDelegate.block != block || oldDelegate.spec.differsForRender(spec);
}
