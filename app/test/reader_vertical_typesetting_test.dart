import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReaderTextLayoutMode preferences', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'defaults to horizontal for legacy data and persists vertical mode',
      () async {
        final legacy = ReaderPreferences.fromJson(const {'fontSize': 20});
        expect(legacy.textLayoutMode, ReaderTextLayoutMode.horizontal);

        final vertical = legacy.copyWith(
          textLayoutMode: ReaderTextLayoutMode.vertical,
          columnMode: ReaderColumnMode.dual,
        );
        expect(vertical.columnsFor(const Size(1200, 800)), 1);
        expect(
          ReaderPreferences.fromJson(vertical.toJson()).textLayoutMode,
          ReaderTextLayoutMode.vertical,
        );

        await vertical.save();
        final loaded = await ReaderPreferences.load();
        expect(loaded.textLayoutMode, ReaderTextLayoutMode.vertical);
      },
    );
  });

  group('readerVerticalUnsupportedReason', () {
    test(
      'allows pure CJK, mixed Latin/digits, and BOM without false RTL fallback',
      () {
        final content = ChapterContent(
          blocks: const [
            ChapterParagraph('\uFEFF清晨的海面映出 Alpha01 的灯影，共 2026 里。'),
            ChapterParagraph('垂直标点与全角符号「测试」（二）正常排版。'),
          ],
        );
        expect(readerVerticalUnsupportedReason(content), isNull);
      },
    );

    test('reports fallback reason for embedded images and RTL text', () {
      final withImage = ChapterContent(
        blocks: const [
          ChapterParagraph('插图前'),
          ChapterImage(url: 'https://example.com/a.png'),
        ],
      );
      expect(readerVerticalUnsupportedReason(withImage), isNotNull);

      final withRtl = ChapterContent(
        blocks: const [ChapterParagraph('混入 العربية 文本')],
      );
      expect(readerVerticalUnsupportedReason(withRtl), isNotNull);
    });
  });

  group('Vertical ReaderChapterLayout geometry & rendering', () {
    ReaderChapterLayout buildVertical({
      required ChapterContent content,
      Size size = const Size(360, 620),
    }) => ReaderChapterLayout(
      title: '第一章 竖排试读',
      content: content,
      spec: ReaderLayoutSpec(
        viewport: size,
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(
          fontSize: 18,
          titleSize: 22,
          textLayoutMode: ReaderTextLayoutMode.vertical,
        ),
        fontFamily: null,
      ),
    );

    test(
      'paginates long CJK and mixed Latin text into vertical columns with stable offsets',
      () {
        final content = ChapterContent(
          blocks: [
            ChapterParagraph(
              List.filled(24, '清晨的风掠过海港，Alpha01 与 Beta02 沿航道匀速前行。').join(),
            ),
            ChapterParagraph(
              List.filled(18, '夜色渐浓，船队打开航行灯，记录 12345 组气象读数。').join(),
            ),
          ],
        );
        final vertical = buildVertical(content: content);
        expect(vertical.spec.isVertical, isTrue);
        expect(vertical.pages.length, greaterThan(1));

        final bodyBlock = vertical.blocks.firstWhere((b) => !b.isTitle);
        final midOffset = bodyBlock.start + bodyBlock.text.length ~/ 2;
        final pageIdx = vertical.pageForOffset(midOffset);
        expect(pageIdx, inInclusiveRange(0, vertical.pages.length - 1));

        final scroll = vertical.scrollForTextOffset(midOffset);
        final roundTrip = vertical.textOffsetAtScroll(scroll);
        expect((roundTrip - midOffset).abs(), lessThan(80));

        final glyph = readerVerticalGlyphRect(bodyBlock, vertical.spec, 2);
        expect(glyph.width, greaterThan(0));
        expect(glyph.height, greaterThan(0));
      },
    );

    testWidgets(
      'renders vertical page with CJK, Latin, and emoji without overflow',
      (tester) async {
        final content = ChapterContent(
          blocks: const [
            ChapterParagraph('竖排正文测试 Hello 2026 😀 混合内容渲染验证。'),
            ChapterParagraph('第二段继续验证从右至左分列与字符坐标绘制。'),
          ],
        );
        final layout = buildVertical(content: content);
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
      },
    );
  });
}
