import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../services/reader_highlight_rules.dart';
import '../../services/reader_characters.dart';
import '../../services/reader_preferences.dart';
import 'reader_theme.dart';

class ReaderRuleMatch {
  const ReaderRuleMatch(this.start, this.end, this.rule);
  final int start;
  final int end;
  final ReaderHighlightRule rule;
  bool get character => rule.config.text('_characterMode').isNotEmpty;
}

List<ReaderRuleMatch> _decorationMatches(List<ReaderRuleMatch> matches) {
  final rules = matches.where((match) => !match.character).toList();
  final edges = <int>{};
  for (final match in rules) {
    edges.addAll([match.start, match.end]);
  }
  final sorted = edges.toList()..sort();
  final result = <ReaderRuleMatch>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final start = sorted[i];
    final end = sorted[i + 1];
    final active = rules
        .where((match) => match.start <= start && match.end >= end)
        .lastOrNull;
    if (active == null) continue;
    if (result.isNotEmpty &&
        identical(result.last.rule, active.rule) &&
        result.last.end == start) {
      final previous = result.removeLast();
      result.add(ReaderRuleMatch(previous.start, end, active.rule));
    } else {
      result.add(ReaderRuleMatch(start, end, active.rule));
    }
  }
  return [...result, ...matches.where((match) => match.character)];
}

/// Same precedence and coalescing as the decoration renderer, shared with the
/// vertical layout geometry builder.
List<ReaderRuleMatch> readerRuleDecorationMatches(
  List<ReaderRuleMatch> matches,
) => _decorationMatches(matches);

/// Captures one rule snapshot per chapter layout and reuses cross-paragraph
/// matches across every paragraph of the same paragraph group.
class ReaderRuleResolver {
  ReaderRuleResolver({
    required ReaderPreferences preferences,
    List<ReaderHighlightRule>? rules,
  }) : highlightRuleRevision = ReaderHighlightRuleStore.instance.revision,
       characterRuleRevision = ReaderCharacterStore.instance.revision,
       rules = List.unmodifiable(
         rules ??
             [
               ...ReaderHighlightRuleStore.instance.effective(
                 preferences.style,
               ),
               ...ReaderCharacterStore.instance.generatedRules(),
             ],
       );

  final List<ReaderHighlightRule> rules;
  final int highlightRuleRevision;
  final int characterRuleRevision;
  final Map<(ReaderHighlightRule, String), List<RegExpMatch>> _crossMatches =
      {};

  List<RegExpMatch> _crossMatchesFor(ReaderHighlightRule rule, String source) =>
      _crossMatches.putIfAbsent(
        (rule, source),
        () =>
            List<RegExpMatch>.unmodifiable(rule.expression.allMatches(source)),
      );

  List<ReaderRuleMatch> matches(
    String text, {
    required bool title,
    required int sourceStart,
    String? documentText,
  }) {
    if (text.isEmpty) return const [];
    final matches = <ReaderRuleMatch>[];
    for (final rule in rules) {
      if (!rule.appliesTo(title)) continue;
      final across =
          rule.config.flag('matchAcrossParagraphs') && documentText != null;
      if (!across) {
        for (final match in rule.expression.allMatches(text)) {
          if (match.end > match.start) {
            matches.add(ReaderRuleMatch(match.start, match.end, rule));
          }
        }
        continue;
      }
      final all = _crossMatchesFor(rule, documentText);
      final endOffset = sourceStart + text.length;
      // Matches are non-overlapping and ordered: skip every match that ends
      // before this block, then stop at the first match starting past it.
      var low = 0;
      var high = all.length;
      while (low < high) {
        final middle = (low + high) >> 1;
        if (all[middle].end <= sourceStart) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      for (var i = low; i < all.length && all[i].start < endOffset; i++) {
        final match = all[i];
        final from = math.max(0, match.start - sourceStart);
        final to = math.min(text.length, match.end - sourceStart);
        if (to > from) matches.add(ReaderRuleMatch(from, to, rule));
      }
    }
    return matches;
  }
}

/// Whether two rule snapshots match the same text with the same glyph metrics.
///
/// Paint-only edits (colours, backgrounds, underlines) keep this signature so
/// an existing measured layout can be restyled in place. Any change to which
/// text matches, precedence or font metrics requires laying text out again.
bool sameReaderRuleMatchPlan(
  List<ReaderHighlightRule> first,
  List<ReaderHighlightRule> second,
) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    final a = first[i];
    final b = second[i];
    if (a.pattern != b.pattern ||
        a.appliesTo(true) != b.appliesTo(true) ||
        a.appliesTo(false) != b.appliesTo(false) ||
        a.config.flag('matchAcrossParagraphs') !=
            b.config.flag('matchAcrossParagraphs') ||
        a.config.integer('fontWeight', 400) !=
            b.config.integer('fontWeight', 400) ||
        a.config.flag('isItalic') != b.config.flag('isItalic') ||
        a.config.text('fontPath') != b.config.text('fontPath') ||
        a.config.text('_characterMode') != b.config.text('_characterMode')) {
      return false;
    }
  }
  return true;
}

