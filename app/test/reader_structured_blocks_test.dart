import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:fqapp/services/ai_reading/ai_chapter_snapshot.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_text_selection.dart';
import 'package:fqapp/widgets/reader/reader_rule_rendering.dart';
import 'package:fqapp/services/text_replacement_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('table search reveals and highlights a deep far-right cell', (
    tester,
  ) async {
    final table = ChapterTableBlock([
      for (var row = 0; row < 40; row++)
        [for (var col = 0; col < 5; col++) 'r${row}c$col'],
    ]);
    final layout = ReaderChapterLayout(
      title: '',
      content: ChapterContent(blocks: [table]),
      spec: _spec(ReaderPageMode.paged),
    );
    Widget page(ReaderTextSelection? selection) => MaterialApp(
      home: Center(
        child: SizedBox(
          width: 300,
          height: 360,
          child: ReaderPagedView(
            layout: layout,
            pageIndex: 0,
            hasPreviousChapter: false,
            hasNextChapter: false,
            onPageChanged: (_) {},
            onBoundary: (_) async {},
            onDragStart: () {},
            turnStyle: ReaderPageTurnStyle.none,
            backgroundColor: Colors.white,
            selection: selection,
          ),
        ),
      ),
    );
    await tester.pumpWidget(page(null));
    await tester.pumpAndSettle();
    final start =
        layout.blocks.singleWhere((b) => b.isTable).start +
        table.readerText.indexOf('r35c4');
    await tester.pumpWidget(
      page(ReaderTextSelection(start: start, end: start + 5)),
    );
    await tester.pumpAndSettle();
    final states = tester.stateList<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('reader-table-vertical')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      states
          .singleWhere((s) => s.position.axis == Axis.horizontal)
          .position
          .pixels,
      greaterThan(0),
    );
    expect(
      states
          .singleWhere((s) => s.position.axis == Axis.vertical)
          .position
          .pixels,
      greaterThan(0),
    );
    final match = tester.getRect(
      find.byKey(const ValueKey('reader-table-match')),
    );
    final viewport = tester.getRect(find.byType(ReaderPagedView));
    expect(match.left, greaterThanOrEqualTo(viewport.left));
    expect(match.right, lessThanOrEqualTo(viewport.right));
    expect(match.top, greaterThanOrEqualTo(viewport.top));
    expect(match.bottom, lessThanOrEqualTo(viewport.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tall paged table scrolls vertically without turning the page', (
    tester,
  ) async {
    final content = ChapterContent(
      blocks: [
        ChapterTableBlock([
          for (var i = 0; i < 40; i++) ['row $i', 'cell $i'],
        ]),
      ],
    );
    final layout = ReaderChapterLayout(
      title: '',
      content: content,
      spec: _spec(ReaderPageMode.paged),
    );
    var turns = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 360,
          child: ReaderPagedView(
            layout: layout,
            pageIndex: 0,
            hasPreviousChapter: false,
            hasNextChapter: false,
            onPageChanged: (_) => turns++,
            onBoundary: (_) async {},
            onDragStart: () {},
            turnStyle: ReaderPageTurnStyle.none,
            backgroundColor: Colors.white,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scrollables = tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    );
    final vertical = scrollables.singleWhere(
      (s) => s.position.axis == Axis.vertical,
    );
    expect(vertical.position.maxScrollExtent, greaterThan(0));
    await tester.dragFrom(const Offset(150, 250), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(vertical.position.pixels, greaterThan(0));
    expect(turns, 0);
    expect(tester.takeException(), isNull);
  });

  test('AI 快照段落映射跳过标题、代码块和表格', () {
    final content = parseChapterContent(
      '<p>第一段</p><pre>  code</pre><p>第二段</p>'
      '<table><tr><td>x</td></tr></table>',
    );
    final layout = ReaderChapterLayout(
      title: '标题',
      content: content,
      spec: _spec(ReaderPageMode.scroll),
    );
    final blocks = readerSnapshotBlocks(layout);
    expect(blocks.map((block) => block.text).toList(), ['第一段', '第二段']);
    expect(
      blocks,
      everyElement(predicate<ReaderContentBlock>((b) => b.isProse)),
    );
    // 快照第 2 段（下标 1）在查找面板的 textBlocks 里应落在下标 2，
    // 中间隔着被搜索列表保留的代码块。
    final textBlocks = [
      for (final block in layout.blocks)
        if (!block.isTitle && !block.isImage) block,
    ];
    expect(textBlocks.indexOf(blocks[1]), 2);
    expect(blocks[1].text, '第二段');
  });

  test('关闭移除重复标题时快照段落仍跳过标题正文段', () {
    final content = ChapterContent(
      blocks: [
        ChapterParagraph('第一章 标题'),
        ChapterParagraph('第一段'),
        ChapterParagraph('第二段'),
      ],
    );
    final style = const ReaderConfigValues({
      '_unitsV1': true,
      '_removeSameTitle': false,
    });
    final spec = ReaderLayoutSpec(
      viewport: const Size(300, 360),
      textScaler: TextScaler.noScaling,
      preferences: ReaderPreferences(
        style: style,
        pageMode: ReaderPageMode.scroll,
      ),
      fontFamily: null,
    );
    final layout = ReaderChapterLayout(
      title: '第一章 标题',
      content: content,
      spec: spec,
    );
    // 布局里保留了标题正文段，但 AI 快照口径仍将其剔除。
    expect(
      layout.blocks.map((block) => block.text).toList(),
      containsAllInOrder(['第一章 标题', '第一段', '第二段']),
    );
    expect(readerSnapshotBlocks(layout).map((block) => block.text).toList(), [
      '第一段',
      '第二段',
    ]);
    final next = ReaderLayoutSpec(
      viewport: spec.viewport,
      textScaler: spec.textScaler,
      preferences: spec.preferences.copyWith(
        themePreset: ReaderThemePreset.parchment,
      ),
      fontFamily: null,
    );
    final restyled = layout.withVisualSpec(next);
    expect(restyled, isNot(same(layout)));
    final rules = restyled.withRuleRestyle(
      ReaderRuleResolver(preferences: next.preferences),
    )!;
    final repaged = rules.withPageStartAt(
      readerSnapshotBlocks(rules).last.start,
    );
    for (final updated in [restyled, rules, repaged]) {
      expect(updated.snapshotTitleBlockIndex, layout.snapshotTitleBlockIndex);
      expect(readerSnapshotBlocks(updated).map((block) => block.text), [
        '第一段',
        '第二段',
      ]);
    }
  });

  test('AI 快照段落偏移按替换后的显示文本换算', () {
    final source = ChapterContent(
      blocks: [const ChapterParagraph('他推开门，屋里静得可怕。')],
    );
    final content = ChapterContent(
      blocks: [const ChapterParagraph('他推开门，屋里安静得可怕。')],
    );
    final snapshot = AiChapterSnapshotBuilder.fromContent(source, '第一章');
    final map = TextOffsetMap.fromSegments(
      source.blocks.single.readerText.length,
      content.blocks.single.readerText.length,
      const [(start: 7, end: 7, outputStart: 7, outputEnd: 8)],
    );
    final replacement = TextReplacementResult(
      source: source,
      content: content,
      snapshotRevision: 0,
      paragraphMaps: {0: map},
    );
    final layout = ReaderChapterLayout(
      title: '第一章',
      content: source,
      spec: _spec(ReaderPageMode.scroll),
      replacement: replacement,
    );
    final block = readerSnapshotBlocks(layout).single;
    // 原文偏移 8 落在「得」上；前面插入了「安」，显示偏移应为 9。
    expect(snapshot.paragraphBlockIndices, [0]);
    expect(
      layout.displayOffsetForSnapshotParagraph(
        0,
        8,
        snapshot.paragraphBlockIndices,
      ),
      block.start + 9,
    );
  });

  testWidgets('joined chapters retain separate code and table blocks', (
    tester,
  ) async {
    final spec = _spec(ReaderPageMode.scroll);
    final content = parseChapterContent(
      '<p>之前</p><pre>  a\n\n  b</pre>'
      '<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table><p>之后</p>',
    );
    final replacement = TextReplacementResult(
      source: content,
      content: content,
      snapshotRevision: 0,
    );
    expect(replacement.bodyIsEmpty(''), isFalse);
    final chapters = [
      for (var i = 0; i < 2; i++)
        JoinedReaderChapter(
          content.toCacheText(),
          content,
          replacement,
          ReaderChapterLayout(
            title: 'chapter $i',
            content: content,
            spec: spec,
          ),
        ),
    ];
    final controller = ScrollController();
    final key = GlobalKey<ReaderJoinedScrollState>();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 360,
          child: ReaderJoinedScroll(
            key: key,
            controller: controller,
            index: 0,
            chapter: chapters.first,
            chapterCount: 2,
            loader: (index, _) async => chapters[index],
            onPosition: (_) {},
            onDragStart: () {},
            blockBuilder: (_, layout, block) =>
                ReaderBlockContent(block: block, spec: layout.spec),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      final joined = key.currentState!.chapterAt(i)!;
      expect(joined.layout.blocks.where((b) => b.isCode), hasLength(1));
      expect(joined.layout.blocks.where((b) => b.isTable), hasLength(1));
      expect(joined.content.blocks, hasLength(4));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('paged fixture table occupies its own page and scrolls inside', (
    tester,
  ) async {
    final content = _structuredFixtureContent();
    final spec = _spec(ReaderPageMode.paged);
    final layout = ReaderChapterLayout(
      title: '结构示例',
      content: content,
      spec: spec,
    );
    final table = layout.blocks.singleWhere((b) => b.isTable);
    final page = layout.pageForOffset(table.start);
    expect(layout.pages[page].fragments, hasLength(1));
    expect(layout.pages[page].fragments.single.block, same(table));
    expect(table.height, spec.pageHeight);
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 360,
            child: ReaderPagedView(
              layout: layout,
              pageIndex: page,
              hasPreviousChapter: false,
              hasNextChapter: false,
              onPageChanged: (_) {},
              onBoundary: (_) async {},
              onDragStart: () {},
              turnStyle: ReaderPageTurnStyle.none,
              backgroundColor: Colors.white,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-table-grid')), findsOneWidget);
    final horizontal = find.descendant(
      of: find.byKey(const ValueKey('reader-table-horizontal')),
      matching: find.byType(Scrollable),
    );
    final state = tester.state<ScrollableState>(horizontal.first);
    expect(state.position.maxScrollExtent, greaterThan(0));
    await tester.drag(
      find.byKey(const ValueKey('reader-table-horizontal')),
      const Offset(-160, 0),
    );
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('paged code wraps and every line survives page boundaries', (
    tester,
  ) async {
    final code =
        '${List.generate(45, (i) => i % 3 == 0 ? '' : '  line $i ${'long ' * 12}').join('\n')}\n';
    final layout = ReaderChapterLayout(
      title: '代码',
      content: ChapterContent(blocks: [ChapterCodeBlock(code)]),
      spec: _spec(ReaderPageMode.paged),
    );
    final fragments = layout.pages
        .expand((p) => p.fragments)
        .where((f) => f.block.isCode)
        .toList();
    expect(layout.pages.length, greaterThan(2));
    expect(fragments.map((f) => f.text).join(), code);
    expect(
      fragments
          .expand((f) => f.block.lines.sublist(f.firstLine, f.lastLine + 1))
          .length,
      layout.blocks.last.lines.length,
    );
    for (var page = 0; page < layout.pages.length; page++) {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 300,
            height: 360,
            child: ReaderPagedView(
              key: ValueKey(page),
              layout: layout,
              pageIndex: page,
              hasPreviousChapter: false,
              hasNextChapter: false,
              onPageChanged: (_) {},
              onBoundary: (_) async {},
              onDragStart: () {},
              turnStyle: ReaderPageTurnStyle.none,
              backgroundColor: Colors.white,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'scroll EPUB fixture renders code with a themed monospace surface',
    (tester) async {
      final content = _structuredFixtureContent();
      final spec = _spec(ReaderPageMode.scroll);
      final layout = ReaderChapterLayout(
        title: '结构示例',
        content: content,
        spec: spec,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 300,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final block in layout.blocks)
                    SizedBox(
                      width: spec.width,
                      height: block.height,
                      child: ReaderBlockContent(block: block, spec: spec),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final code = layout.blocks.singleWhere((b) => b.isCode);
      expect(code.span.style!.fontFamily, 'monospace');
      final surface = tester.widget<ColoredBox>(
        find.byKey(ValueKey('reader-code-${code.index}')),
      );
      expect(surface.color, spec.blockBackground);
      final grid = tester.widget<Table>(
        find.byKey(const ValueKey('reader-table-grid')),
      );
      expect(grid.children, hasLength(4));
      final headerText = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('reader-table-grid')),
          matching: find.text('规则'),
        ),
      );
      expect(headerText.style!.fontWeight, FontWeight.bold);
      expect(tester.takeException(), isNull);
    },
  );
}

ReaderLayoutSpec _spec(ReaderPageMode mode) => ReaderLayoutSpec(
  viewport: const Size(300, 360),
  textScaler: TextScaler.noScaling,
  preferences: ReaderPreferences(pageMode: mode),
  fontFamily: null,
);

ChapterContent _structuredFixtureContent() => parseChapterContent('''
<article>
  <p>表格之前：下面逐行比较 egg 与 Go 的规则。</p>
  <table>
    <thead><tr><th>规则</th><th>egg</th><th>Go</th></tr></thead>
    <tbody>
      <tr><td>变量遮蔽</td><td>禁止（E106）</td><td>允许</td></tr>
      <tr><td>未使用的局部变量</td><td><strong>编译错误</strong>（E110）</td><td>仅未使用 import 报错</td></tr>
      <tr><td>声明与推断</td><td>const name = expr</td><td>name := expr</td></tr>
    </tbody>
  </table>
  <p>表格之后、代码之前：代码包含缩进、空行与长行。</p>
  <pre><code>func main() {
    const name = "egg"

    if name != "" {
        println("This deliberately long line wraps inside the reader without horizontal scrolling or losing its indentation.")
    }
}
</code></pre>
  <p>代码之后：正文段落正常排版，行内 <code>name</code> 保持纯文本。</p>
</article>
''');
