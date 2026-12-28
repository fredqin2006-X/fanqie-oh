import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_highlight_rules.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_chapter_progress.dart';
import 'package:fqapp/widgets/reader/reader_chrome.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_rule_rendering.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/widgets/reader/reader_value_slider.dart';
import 'package:fqapp/widgets/wenku/src/easy_glass.dart';

ReaderLayoutSpec _spec(
  ReaderPreferences preferences, {
  Size viewport = const Size(360, 640),
}) => ReaderLayoutSpec(
  viewport: viewport,
  textScaler: TextScaler.noScaling,
  preferences: preferences,
  fontFamily: null,
);

ReaderChapterLayout _layout(
  ReaderPreferences preferences, {
  String title = '第一章 山间来信',
  List<ChapterParagraph> blocks = const [
    ChapterParagraph('第一段正文。'),
    ChapterParagraph('第二段正文。'),
  ],
  Set<int> underlinedParagraphs = const {},
  Color? defaultParagraphUnderlineColor,
}) => ReaderChapterLayout(
  title: title,
  content: ChapterContent(blocks: blocks),
  underlinedParagraphs: underlinedParagraphs,
  defaultParagraphUnderlineColor: defaultParagraphUnderlineColor,
  spec: _spec(preferences),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D3-03 layout spec splits measurement from paint', () {
    const base = ReaderPreferences(
      fontSize: 18,
      titleSize: 20,
      themePreset: ReaderThemePreset.parchment,
    );

    test(
      'manual text color keeps layout geometry equal but differs visually',
      () {
        final before = _spec(base);
        final after = _spec(base.withManualTextColor(const Color(0xFF1F3552)));

        expect(after, equals(before));
        expect(after.hashCode, before.hashCode);
        expect(after.sameVisual(before), isFalse);
        expect(after.differsForRender(before), isTrue);
        expect(after.bodyStyle.color, const Color(0xFF1F3552));
        expect(after.titleStyle.color, const Color(0xFF1F3552));
      },
    );

    test('metric changes still invalidate layout equality', () {
      final before = _spec(base);
      final larger = _spec(base.copyWith(fontSize: 24));

      expect(larger, isNot(equals(before)));
      expect(larger.differsForRender(before), isTrue);
      expect(larger.bodyStyle.fontSize, 24);
    });

    test('identical specifications do not request a render', () {
      final first = _spec(base);
      final second = _spec(base);

      expect(second, equals(first));
      expect(second.sameVisual(first), isTrue);
      expect(second.differsForRender(first), isFalse);
    });

    test(
      'withVisualSpec restyles paint, spans and underlines without remeasuring',
      () {
        final oldPrefs = base;
        final newPrefs = base.copyWith(themePreset: ReaderThemePreset.light);
        final oldLayout = _layout(
          oldPrefs,
          underlinedParagraphs: const {-1},
          defaultParagraphUnderlineColor:
              oldPrefs.themePreset.selectionUnderlineColor,
        );
        final underlined = oldLayout.blocks.singleWhere(
          (block) => block.textId == -1,
        );
        expect(
          underlined.underlineColor,
          oldPrefs.themePreset.selectionUnderlineColor,
        );
        final oldSpec = oldLayout.spec;
        final nextSpec = _spec(newPrefs);
        expect(nextSpec, equals(oldSpec));
        expect(nextSpec.sameVisual(oldSpec), isFalse);

        final restyled = oldLayout.withVisualSpec(nextSpec);

        expect(restyled.spec, equals(nextSpec));
        expect(restyled.contentHeight, oldLayout.contentHeight);
        expect(restyled.pages.length, oldLayout.pages.length);
        expect(
          restyled.blocks.map((block) => block.text).toList(),
          oldLayout.blocks.map((block) => block.text).toList(),
        );
        expect(
          restyled.blocks.map((block) => block.height).toList(),
          oldLayout.blocks.map((block) => block.height).toList(),
        );
        final restyledParagraph = restyled.blocks.singleWhere(
          (block) => block.textId == -1,
        );
        expect(
          restyledParagraph.underlineColor,
          newPrefs.themePreset.selectionUnderlineColor,
        );
        expect(
          restyledParagraph.span.style?.decorationColor,
          newPrefs.themePreset.selectionUnderlineColor,
        );
        expect(
          restyledParagraph.span.style?.color,
          newPrefs.effectiveTextColor,
        );
        expect(
          restyledParagraph.ruleDecorations,
          same(underlined.ruleDecorations),
        );
        // Page fragments point at the restyled block instance, not the stale one.
        final restyledBlocks = Set<ReaderContentBlock>.identity()
          ..addAll(restyled.blocks);
        for (final fragment in restyled.pages.expand(
          (page) => page.fragments,
        )) {
          expect(restyledBlocks.contains(fragment.block), isTrue);
        }
      },
    );

    test('withVisualSpec refuses a geometry change', () {
      final layout = _layout(base);
      final larger = _spec(base.copyWith(fontSize: 24));
      expect(() => layout.withVisualSpec(larger), throwsStateError);
    });
  });

  group('D3-01 / D3-V02 rule matching, spans and decorations', () {
    const preferences = ReaderPreferences(
      fontSize: 18,
      titleSize: 20,
      themePreset: ReaderThemePreset.light,
    );

    test('compiled regular expression is reused by a rule', () {
      final rule = ReaderHighlightRule({
        'pattern': '重要',
        'bgColor': 0x55FFEE00,
      });
      expect(identical(rule.expression, rule.expression), isTrue);
      expect(rule.expression.hasMatch('很重要'), isTrue);
    });

    test(
      'cross-paragraph matches resolve in both blocks and cache by document',
      () {
        const first = '甲跨段内容';
        const second = '第二段乙';
        final document = '$first\n$second';
        final rule = ReaderHighlightRule({
          'pattern': r'跨段内容\s*第二段',
          'matchAcrossParagraphs': true,
          'targetScope': 0,
          'bgColor': 0x55FF0000,
        });
        final resolver = ReaderRuleResolver(
          preferences: preferences,
          rules: [rule],
        );

        final firstMatches = resolver.matches(
          first,
          title: false,
          sourceStart: 0,
          documentText: document,
        );
        expect(firstMatches, hasLength(1));
        expect(firstMatches.single.start, '甲'.length);
        expect(firstMatches.single.end, first.length);

        final secondMatches = resolver.matches(
          second,
          title: false,
          sourceStart: first.length + 1,
          documentText: document,
        );
        expect(secondMatches, hasLength(1));
        expect(secondMatches.single.start, 0);
        expect(secondMatches.single.end, '第二段'.length);

        // A second query with the same document reuses the cached cross match
        // list and keeps stable results.
        final again = resolver.matches(
          first,
          title: false,
          sourceStart: 0,
          documentText: document,
        );
        expect(again.single.start, firstMatches.single.start);
        expect(again.single.end, firstMatches.single.end);
      },
    );

    test('rule span applies text style only to matched ranges', () {
      final rule = ReaderHighlightRule({
        'pattern': '匹配',
        'textColor': 0xFFC62828,
        'fontWeight': 700,
      });
      const text = '前面匹配后面';
      final span = buildReaderRuleSpan(
        text,
        const TextStyle(fontSize: 18, color: Colors.black),
        preferences,
        title: false,
        sourceStart: 0,
        resolver: ReaderRuleResolver(preferences: preferences, rules: [rule]),
      );

      final children = span.children!.cast<TextSpan>().toList();
      expect(children.map((child) => child.text).join(), text);
      final matched = children.firstWhere((child) => child.text == '匹配');
      expect(matched.style?.color, const Color(0xFFC62828));
      expect(matched.style?.fontWeight, FontWeight.w700);
      final plain = children.firstWhere((child) => child.text == '前面');
      expect(plain.style?.color, Colors.black);
      expect(plain.style?.fontWeight, isNull);
    });

    test(
      'decoration matches coalesce adjacent ranges and keep last precedence',
      () {
        final first = ReaderHighlightRule({
          'pattern': 'a',
          'bgColor': 0x11000000,
        });
        final second = ReaderHighlightRule({
          'pattern': 'b',
          'bgColor': 0x22000000,
        });
        final character = ReaderHighlightRule({
          'pattern': 'c',
          'textColor': 0xFF000000,
          '_characterMode': 'bold',
        });
        final result = readerRuleDecorationMatches([
          ReaderRuleMatch(0, 3, first),
          ReaderRuleMatch(3, 5, first),
          ReaderRuleMatch(2, 4, second),
          ReaderRuleMatch(1, 2, character),
        ]);

        expect(
          result.map((match) => (match.start, match.end, match.rule)).toList(),
          [(0, 2, first), (2, 4, second), (4, 5, first), (1, 2, character)],
        );
      },
    );

    test(
      'decoration geometry and horizontal paint run without a renderer tree',
      () {
        final rule = ReaderHighlightRule({
          'pattern': '规则',
          'bgColor': 0x55FFEE00,
          'underlineMode': 1,
        });
        final painter = TextPainter(
          text: const TextSpan(
            text: '一段规则文字',
            style: TextStyle(fontSize: 18, color: Colors.black),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: 300);
        addTearDown(painter.dispose);
        final matches = [ReaderRuleMatch(2, 4, rule)];
        final underlinePrefs = preferences.copyWith(
          style: const ReaderConfigValues({
            '_unitsV1': true,
            'underline': true,
          }),
        );
        final decorations = buildReaderRuleDecorations(
          painter: painter,
          matches: matches,
          preferences: underlinePrefs,
          title: false,
          textLength: '一段规则文字'.length,
        );
        expect(decorations.decorations, hasLength(1));
        expect(decorations.decorations.single.boxes, isNotEmpty);
        expect(decorations.underlineGlyphs, isNotEmpty);
        expect(decorations.underlineLines, isNotEmpty);

        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        expect(
          () => paintReaderRuleDecorationLayout(
            canvas,
            decorations,
            underlinePrefs,
            fullWidth: 300,
          ),
          returnsNormally,
        );
        expect(
          () => paintReaderVerticalRuleDecorations(
            canvas,
            ReaderRuleDecorations(
              decorations: [
                ReaderRuleBoxDecoration(
                  rule: rule,
                  character: false,
                  boxes: const [Rect.fromLTWH(0, 10, 80, 24)],
                ),
              ],
              underlineVerticalLines: const [
                (left: 5, width: 18, top: 0, bottom: 160),
              ],
            ),
            underlinePrefs,
            fullHeight: 200,
          ),
          returnsNormally,
        );
        recorder.endRecording().dispose();
      },
    );

    test('empty rules resolve to no matches and no decorations', () {
      final resolver = ReaderRuleResolver(
        preferences: preferences,
        rules: const [],
      );
      expect(resolver.matches('正文', title: false, sourceStart: 0), isEmpty);
      final painter = TextPainter(
        text: const TextSpan(text: '正文'),
        textDirection: TextDirection.ltr,
      )..layout();
      addTearDown(painter.dispose);
      final decorations = buildReaderRuleDecorations(
        painter: painter,
        matches: const [],
        preferences: preferences,
        title: false,
        textLength: 2,
      );
      // Global underline is disabled by default, so nothing needs painting.
      expect(decorations.isEmpty, isTrue);
    });

    test(
      'vertical layout measures global underline geometry and restyles paint',
      () {
        const prefs = ReaderPreferences(
          fontSize: 18,
          titleSize: 20,
          textLayoutMode: ReaderTextLayoutMode.vertical,
          themePreset: ReaderThemePreset.parchment,
          style: ReaderConfigValues({'_unitsV1': true, 'underline': true}),
        );
        final layout = _layout(
          prefs,
          blocks: const [ChapterParagraph('竖排正文内容用于规则下划线验证。')],
        );
        final body = layout.blocks.firstWhere((block) => !block.isTitle);
        expect(body.ruleDecorations.isNotEmpty, isTrue);
        expect(body.ruleDecorations.underlineVerticalLines, isNotEmpty);

        final nextSpec = _spec(
          prefs.copyWith(themePreset: ReaderThemePreset.light),
        );
        expect(nextSpec, equals(layout.spec));
        final restyled = layout.withVisualSpec(nextSpec);
        final restyledBody = restyled.blocks.firstWhere(
          (block) => !block.isTitle,
        );
        expect(restyledBody.height, body.height);
        expect(restyledBody.ruleDecorations, same(body.ruleDecorations));
        expect(restyledBody.span.style?.color, nextSpec.bodyStyle.color);
      },
    );
  });

  group('D3-04 / D7-02 curl geometry caching', () {
    test(
      'geometry value equality matches repaint keys and paths are cached',
      () {
        final a = ReaderPageCurlGeometry(
          size: const Size(390, 800),
          progress: 0.4,
          forward: true,
        );
        final b = ReaderPageCurlGeometry(
          size: const Size(390, 800),
          progress: 0.4,
          forward: true,
        );
        final moved = ReaderPageCurlGeometry(
          size: const Size(390, 800),
          progress: 0.5,
          forward: true,
        );

        expect(a, equals(b));
        expect(a.hashCode, b.hashCode);
        expect(a, isNot(equals(moved)));
        expect(identical(a.visiblePath, a.visiblePath), isTrue);
        expect(identical(a.flapPath, a.flapPath), isTrue);
        expect(identical(a.incomingShadowPath, a.incomingShadowPath), isTrue);
        expect(identical(a.flapShadowPath, a.flapShadowPath), isTrue);
        expect(a.incomingShadowPath.getBounds().isEmpty, isFalse);
        expect(a.flapShadowPath.getBounds().isEmpty, isFalse);
      },
    );
  });

  group('D3-07 reader edge blur quantization', () {
    test('blur strength quantizes into eight monotonic steps', () {
      expect(ReaderEdgeBlur.quantizedBlurStrength(0.001), 0.125);
      expect(ReaderEdgeBlur.quantizedBlurStrength(0.125), 0.125);
      expect(ReaderEdgeBlur.quantizedBlurStrength(0.126), 0.25);
      expect(ReaderEdgeBlur.quantizedBlurStrength(0.5), 0.5);
      expect(ReaderEdgeBlur.quantizedBlurStrength(1), 1);
    });

    testWidgets(
      'menu animation keeps blur constant inside a quantization step',
      (tester) async {
        Future<List<EasyScrollEdge>> pumpAt(double value) async {
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(size: Size(390, 844)),
                child: Stack(
                  children: [
                    ReaderEdgeBlur(
                      animation: AlwaysStoppedAnimation<double>(value),
                    ),
                  ],
                ),
              ),
            ),
          );
          return tester
              .widgetList<EasyScrollEdge>(find.byType(EasyScrollEdge))
              .toList();
        }

        expect(await pumpAt(0), isEmpty);

        final early = await pumpAt(0.05);
        expect(early, hasLength(2));
        final earlyBlur = early.first.blur;
        expect(earlyBlur, 1.0);

        final sameStep = await pumpAt(0.06);
        expect(sameStep.first.blur, earlyBlur);

        final middle = await pumpAt(0.5);
        expect(middle.first.blur, 4.0);
        expect(middle.first.blur, greaterThan(earlyBlur));

        final full = await pumpAt(1);
        expect(full.first.blur, 8.0);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('critic #1 chapter progress scroll isolation', () {
    testWidgets(
      'scroll listener updates only the slider and pauses when hidden',
      (tester) async {
        final scrollTicks = ValueNotifier<int>(0);
        final enabled = ValueNotifier<bool>(true);
        var fraction = 0.1;
        addTearDown(scrollTicks.dispose);
        addTearDown(enabled.dispose);

        Widget build(double initial) => MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 844)),
            child: Scaffold(
              body: Center(
                child: ReaderChapterProgress(
                  preset: ReaderThemePreset.light,
                  fraction: initial,
                  chapterLabel: '第 1 章',
                  onPreview: (_) {},
                  onCommitted: (_) {},
                  onPreviewChanged: (_) {},
                  fractionListenable: scrollTicks,
                  fractionOf: () => fraction,
                  fractionEnabled: enabled,
                ),
              ),
            ),
          ),
        );

        ReaderValueSlider slider() =>
            tester.widget<ReaderValueSlider>(find.byType(ReaderValueSlider));

        await tester.pumpWidget(build(fraction));
        await tester.pump();
        expect(slider().value, 0.1);

        fraction = 0.6;
        scrollTicks.value++;
        await tester.pump();
        expect(slider().value, 0.6);

        enabled.value = false;
        await tester.pump();
        fraction = 0.9;
        scrollTicks.value++;
        await tester.pump();
        expect(
          slider().value,
          0.6,
          reason: 'hidden controls skip scroll ticks',
        );

        enabled.value = true;
        await tester.pump();
        expect(slider().value, 0.9, reason: 'reopening catches up to latest');

        // A parent rebuild without a live slot still disables committing.
        fraction = 0;
        await tester.pumpWidget(build(0));
        expect(slider().value, 0);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('vertical page renders with underline rule geometry', () {
    testWidgets(
      'ReaderPageContent paints vertical underlined text without errors',
      (tester) async {
        const prefs = ReaderPreferences(
          fontSize: 18,
          titleSize: 20,
          textLayoutMode: ReaderTextLayoutMode.vertical,
          style: ReaderConfigValues({'_unitsV1': true, 'underline': true}),
        );
        final layout = _layout(
          prefs,
          blocks: const [ChapterParagraph('竖排下划线渲染验证，Mixed 123 文本。')],
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: layout.spec.viewport,
                child: ReaderPageContent(
                  page: layout.pages.first,
                  spec: layout.spec,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