/// Used for both pagination measurement and the visible paragraph's span.
TextSpan buildReaderRuleSpan(
  String text,
  TextStyle style,
  ReaderPreferences preferences, {
  required bool title,
  required int sourceStart,
  String? documentText,
  ReaderRuleResolver? resolver,
}) {
  final matches = (resolver ?? ReaderRuleResolver(preferences: preferences))
      .matches(
        text,
        title: title,
        sourceStart: sourceStart,
        documentText: documentText,
      );
  return buildReaderRuleSpanFromMatches(text, style, preferences, matches);
}

TextSpan buildReaderRuleSpanFromMatches(
  String text,
  TextStyle style,
  ReaderPreferences preferences,
  List<ReaderRuleMatch> matches,
) {
  if (matches.isEmpty) return TextSpan(text: text, style: style);
  final edges = <int>{0, text.length};
  for (final match in matches) {
    edges.add(match.start);
    edges.add(match.end);
  }
  final sorted = edges.toList()..sort();
  final spans = <TextSpan>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final from = sorted[i];
    final to = sorted[i + 1];
    final active = matches
        .where((match) => match.start <= from && match.end >= to)
        .toList();
    final global = active.where((match) => !match.character).lastOrNull;
    var effective = global == null
        ? style
        : _ruleTextStyle(style, global.rule, preferences);
    for (final match in active.where((match) => match.character)) {
      final rule = match.rule;
      if (rule.config.text('_characterMode') != 'bold') continue;
      effective = _ruleTextStyle(effective, rule, preferences, character: true);
    }
    spans.add(TextSpan(text: text.substring(from, to), style: effective));
  }
  return TextSpan(style: style, children: spans);
}

TextStyle _ruleTextStyle(
  TextStyle style,
  ReaderHighlightRule rule,
  ReaderPreferences preferences, {
  bool character = false,
}) {
  final color = rule.color('textColor', preferences.themePreset.isDark);
  return style.copyWith(
    color: color == null ? null : Color(color),
    fontFamily: ReaderHighlightRuleStore.instance.fontFamily(
      rule.config.text('fontPath'),
    ),
    fontWeight:
        FontWeight.values[(rule.config.integer('fontWeight', 400) / 100)
                .round()
                .clamp(1, 9) -
            1],
    fontStyle:
        rule.config.flag('isItalic') ||
            (character && style.fontStyle == FontStyle.italic)
        ? FontStyle.italic
        : FontStyle.normal,
  );
}

