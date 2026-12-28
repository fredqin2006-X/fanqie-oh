import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

/// Same shape as the reader's own fixtures: three body paragraphs, ideas on
/// the first and the third.
const _html =
    '<header><div class="tt-title">第一章</div></header><article>'
    '<p idx="0">“对不起......”</p><p></p>'
    '<p idx="1">“老子是兔子啊！”</p><p></p>'
    '<p idx="2">耳边传来稀奇古怪的声音。</p>'
    '</article>';

final List<Chapter> _chapters = [
  Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
];

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 12,
        'infos': [
          {'comment_id': 'a1'},
        ],
      },
    },
  },
});

/// Pumps the reader on [preset] and opens the first paragraph's 段评 panel.
Future<void> _openPanel(WidgetTester tester, ReaderThemePreset preset) async {
  SharedPreferences.setMockInitialValues({
    'reader_page_mode': 'paged',
    'reader_theme_preset': preset.name,
  });
  TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
    AppLifecycleState.resumed,
  );
  await tester.binding.setSurfaceSize(const Size(400, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await pumpReaderWidget(
    tester,
    MaterialApp(
      home: ReaderPage(
        bookId: 'book',
        title: '测试书',
        chapters: _chapters,
        startIndex: 0,
        readerStore: MemoryReaderStore(),
        // Injected so the reader neither touches Hive nor fetches ideas itself.
        chapterCache: MemoryChapterCache(),
        chapterLoader: (_) async => parseChapterContent(_html).toCacheText(),
        ideasLoader: (_) async => _ideas(),
        commentResolver: (_, _, _) async => const BookCommentPage(
          comments: [BookComment(id: 'a1', text: '第一段的段评')],
          totalCount: 12,
        ),
      ),
    ),
  );
  await pumpReaderAndSettle(tester);
  await tester.tap(find.text('12'));
  await tester.pumpAndSettle();
}

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);

  testWidgets('the panel takes the reading theme surface, not a fixed white', (
    tester,
  ) async {
    await _openPanel(tester, ReaderThemePreset.parchment);

    final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
    expect(sheet.backgroundColor, ReaderThemePreset.parchment.sheetColor);
    // The theme surface is the page colour, so 羊皮纸 must not turn white.
    expect(sheet.backgroundColor, isNot(Colors.white));
  });

  testWidgets('a second non-default theme lands on its own surface', (
    tester,
  ) async {
    await _openPanel(tester, ReaderThemePreset.eyeCare);

    final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
    expect(sheet.backgroundColor, ReaderThemePreset.eyeCare.sheetColor);
    expect(
      sheet.backgroundColor,
      isNot(ReaderThemePreset.parchment.sheetColor),
    );
  });

  group('secondary text colour', () {
    Future<Color?> pumpSheet(
      WidgetTester tester,
      ReaderThemePreset preset,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: preset,
              loadComments: (_, _) async => const BookCommentPage(
                comments: [BookComment(id: 'a1', text: '第一段的段评')],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // diggCount 0 renders the literal 点赞 label in the muted meta style.
      return tester.widget<Text>(find.text('点赞')).style?.color;
    }

    testWidgets('comes from the preset rather than the old #999999', (
      tester,
    ) async {
      final parchment = await pumpSheet(tester, ReaderThemePreset.parchment);

      expect(parchment, ReaderThemePreset.parchment.mutedTextColor);
      expect(parchment, isNot(const Color(0xFF999999)));
    });

    testWidgets('differs between themes', (tester) async {
      final light = await pumpSheet(tester, ReaderThemePreset.light);
      final eink = await pumpSheet(tester, ReaderThemePreset.eink);

      expect(light, ReaderThemePreset.light.mutedTextColor);
      expect(eink, ReaderThemePreset.eink.mutedTextColor);
      expect(light, isNot(eink));
    });
  });

  testWidgets('the inert 不喜欢 icon is gone, 点赞 stays', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderIdeasSheet(
            ideas: _ideas(),
            preset: ReaderThemePreset.light,
            loadComments: (_, _) async => const BookCommentPage(
              comments: [BookComment(id: 'a1', text: '第一段的段评')],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 不喜欢 is a menu action in the official client, not decoration: leaving it
    // unclickable only promised something the bar cannot do.
    expect(find.byIcon(LucideIcons.heart_crack), findsNothing);
    expect(find.byIcon(LucideIcons.heart), findsOneWidget);
  });
}
