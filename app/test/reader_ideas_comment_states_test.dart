import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';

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

Future<void> _pumpSheet(
  WidgetTester tester, {
  required List<BookComment> comments,
  CommentReplyPage? replies,
  Future<CommentReplyPage> Function(BookComment)? replyLoader,
  ReaderThemePreset preset = ReaderThemePreset.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: preset,
          loadComments: (_, _) async =>
              BookCommentPage(comments: comments, totalCount: comments.length),
          replyLoader:
              replyLoader ?? (replies == null ? null : (_) async => replies),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Every `Clipboard.setData` the framework was asked to perform.
List<String> _captureClipboard(WidgetTester tester) {
  final written = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        written.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return written;
}

void main() {
  group('上游字段解析', () {
    test(
      'date_suffix_text / comment_expand_status / permission_executed_by',
      () {
        final page = parseParagraphComments(const {
          'code': 0,
          'data': {
            'common_list_info': {'total': 1},
            'data_list': [
              {
                'comment': {
                  'comment_id': 'c1',
                  'permission_executed_by': 1,
                  'common': {
                    'content': {'text': '正文'},
                    'date_suffix_text': '刚刚',
                    'comment_expand_status': 1,
                  },
                  'stat': {'digg_count': 3},
                },
              },
            ],
          },
        });

        final comment = page.comments.single;
        expect(comment.dateSuffixText, '刚刚');
        expect(comment.collapsedByServer, isTrue);
        expect(comment.hiddenByPermission, isTrue);
      },
    );

    test('缺少这些字段时全部回落到默认值', () {
      final page = parseParagraphComments(const {
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'c1',
                'common': {
                  'content': {'text': '正文'},
                },
              },
            },
          ],
        },
      });

      final comment = page.comments.single;
      expect(comment.dateSuffixText, isEmpty);
      expect(comment.collapsedByServer, isFalse);
      expect(comment.hiddenByPermission, isFalse);
    });

    test('reply_to_user_info 解析成被回复者昵称', () {
      final page = CommentReplyPage.fromPayload(const {
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': 'r1',
              'common': {
                'content': {'text': '回复内容'},
                'user_info': {
                  'base_info': {'user_name': '甲'},
                },
              },
              'reply_to_user_info': {
                'user_info': {
                  'base_info': {'nick_name': '乙'},
                },
              },
            },
          ],
        },
      });

      expect(page.replies.single.replyToUserName, '乙');
    });
  });

  group('长评论折叠', () {
    testWidgets('超过阈值的正文先折起，可展开可收起', (tester) async {
      await _pumpSheet(
        tester,
        comments: [BookComment(id: 'c1', text: '很长的评论。' * 40)],
      );

      expect(find.text('展开'), findsOneWidget);
      final collapsed = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('reader-ideas-body-c1')),
          matching: find.byType(Text),
        ),
      );
      expect(collapsed.maxLines, 6);

      await tester.tap(find.text('展开'));
      await tester.pumpAndSettle();
      expect(find.text('收起'), findsOneWidget);
      final expanded = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('reader-ideas-body-c1')),
          matching: find.byType(Text),
        ),
      );
      expect(expanded.maxLines, isNull);
    });

    testWidgets('短评论不出现展开入口', (tester) async {
      await _pumpSheet(
        tester,
        comments: [BookComment(id: 'c1', text: '短评')],
      );

      expect(find.text('展开'), findsNothing);
      expect(find.text('收起'), findsNothing);
    });

    testWidgets('折叠评论须手动展开才显示正文及配图，回复单独展开', (tester) async {
      var loads = 0;
      await _pumpSheet(
        tester,
        comments: const [
          BookComment(
            id: 'c1',
            text: '折叠短评',
            userName: '段评作者',
            imageUrls: ['https://example.test/folded.jpg'],
            collapsedByServer: true,
            replyCount: 1,
          ),
        ],
        replyLoader: (_) async {
          loads++;
          return const CommentReplyPage(
            replies: [CommentReply(id: 'r1', text: '回复内容')],
            totalCount: 1,
          );
        },
      );

      expect(find.text('已为你折叠该评论'), findsOneWidget);
      expect(find.text('展开'), findsOneWidget);
      expect(find.text('折叠短评'), findsNothing);
      expect(find.byType(CommentImages), findsNothing);
      expect(find.text('展开 1 条回复'), findsNothing);
      expect(loads, 0);

      final toggle = find.byKey(const ValueKey('reader_ideas_expand_c1'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('已为你折叠该评论'), findsNothing);
      expect(find.text('折叠短评'), findsOneWidget);
      expect(find.byType(CommentImages), findsOneWidget);
      expect(find.text('展开 1 条回复'), findsOneWidget);
      expect(loads, 0);

      await tester.ensureVisible(find.text('展开 1 条回复'));
      await tester.tap(find.text('展开 1 条回复'));
      await tester.pumpAndSettle();
      final reply = find.textContaining('回复 @段评作者：回复内容', findRichText: true);
      expect(reply, findsOneWidget);
      expect(loads, 1);

      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('折叠短评'), findsNothing);
      expect(find.byType(CommentImages), findsNothing);
      expect(reply, findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('展开 1 条回复'), findsOneWidget);
      expect(reply, findsNothing);
      expect(loads, 1);
    });
  });

  group('折叠 / 屏蔽态', () {
    testWidgets('被隐藏的评论只留一行态，不展示正文', (tester) async {
      await _pumpSheet(
        tester,
        comments: [
          BookComment(id: 'c1', text: '不该展示的正文', hiddenByPermission: true),
        ],
      );

      expect(find.text('已为你隐藏不可见评论'), findsOneWidget);
      expect(find.text('不该展示的正文'), findsNothing);
    });
  });

  group('回复归属', () {
    testWidgets('回复渲染「回复 @昵称：」并使用 mention 位', (tester) async {
      await _pumpSheet(
        tester,
        comments: [BookComment(id: 'c1', text: '主评论', replyCount: 1)],
        replies: const CommentReplyPage(
          replies: [CommentReply(id: 'r1', text: '收到', replyToUserName: '乙')],
          totalCount: 1,
        ),
      );

      await tester.tap(find.text('展开 1 条回复'));
      await tester.pumpAndSettle();

      final rich = tester
          .widgetList<RichText>(find.byType(RichText))
          .firstWhere((r) => r.text.toPlainText().contains('回复 @乙：'));
      TextSpan? prefix;
      rich.text.visitChildren((span) {
        if (span is TextSpan && (span.text ?? '').contains('回复 @乙：')) {
          prefix = span;
          return false;
        }
        return true;
      });
      expect(
        prefix?.style?.color,
        ReaderThemePreset.light.paraCommentMentionColor,
      );
    });
  });

  group('时间文案', () {
    testWidgets('服务端有 date_suffix_text 时优先用它', (tester) async {
      await _pumpSheet(
        tester,
        comments: [
          BookComment(
            id: 'c1',
            text: '评论',
            dateSuffixText: '刚刚',
            createdAt: DateTime(2020),
          ),
        ],
      );

      expect(find.text('刚刚'), findsOneWidget);
    });
  });

  group('更多菜单', () {
    testWidgets('复制按钮真的写入剪贴板', (tester) async {
      final written = _captureClipboard(tester);
      await _pumpSheet(
        tester,
        comments: [const BookComment(id: 'c1', text: '要复制的正文')],
      );

      await tester.tap(find.byKey(const Key('reader_ideas_more_c1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader_ideas_more_copy')));
      await tester.pumpAndSettle();

      expect(written, ['要复制的正文']);
    });

    testWidgets('菜单里没有无接口支撑的举报/屏蔽/不喜欢', (tester) async {
      await _pumpSheet(
        tester,
        comments: [const BookComment(id: 'c1', text: '评论')],
      );

      await tester.tap(find.byKey(const Key('reader_ideas_more_c1')));
      await tester.pumpAndSettle();
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('举报'), findsNothing);
      expect(find.text('屏蔽'), findsNothing);
      expect(find.text('不喜欢'), findsNothing);
    });
  });
}