/// Resolves the same matches and precedence as the Canvas renderer. Offsets
/// remain local to [text]; the EPUB owner maps them to its canonical axis.
/// Asset resolution accepts a local file path, never a Flutter font family.
List<Map<String, dynamic>> resolveReaderRuleDecorations(
  String text,
  ReaderPreferences preferences, {
  required bool title,
  required int sourceStart,
  String? documentText,
  String Function(String localPath)? assetUrlResolver,
  double scale = 1,
}) {
  if (text.isEmpty) return const [];
  final config = preferences.style;
  final night = preferences.themePreset.isDark;
  final result = <Map<String, dynamic>>[];
  if (!title && config.flag('underline')) {
    final raw = night
        ? config.values['underlineColorNight'] ?? '#ADADAD'
        : config.values['underlineColor'] ?? '#3E3D3B';
    result.add(
      Map.unmodifiable({
        'start': 0,
        'end': text.length,
        'type': 'readerUnderline',
        'underline': true,
        'underlineMode': 1,
        'color': _readerRuleCssColor(
          readerRuleColor(raw, preferences.effectiveTextColor).toARGB32(),
        ),
        'width': config.number('underlineHeight', 1).clamp(1, 20),
        'offset': config.number('underlinePadding', 10).clamp(0, 20) - 10,
        'fullWidth': config.flag('underlineExtend'),
        'dashed':
            config.flag('dottedLine') &&
            preferences.themePreset != ReaderThemePreset.eink,
        'dash': config.number('dottedBase', 6).clamp(1, 20),
        'gap': config.number('dottedRatio', 6).clamp(1, 20),
        'fontSize': preferences.fontSize * scale,
        'lineHeight': preferences.lineHeight,
        'baseline': 'font-descent',
        'subtractRuleUnderlines': true,
      }),
    );
  }
  final matches = ReaderRuleResolver(preferences: preferences).matches(
    text,
    title: title,
    sourceStart: sourceStart,
    documentText: documentText,
  );
  for (final match in _decorationMatches(matches)) {
    final rule = match.rule;
    final background = rule.color('bgColor', night);
    final imagePath = rule.config.text('bgImage');
    final image = ReaderHighlightRuleStore.instance.image(imagePath);
    var mode = rule.config.integer('underlineMode');
    final width = rule.config
        .number('underlineWidth', 1)
        .clamp(.1, 10)
        .toDouble();
    final svgPath = rule.config.text('underlineSvgPath');
    if (mode == 5 &&
        ReaderHighlightRuleStore.instance.svgPicture(svgPath, width: width) ==
            null) {
      mode = 1;
    }
    if (background == null && image == null && mode == 0) continue;
    String? imageUrl;
    if (image != null) {
      imageUrl = assetUrlResolver?.call(imagePath);
      if (imageUrl == null || imageUrl.isEmpty) {
        throw StateError('规则背景图片缺少原书资源地址');
      }
    }
    result.add(
      Map.unmodifiable({
        'start': match.start,
        'end': match.end,
        'type': 'ruleDecoration',
        'ruleId': rule.id,
        'character': match.character,
        if (background != null)
          'backgroundColor': _readerRuleCssColor(background),
        if (imageUrl != null && image != null) ...{
          'backgroundImage': imageUrl,
          'imageWidth': image.width,
          'imageHeight': image.height,
          'imageFit': rule.config.integer('bgImageFit'),
          'imageScale': rule.config.number('bgImageScale', 1).clamp(.1, 5),
          'ninePatch': Map.unmodifiable({
            for (final edge in ['Left', 'Right', 'Top', 'Bottom'])
              edge.toLowerCase(): rule.config
                  .number('np$edge', .1)
                  .clamp(0, .49),
          }),
        },
        'underlineMode': mode,
        'color': _readerRuleCssColor(
          rule.color('underlineColor', night) ??
              rule.color('textColor', night) ??
              preferences.effectiveTextColor.toARGB32(),
        ),
        'width': width,
        'offset': rule.config.number('underlineOffset', 2).clamp(0, 20),
        'dashed': mode == 2,
        'dash': 8,
        'gap': 5,
        'doubleGap': 3,
        'waveAmplitude': 3,
        'waveStep': 6,
        if (mode == 5) 'svgPath': svgPath,
        'blocksFullLine': mode != 0,
      }),
    );
  }
  return List.unmodifiable(result);
}

String _readerRuleCssColor(int color) {
  final argb = (color & 0xffffffff).toRadixString(16).padLeft(8, '0');
  return '#${argb.substring(2)}${argb.substring(0, 2)}';
}

@immutable
class ReaderRuleBoxDecoration {
  const ReaderRuleBoxDecoration({
    required this.rule,
    required this.character,
    required this.boxes,
  });

  final ReaderHighlightRule rule;
  final bool character;
  final List<Rect> boxes;
}

typedef ReaderRuleLineMetric = ({
  double baseline,
  double ascent,
  double descent,
});

/// A vertical column's underline span in block-local coordinates.
typedef ReaderRuleVerticalLine = ({
  double left,
  double width,
  double top,
  double bottom,
});

