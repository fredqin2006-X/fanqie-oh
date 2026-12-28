import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_panel.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';

ChapterIdeas _ideas({int count = 12}) => ChapterIdeas(
  paragraphs: [
    ParagraphIdeas(
      paraIndex: 0,
      count: count,
      userCount: count,
      isAuthor: false,
    ),
  ],
);

Future<void> _pumpSheet(
  WidgetTester tester, {
  Future<BookCommentPage> Function(ParagraphIdeas, String?)? load,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: ReaderThemePreset.light,
          loadComments:
              load ??
              (_, _) async => const BookCommentPage(
                comments: [BookComment(id: 'a1', text: '第一段的段评')],
              ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Height of the box the panel hands its body.
///
/// Measured on the body rather than on [ReaderIdeasPanel] itself, whose element
/// is the `LayoutBuilder` and therefore fills whatever the parent offers.
double _panelHeight(WidgetTester tester) =>
    tester.getSize(find.byKey(const Key('panel-body'))).height;

void main() {
  testWidgets('作者赞过的评论显示小标', (tester) async {
    await _pumpSheet(
      tester,
      load: (_, _) async => const BookCommentPage(
        comments: [BookComment(id: 'a1', text: '第一段的段评', authorLiked: true)],
      ),
    );
    expect(find.text('作者赞过'), findsOneWidget);
  });

  testWidgets('大字号下时间行不裁切、更多按钮保留点按高度、回复正文跟随缩放', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            textScaler: TextScaler.linear(2.0),
          ),
          child: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.light,
              loadComments: (_, _) async => BookCommentPage(
                comments: [
                  BookComment(
                    id: 'a1',
                    userName: '书友甲',
                    text: '第一段的段评',
                    createdAt: DateTime(2026, 12, 8),
                    replyCount: 1,
                    authorLiked: true,
                  ),
                ],
              ),
              replyLoader: (_) async => CommentReplyPage(
                replies: [
                  CommentReply(
                    id: 'r1',
                    userName: '书友乙',
                    text: '这是一条楼中楼回复',
                    createdAt: DateTime(2026, 12, 8, 0, 5),
                  ),
                ],
                totalCount: 1,
                hasMore: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final moreSize = tester.getSize(
      find.byKey(const ValueKey('reader_ideas_more_a1')),
    );
    expect(moreSize.height, greaterThanOrEqualTo(32));

    await tester.tap(find.textContaining('展开 1 条回复'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final replyRich = tester.widget<RichText>(
      find.descendant(
        of: find.byKey(const ValueKey('reader_reply_list_a1')),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('这是一条楼中楼回复'),
        ),
      ),
    );
    expect(replyRich.textScaler, const TextScaler.linear(2.0));
  });

  group('段评面板高度', () {
    Future<void> pumpPanel(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ReaderIdeasPanel(
                handleColor: const Color(0xFF999999),
                child: const SizedBox.expand(key: Key('panel-body')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('rests at init_view_height_percent and grows on drag', (
      tester,
    ) async {
      await pumpPanel(tester);
      expect(_panelHeight(tester), moreOrLessEquals(392, epsilon: 0.01));

      await tester.drag(
        find.byKey(const Key('reader-ideas-grabber')),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      // enable_expand tops out at maxFactor, never at the full viewport.
      expect(_panelHeight(tester), moreOrLessEquals(542, epsilon: 0.01));

      await tester.drag(
        find.byKey(const Key('reader-ideas-grabber')),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();
      expect(_panelHeight(tester), moreOrLessEquals(392, epsilon: 0.01));
    });
  });
}
