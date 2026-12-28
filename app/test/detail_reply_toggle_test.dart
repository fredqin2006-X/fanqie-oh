import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/detail/detail_comment_tile.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  testWidgets('回复加载成功时显示上游总数', (tester) async {
    await pump(
      tester,
      DetailCommentTile(
        comment: BookComment.fromRaw({
          'comment_id': 'c1',
          'text': '书评正文',
          'reply_count': 48,
          'user_info': {'user_name': '书评留言者', 'user_id': 'parent'},
        })!,
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(
              id: 'r1',
              text: '第一条回复',
              userName: '首位回复者',
              replyToUserId: 'parent',
              hasReplyTarget: true,
            ),
            CommentReply(id: 'r2', text: '楼中楼', replyToUserName: '被回复者'),
            CommentReply(
              id: 'r3',
              text: '目标只有回复ID',
              replyToReplyId: 'r1',
              hasReplyTarget: true,
            ),
          ],
          totalCount: 3,
        ),
      ),
    );

    expect(find.text('回复 48'), findsOneWidget);
    expect(find.text('回复 @书评留言者'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('detail_reply_toggle_c1')));
    await tester.pumpAndSettle();

    expect(find.text('回复 3'), findsOneWidget);
    expect(find.text('第一条回复'), findsOneWidget);
    expect(find.text('回复 @书评留言者'), findsOneWidget);
    expect(find.text('回复 @被回复者'), findsOneWidget);
    expect(find.text('回复 @首位回复者'), findsOneWidget);
  });

  testWidgets('书评楼中楼区分楼主和本书作者，保留点赞状态和回复对象', (tester) async {
    await pump(
      tester,
      DetailCommentTile(
        bookAuthorId: '2_900',
        comment: const BookComment(
          id: 'c1',
          text: '书评',
          userId: '42',
          userName: '书友',
          authorLiked: true,
          replyCount: 2,
        ),
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(id: 'r1', userName: '写书人', userId: '900', text: '谢谢'),
            CommentReply(
              id: 'r2',
              userName: '书友',
              userId: '42',
              text: '期待',
              replyToReplyId: 'r1',
            ),
          ],
        ),
      ),
    );
    expect(find.text('本书作者'), findsNothing);
    expect(find.text('楼主'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('detail_reply_toggle_c1')));
    await tester.pumpAndSettle();
    expect(find.text('作者赞过'), findsOneWidget);
    expect(find.text('本书作者'), findsOneWidget);
    expect(find.text('楼主'), findsOneWidget);
    expect(find.text('回复 @写书人'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本书作者在自己书评下回复时并排显示本书作者与楼主，且兼容 2_ 前缀', (tester) async {
    await pump(
      tester,
      DetailCommentTile(
        bookAuthorId: '2_900',
        comment: const BookComment(
          id: 'c1',
          text: '作者置顶说明',
          userId: '2_900',
          userName: '写书人',
          replyCount: 2,
        ),
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(
              id: 'r1',
              userName: '写书人',
              userId: '900',
              text: '补充第一条',
            ),
            CommentReply(
              id: 'r2',
              userName: '写书人',
              userId: '2_900',
              text: '补充第二条',
            ),
          ],
        ),
      ),
    );
    expect(find.text('本书作者'), findsOneWidget);
    expect(find.text('楼主'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('detail_reply_toggle_c1')));
    await tester.pumpAndSettle();
    expect(find.text('本书作者'), findsNWidgets(3));
    expect(find.text('楼主'), findsNWidgets(2));
    final firstReplyAuthor = tester.getTopLeft(find.text('本书作者').at(1));
    final firstReplyOwner = tester.getTopLeft(find.text('楼主').first);
    expect(firstReplyAuthor.dy, closeTo(firstReplyOwner.dy, 1));
    expect(firstReplyAuthor.dx, lessThan(firstReplyOwner.dx));
    expect(tester.takeException(), isNull);
  });

  testWidgets('原始 JSON：书评楼中楼保持本书作者、楼主、作者赞过和回复对象', (tester) async {
    const asset = '0123456789abcdef0123456789abcdef';
    final detail = BookDetail.fromPayload({
      'data': {
        'book_id': 'book-1',
        'book_name': '书名',
        'author': '写书人',
        'author_id': '2_123',
        'author_info': {'user_name': '写书人'},
      },
    });
    expect(detail.author.id, '2_123');
    final comment = BookComment.fromRaw({
      'comment_id': 'c1',
      'text': '书评正文',
      'reply_count': 3,
      'has_author_digg': true,
      'user_info': {
        'user_id': '42',
        'user_name': '书友',
        'user_avatar': 'https://p1.example.test/avatar/$asset~small.jpeg',
      },
    })!;
    await pump(
      tester,
      DetailCommentTile(
        comment: comment,
        bookAuthorId: detail.author.id,
        replyLoader: (_) async => CommentReplyPage.fromPayload({
          'code': 0,
          'data': {
            'reply_list': [
              {
                'reply_id': 'r1',
                'Common': {
                  'content': {'text': '作者回复'},
                  'user_info': {
                    'base_info': {
                      'user_id': '123',
                      'user_name': '写书人',
                      'user_avatar':
                          'https://p2.example.test/avatar/$asset~large.jpeg',
                    },
                    'user_id': '123',
                  },
                },
              },
              {
                'reply_id': 'r2',
                'reply_to_reply_id': 'r1',
                'Common': {
                  'content': {'text': '楼主回复'},
                  'user_info': {
                    'base_info': {
                      'user_id': '42',
                      'user_name': '改名后',
                      'user_avatar':
                          'https://p3.example.test/other/ffffffffffffffffffffffffffffffff.png',
                    },
                    'user_id': '42',
                  },
                },
              },
              {
                'reply_id': 'r3',
                'reply_to_user_info': {
                  'user_info': {
                    'base_info': {'user_id': '42'},
                    'user_id': '#_masked',
                  },
                },
                'Common': {
                  'content': {'text': '回复楼主'},
                  'user_info': {
                    'base_info': {'user_id': '789', 'user_name': '读者丙'},
                    'user_id': '789',
                  },
                },
              },
            ],
          },
        }),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('detail_reply_toggle_c1')));
    await tester.pumpAndSettle();
    expect(find.text('作者赞过'), findsOneWidget);
    expect(find.text('本书作者'), findsOneWidget);
    expect(
      tester.getCenter(find.text('本书作者')).dy,
      closeTo(tester.getCenter(find.text('写书人')).dy, 1),
    );
    expect(find.text('楼主'), findsOneWidget);
    expect(
      tester.getCenter(find.text('楼主')).dy,
      closeTo(tester.getCenter(find.text('改名后')).dy, 1),
    );
    expect(find.textContaining('回复 @写书人', findRichText: true), findsOneWidget);
    expect(find.textContaining('回复 @书友', findRichText: true), findsNWidgets(2));
  });

  testWidgets('折叠书评只在显式展开时显示正文及配图', (tester) async {
    final comment = BookCommentPage.fromPayload(const {
      'data': {
        'comment': [
          {
            'comment_id': 'folded',
            'text': '折叠书评正文',
            'image_url': ['https://example.test/folded-review.jpg'],
            'comment_expand_status': 1,
          },
        ],
      },
    }).comments.single;
    await pump(tester, DetailCommentTile(comment: comment));

    expect(find.text('折叠书评正文'), findsNothing);
    expect(find.byType(CommentImages), findsNothing);
    await tester.tap(find.text('展开折叠评论'));
    await tester.pumpAndSettle();

    expect(find.text('折叠书评正文'), findsOneWidget);
    expect(find.byType(CommentImages), findsOneWidget);
    await tester.tap(find.text('收起评论'));
    await tester.pumpAndSettle();

    expect(find.text('折叠书评正文'), findsNothing);
    expect(find.byType(CommentImages), findsNothing);
  });

  testWidgets('上游回空列表时保留原计数，并给出可重试的失败回执', (tester) async {
    await pump(
      tester,
      DetailCommentTile(
        comment: const BookComment(id: 'c1', text: '书评正文', replyCount: 48),
        replyLoader: (_) async => CommentReplyPage.empty,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('detail_reply_toggle_c1')));
    await tester.pumpAndSettle();

    // 不能把「回复 48」改写成「回复 0」，也不该谎报「暂无回复」。
    expect(find.text('回复 48'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail_reply_error_c1')), findsOneWidget);
    expect(find.text('暂无回复'), findsNothing);
  });
}