/// Geometry resolved once against the laid-out painter during measurement,
/// so painting only executes canvas commands.
@immutable
class ReaderRuleDecorations {
  const ReaderRuleDecorations({
    this.decorations = const [],
    this.underlineGlyphs = const [],
    this.underlineLines = const [],
    this.underlineVerticalLines = const [],
  });

  final List<ReaderRuleBoxDecoration> decorations;
  final List<Rect> underlineGlyphs;
  final List<ReaderRuleLineMetric> underlineLines;
  final List<ReaderRuleVerticalLine> underlineVerticalLines;

  bool get isEmpty =>
      decorations.isEmpty &&
      underlineGlyphs.isEmpty &&
      underlineLines.isEmpty &&
      underlineVerticalLines.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

ReaderRuleDecorations buildReaderRuleDecorations({
  required TextPainter painter,
  required List<ReaderRuleMatch> matches,
  required ReaderPreferences preferences,
  required bool title,
  required int textLength,
}) {
  final underline = !title && preferences.style.flag('underline');
  if (matches.isEmpty && !underline) return const ReaderRuleDecorations();
  final leading = title ? 0 : 1;
  final decorations = <ReaderRuleBoxDecoration>[];
  for (final match in _decorationMatches(matches)) {
    final boxes = painter
        .getBoxesForSelection(
          TextSelection(
            baseOffset: match.start + leading,
            extentOffset: match.end + leading,
          ),
          boxHeightStyle: ui.BoxHeightStyle.tight,
        )
        .map((box) => box.toRect())
        .toList(growable: false);
    decorations.add(
      ReaderRuleBoxDecoration(
        rule: match.rule,
        character: match.character,
        boxes: List.unmodifiable(boxes),
      ),
    );
  }
  var glyphs = const <Rect>[];
  var lines = const <ReaderRuleLineMetric>[];
  if (underline) {
    glyphs = List.unmodifiable(
      painter
          .getBoxesForSelection(
            TextSelection(
              baseOffset: leading,
              extentOffset: textLength + leading,
            ),
            boxHeightStyle: ui.BoxHeightStyle.tight,
          )
          .map((box) => box.toRect()),
    );
    lines = List.unmodifiable(
      painter.computeLineMetrics().map(
        (metric) => (
          baseline: metric.baseline,
          ascent: metric.ascent,
          descent: metric.descent,
        ),
      ),
    );
  }
  return ReaderRuleDecorations(
    decorations: List.unmodifiable(decorations),
    underlineGlyphs: glyphs,
    underlineLines: lines,
  );
}

/// Decorations are painted beneath glyphs, without inserting placeholders or
/// changing source offsets used by selection, narration and chapter anchors.
void paintReaderRuleDecorations(
  Canvas canvas,
  TextPainter painter,
  ReaderPreferences preferences, {
  required String text,
  required bool title,
  required int sourceStart,
  String? documentText,
  Offset offset = Offset.zero,
  double? fullWidth,
}) {
  final matches = ReaderRuleResolver(preferences: preferences).matches(
    text,
    title: title,
    sourceStart: sourceStart,
    documentText: documentText,
  );
  final decorations = buildReaderRuleDecorations(
    painter: painter,
    matches: matches,
    preferences: preferences,
    title: title,
    textLength: text.length,
  );
  paintReaderRuleDecorationLayout(
    canvas,
    decorations,
    preferences,
    offset: offset,
    fullWidth: fullWidth ?? painter.width,
  );
}

void paintReaderRuleDecorationLayout(
  Canvas canvas,
  ReaderRuleDecorations decorations,
  ReaderPreferences preferences, {
  Offset offset = Offset.zero,
  double? fullWidth,
}) {
  if (decorations.isEmpty) return;
  final config = preferences.style;
  canvas.save();
  canvas.translate(offset.dx, offset.dy);
  if (decorations.underlineGlyphs.isNotEmpty && config.flag('underline')) {
    final raw = preferences.themePreset.isDark
        ? config.values['underlineColorNight'] ?? '#ADADAD'
        : config.values['underlineColor'] ?? '#3E3D3B';
    final paint = Paint()
      ..color = readerRuleColor(raw, preferences.effectiveTextColor)
      ..strokeWidth = config.number('underlineHeight', 1).clamp(1, 20);
    final textBoxes = decorations.underlineGlyphs;
    bool inLine(Rect rect, ReaderRuleLineMetric line) =>
        rect.center.dy >= line.baseline - line.ascent &&
        rect.center.dy <= line.baseline + line.descent;
    for (final line in decorations.underlineLines) {
      final glyphs = textBoxes.where((rect) => inLine(rect, line)).toList();
      if (glyphs.isEmpty) continue;
      final x = config.flag('underlineExtend')
          ? 0.0
          : glyphs.map((rect) => rect.left).reduce(math.min);
      final end = config.flag('underlineExtend')
          ? (fullWidth ?? 0.0)
          : glyphs.map((rect) => rect.right).reduce(math.max);
      final y =
          line.baseline +
          line.descent +
          config.number('underlinePadding', 10).clamp(0, 20) -
          10;
      final blocked =
          decorations.decorations
              .where((item) => item.rule.config.integer('underlineMode') != 0)
              .expand((item) => item.boxes)
              .where((rect) => inLine(rect, line))
              .toList()
            ..sort((a, b) => a.left.compareTo(b.left));
      void draw(double start, double stop) {
        if (stop <= start) return;
        _paintLine(
          canvas,
          Rect.fromLTRB(start, y, stop, y),
          paint,
          dashed:
              config.flag('dottedLine') &&
              preferences.themePreset != ReaderThemePreset.eink,
          dash: config.number('dottedBase', 6).clamp(1, 20),
          gap: config.number('dottedRatio', 6).clamp(1, 20),
        );
      }

      var cursor = x;
      for (final rect in blocked) {
        final left = rect.left.clamp(x, end);
        final right = rect.right.clamp(x, end);
        if (right <= cursor) continue;
        draw(cursor, left);
        cursor = math.max(cursor, right);
      }
      draw(cursor, end);
    }
  }
  final night = preferences.themePreset.isDark;
  for (final item in decorations.decorations) {
    final rule = item.rule;
    for (final rect in item.boxes) {
      if (rect.isEmpty) continue;
      final background = rule.color('bgColor', night);
      if (background != null) {
        canvas.drawRect(rect, Paint()..color = Color(background));
      }
      final image = ReaderHighlightRuleStore.instance.image(
        rule.config.text('bgImage'),
      );
      if (image != null) _paintImage(canvas, rect, image, rule);
      final mode = rule.config.integer('underlineMode');
      if (mode == 0) continue;
      final color =
          rule.color('underlineColor', night) ??
          rule.color('textColor', night) ??
          preferences.effectiveTextColor.toARGB32();
      final paint = Paint()
        ..color = Color(color)
        ..strokeWidth = rule.config.number('underlineWidth', 1).clamp(.1, 10)
        ..style = PaintingStyle.stroke;
      final y =
          rect.bottom + rule.config.number('underlineOffset', 2).clamp(0, 20);
      final line = Rect.fromLTRB(rect.left, y, rect.right, y);
      if (mode == 5) {
        final picture = ReaderHighlightRuleStore.instance.svgPicture(
          rule.config.text('underlineSvgPath'),
          width: paint.strokeWidth,
        );
        if (picture != null) {
          canvas.saveLayer(
            Rect.fromLTWH(rect.left, y - 50, rect.width, 100),
            Paint()
              ..colorFilter = ColorFilter.mode(paint.color, BlendMode.srcIn),
          );
          canvas.translate(rect.left, y - 50);
          canvas.scale(rect.width / 100, 1);
          canvas.drawPicture(picture.picture);
          canvas.restore();
          continue;
        }
      }
      if (mode == 3) {
        final path = Path()..moveTo(line.left, y);
        var upward = true;
        for (var x = line.left; x < line.right; x += 6) {
          final next = math.min(x + 6, line.right);
          path.quadraticBezierTo(
            (x + next) / 2,
            y + (upward ? -3 : 3),
            next,
            y,
          );
          upward = !upward;
        }
        canvas.drawPath(path, paint);
      } else {
        _paintLine(canvas, line, paint, dashed: mode == 2, dash: 8, gap: 5);
        if (mode == 4) {
          _paintLine(canvas, line.translate(0, 3), paint);
        }
      }
    }
  }
  canvas.restore();
}

/// Vertical-text counterpart of [paintReaderRuleDecorationLayout]: rule boxes
/// are column-local rects and underlines run down each column's left edge.
void paintReaderVerticalRuleDecorations(
  Canvas canvas,
  ReaderRuleDecorations decorations,
  ReaderPreferences preferences, {
  double fullHeight = 0,
  Offset offset = Offset.zero,
}) {
  if (decorations.isEmpty) return;
  final config = preferences.style;
  canvas.save();
  canvas.translate(offset.dx, offset.dy);
  if (decorations.underlineVerticalLines.isNotEmpty &&
      config.flag('underline')) {
    final raw = preferences.themePreset.isDark
        ? config.values['underlineColorNight'] ?? '#ADADAD'
        : config.values['underlineColor'] ?? '#3E3D3B';
    final paint = Paint()
      ..color = readerRuleColor(raw, preferences.effectiveTextColor)
      ..strokeWidth = config.number('underlineHeight', 1).clamp(1, 20);
    final padOffset = config.number('underlinePadding', 10).clamp(0, 20) - 10.0;
    final dashed =
        config.flag('dottedLine') &&
        preferences.themePreset != ReaderThemePreset.eink;
    final dash = config.number('dottedBase', 6).clamp(1, 20).toDouble();
    final gap = config.number('dottedRatio', 6).clamp(1, 20).toDouble();
    final blockedBoxes = decorations.decorations
        .where((item) => item.rule.config.integer('underlineMode') != 0)
        .expand((item) => item.boxes)
        .toList(growable: false);
    for (final line in decorations.underlineVerticalLines) {
      final x = line.left - padOffset;
      final top = config.flag('underlineExtend') ? 0.0 : line.top;
      final bottom = config.flag('underlineExtend') ? fullHeight : line.bottom;
      if (bottom <= top) continue;
      final blocked =
          blockedBoxes
              .where(
                (rect) =>
                    rect.center.dx >= line.left &&
                    rect.center.dx <= line.left + line.width,
              )
              .toList()
            ..sort((a, b) => a.top.compareTo(b.top));
      void draw(double start, double stop) {
        if (stop <= start) return;
        _paintVerticalLine(
          canvas,
          x,
          start,
          stop,
          paint,
          dashed: dashed,
          dash: dash,
          gap: gap,
        );
      }

      var cursor = top;
      for (final rect in blocked) {
        final start = rect.top.clamp(top, bottom);
        final stop = rect.bottom.clamp(top, bottom);
        if (stop <= cursor) continue;
        draw(cursor, start);
        cursor = math.max(cursor, stop);
      }
      draw(cursor, bottom);
    }
  }
  final night = preferences.themePreset.isDark;
  for (final item in decorations.decorations) {
    final rule = item.rule;
    for (final rect in item.boxes) {
      if (rect.isEmpty) continue;
      final background = rule.color('bgColor', night);
      if (background != null) {
        canvas.drawRect(rect, Paint()..color = Color(background));
      }
      final image = ReaderHighlightRuleStore.instance.image(
        rule.config.text('bgImage'),
      );
      if (image != null) _paintImage(canvas, rect, image, rule);
      final mode = rule.config.integer('underlineMode');
      if (mode == 0) continue;
      final color =
          rule.color('underlineColor', night) ??
          rule.color('textColor', night) ??
          preferences.effectiveTextColor.toARGB32();
      final paint = Paint()
        ..color = Color(color)
        ..strokeWidth = rule.config.number('underlineWidth', 1).clamp(.1, 10)
        ..style = PaintingStyle.stroke;
      final x =
          rect.left - rule.config.number('underlineOffset', 2).clamp(0, 20);
      if (mode == 5) {
        final picture = ReaderHighlightRuleStore.instance.svgPicture(
          rule.config.text('underlineSvgPath'),
          width: paint.strokeWidth,
        );
        if (picture != null) {
          canvas.saveLayer(
            Rect.fromLTWH(x - 50, rect.top, 100, rect.height),
            Paint()
              ..colorFilter = ColorFilter.mode(paint.color, BlendMode.srcIn),
          );
          canvas.translate(x + 50, rect.top);
          canvas.rotate(math.pi / 2);
          canvas.scale(rect.height / 100, 1);
          canvas.drawPicture(picture.picture);
          canvas.restore();
          continue;
        }
      }
      if (mode == 3) {
        final path = Path()..moveTo(x, rect.top);
        var leftward = true;
        for (var y = rect.top; y < rect.bottom; y += 6) {
          final next = math.min(y + 6, rect.bottom);
          path.quadraticBezierTo(
            x + (leftward ? -3 : 3),
            (y + next) / 2,
            x,
            next,
          );
          leftward = !leftward;
        }
        canvas.drawPath(path, paint);
      } else {
        _paintVerticalLine(
          canvas,
          x,
          rect.top,
          rect.bottom,
          paint,
          dashed: mode == 2,
          dash: 8,
          gap: 5,
        );
        if (mode == 4) {
          _paintVerticalLine(canvas, x - 3, rect.top, rect.bottom, paint);
        }
      }
    }
  }
  canvas.restore();
}

void _paintVerticalLine(
  Canvas canvas,
  double x,
  double top,
  double bottom,
  Paint paint, {
  bool dashed = false,
  double dash = 6,
  double gap = 6,
}) {
  if (!dashed) {
    canvas.drawLine(Offset(x, top), Offset(x, bottom), paint);
    return;
  }
  for (var y = top; y < bottom; y += dash + gap) {
    canvas.drawLine(Offset(x, y), Offset(x, math.min(y + dash, bottom)), paint);
  }
}

void _paintLine(
  Canvas canvas,
  Rect line,
  Paint paint, {
  bool dashed = false,
  double dash = 6,
  double gap = 6,
}) {
  if (!dashed) {
    canvas.drawLine(line.topLeft, line.topRight, paint);
    return;
  }
  for (var x = line.left; x < line.right; x += dash + gap) {
    canvas.drawLine(
      Offset(x, line.top),
      Offset(math.min(x + dash, line.right), line.top),
      paint,
    );
  }
}

void _paintImage(
  Canvas canvas,
  Rect rect,
  ui.Image image,
  ReaderHighlightRule rule,
) {
  final scale = rule.config.number('bgImageScale', 1).clamp(.1, 5.0);
  final source = Rect.fromLTWH(
    0,
    0,
    image.width.toDouble(),
    image.height.toDouble(),
  );
  final target = Rect.fromCenter(
    center: rect.center,
    width: rect.width * scale,
    height: rect.height * scale,
  );
  canvas.save();
  canvas.clipRect(rect);
  switch (rule.config.integer('bgImageFit')) {
    case 0:
      final tileWidth = math.max(1.0, image.width * scale);
      final tileHeight = math.max(1.0, image.height * scale);
      for (var y = rect.top; y < rect.bottom; y += tileHeight) {
        for (var x = rect.left; x < rect.right; x += tileWidth) {
          canvas.drawImageRect(
            image,
            source,
            Rect.fromLTWH(x, y, tileWidth, tileHeight),
            Paint(),
          );
        }
      }
    case 1:
      canvas.drawImageRect(image, source, target, Paint());
    case 3:
      final slices = Rect.fromLTRB(
        image.width * rule.config.number('npLeft', .1).clamp(0, .49),
        image.height * rule.config.number('npTop', .1).clamp(0, .49),
        image.width * (1 - rule.config.number('npRight', .1).clamp(0, .49)),
        image.height * (1 - rule.config.number('npBottom', .1).clamp(0, .49)),
      );
      canvas.drawImageNine(image, slices, target, Paint());
    default:
      final fitted = applyBoxFit(BoxFit.cover, source.size, target.size);
      canvas.drawImageRect(
        image,
        Alignment.center.inscribe(fitted.source, source),
        Alignment.center.inscribe(fitted.destination, target),
        Paint(),
      );
  }
  canvas.restore();
}

Color readerRuleColor(Object? raw, Color fallback) {
  if (raw is num) return Color(raw.toInt());
  if (raw is String) {
    var hex = raw.replaceFirst('#', '').replaceFirst('0x', '');
    if (hex.length == 6) hex = 'FF$hex';
    final value = int.tryParse(hex, radix: 16);
    if (value != null && hex.length == 8) return Color(value);
  }
  return fallback;
}
