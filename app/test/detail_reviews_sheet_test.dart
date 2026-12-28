import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/detail/detail_reviews.dart';
import 'package:fqapp/widgets/home/home_feed_states.dart';
import 'package:fqapp/widgets/home/home_stream_footer.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:fqapp/widgets/detail/detail_reviews_sheet.dart';

void main() {
  testWidgets('预览和全部书评都以本书账号为准，窄屏大字时不挤掉身份和点赞', (tester) async {
    const page = BookCommentPage(
      comments: [
        BookComment(
          id: '1',
          text: '留言',
          userId: '123',
          userName: '很长很长的名字',
          authorLiked: true,
          score: 10,
        ),
        BookComment(
          id: '2',
          text: '同名',
          userId: '789',
          userName: '很长很长的名字',
          isAuthor: true,
        ),
      ],
    );
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final child in const <Widget>[
      DetailReviews(
        page: page,
        detail: BookDetail(author: BookAuthor(id: '2_123')),
      ),
      DetailReviewsSheet(
        bookId: 'book',
        title: '书名',
        initialComments: page,
        bookAuthorId: '2_123',
      ),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 900),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(body: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('作者赞过'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('原始 JSON：缺 author_info.user_id 时预览与全部书评仍用顶层 author_id 标记本书作者', (
    tester,
  ) async {
    final detail = BookDetail.fromPayload({
      'data': {
        'book_id': 'book-1',
        'book_name': '书名',
        'author': '写书人',
        'author_id': '2_123',
        'author_info': {
          'user_name': '写书人',
          'user_avatar':
              'https://example.test/avatar/0123456789abcdef0123456789abcdef.jpg',
          'can_follow': true,
          'user_title_infos': [
            {'title': 'author_level_5', 'title_text': '作家Lv.5'},
          ],
        },
      },
    });
    expect(detail.author.id, '2_123');
    expect(detail.author.name, '写书人');
    expect(detail.author.title, '作家Lv.5');
    expect(detail.author.canFollow, isTrue);

    final page = BookCommentPage.fromPayload({
      'data': {
        'comment_cnt': 3,
        'score_cnt': 3,
        'comment': [
          {
            'comment_id': 'r1',
            'text': '作者本人的书评',
            'score': 10,
            'user_info': {
              'user_id': '123',
              'user_name': '作者新名',
              'user_avatar':
                  'https://p1.example.test/avatar/0123456789abcdef0123456789abcdef~small.jpg',
            },
            'has_author_digg': true,
          },
          {
            'comment_id': 'r2',
            'text': '同名同头像的其他作者',
            'score': 8,
            'user_info': {
              'user_id': '456',
              'user_name': '写书人',
              'user_avatar':
                  'https://example.test/avatar/0123456789abcdef0123456789abcdef.jpg',
              'is_author': true,
            },
          },
          {
            'comment_id': 'r3',
            'text': '普通读者被作者赞过',
            'score': 8,
            'user_info': {
              'user_id': '789',
              'user_name': '读者丙',
              'user_avatar':
                  'https://example.test/avatar/fedcba9876543210fedcba9876543210.jpg',
            },
            'has_author_digg': true,
          },
        ],
      },
    });
    expect(page.comments.map((comment) => comment.userId), [
      '123',
      '456',
      '789',
    ]);
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final child in <Widget>[
      DetailReviews(page: page, detail: detail),
      DetailReviewsSheet(
        bookId: 'book-1',
        title: detail.title,
        initialComments: page,
        bookAuthorId: detail.author.id,
      ),
    ]) {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
      await tester.pumpAndSettle();
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('作者赞过'), findsNWidgets(2));
      expect(
        tester.getCenter(find.text('本书作者')).dy,
        closeTo(tester.getCenter(find.text('作者新名')).dy, 1),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('原始 JSON：author_info.user_id 优先且 1_ 命名空间不标记本书作者', (tester) async {
    final preferred = BookDetail.fromPayload({
      'data': {
        'book_id': 'book-2',
        'book_name': '书名2',
        'author_id': '2_999',
        'author_info': {'user_id': '2_123', 'user_name': '写书人'},
      },
    });
    expect(preferred.author.id, '2_123');
    final manga = BookDetail.fromPayload({
      'data': {
        'book_id': 'book-3',
        'book_name': '漫画',
        'author_id': '1_123',
        'author_info': {'user_name': '漫画作者'},
      },
    });
    expect(manga.author.id, isEmpty);

    final page = BookCommentPage.fromPayload({
      'data': {
        'comment': [
          {
            'comment_id': 'c1',
            'text': '账号 123 的留言',
            'user_info': {'user_id': '123', 'user_name': '读者甲'},
          },
          {
            'comment_id': 'c2',
            'text': '账号 999 的留言',
            'user_info': {'user_id': '999', 'user_name': '读者乙'},
          },
        ],
      },
    });
    for (final entry in [(preferred, 1), (manga, 0)]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DetailReviews(page: page, detail: entry.$1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('本书作者'), findsNWidgets(entry.$2));
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviewsSheet(
            bookId: 'book-3',
            title: manga.title,
            initialComments: page,
            bookAuthorId: manga.author.id,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('本书作者'), findsNothing);
  });

  for (final card in [false, true]) {
    testWidgets('详情书评预览需要主动展开折叠条目（card: $card）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DetailReviews(
              card: card,
              page: const BookCommentPage(
                comments: [
                  BookComment(
                    id: 'folded-preview',
                    userName: '书友',
                    text: '折叠预览正文',
                    imageUrls: ['https://example.test/folded-preview.jpg'],
                    collapsedByServer: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('折叠预览正文'), findsNothing);
      expect(find.byType(CommentImages), findsNothing);
      await tester.tap(find.text('展开折叠评论'));
      await tester.pumpAndSettle();
      expect(find.text('折叠预览正文'), findsOneWidget);
      expect(find.byType(CommentImages), findsOneWidget);
      await tester.tap(find.text('收起评论'));
      await tester.pumpAndSettle();
      expect(find.text('折叠预览正文'), findsNothing);
      expect(find.byType(CommentImages), findsNothing);
    });
  }

  testWidgets(
    'image-only book reviews display an image without an empty body',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DetailCommentTile(
              comment: BookComment(
                id: 'image-review',
                imageUrls: ['https://example.test/review.jpg'],
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ReaderIllustration), findsOneWidget);
      expect(
        find.byKey(const ValueKey('detail_review_text_image-review')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'DetailReviews limits preview comments to 3 and triggers onOpenAll',
    (tester) async {
      var opened = false;
      final comments = List.generate(
        6,
        (i) => BookComment(
          id: 'c_$i',
          text: '评论内容 $i',
          userName: '读者 $i',
          replyCount: i,
          diggCount: i * 2,
        ),
      );
      final page = BookCommentPage(
        comments: comments,
        totalCount: 42,
        hasMore: true,
        nextOffset: 6,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailReviews(
                page: page,
                bookId: 'test_book',
                onOpenAll: () => opened = true,
              ),
            ),
          ),
        ),
      );

      // 预览只渲染 3 条，用的是紧凑样式（不是弹层里的 DetailCommentTile）。
      expect(find.byType(DetailCommentTile), findsNothing);
      expect(
        find.byKey(const ValueKey('detail_review_text_c_0')),
        findsOneWidget,
      );
      expect(find.text('评论内容 0'), findsOneWidget);
      expect(find.text('评论内容 1'), findsOneWidget);
      expect(find.text('评论内容 2'), findsOneWidget);
      expect(find.text('评论内容 3'), findsNothing);

      // 改版后只保留头部一个「全部」入口，不再在底部重复一个按钮。
      expect(find.text('查看全部 42 条书评'), findsNothing);
      // The ported archive header splits the count (subtitle) from the
      // 「全部」 glass action.
      expect(find.text('42 条'), findsOneWidget);
      expect(find.byKey(const Key('detail_reviews_more')), findsOneWidget);

      await tester.tap(find.byKey(const Key('detail_reviews_more')));
      expect(opened, isTrue);
    },
  );

  testWidgets(
    'DetailReviewsSheet renders comments, pagination, and Lucide icons',
    (tester) async {
      final comments = [
        const BookComment(
          id: 'c_1',
          text: '写的真不错',
          userName: '书友小李',
          replyCount: 2,
          diggCount: 10,
        ),
        const BookComment(
          id: 'c_2',
          text: '第二条书评',
          userName: '书友小张',
          replyCount: 0,
          diggCount: 5,
        ),
      ];

      var loaderCalls = 0;
      final initialPage = BookCommentPage(
        comments: comments,
        totalCount: 3,
        hasMore: true,
        nextOffset: 2,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showDetailReviewsSheet(
                  context,
                  bookId: 'book_123',
                  title: '测试书籍标题',
                  initialComments: initialPage,
                  loader: (offset) async {
                    loaderCalls++;
                    return const BookCommentPage(
                      comments: [
                        BookComment(
                          id: 'c_3',
                          text: '第三条追加书评',
                          userName: '书友小王',
                        ),
                      ],
                      totalCount: 3,
                      hasMore: false,
                    );
                  },
                ),
                child: const Text('打开全部书评'),
              ),
            ),
          ),
        ),
      );

      // Open sheet
      await tester.tap(find.text('打开全部书评'));
      await tester.pumpAndSettle();

      // Verify title and total count
      expect(find.text('全部书评 · 3'), findsOneWidget);
      expect(find.text('测试书籍标题'), findsOneWidget);

      // Verify comments rendered
      expect(find.text('写的真不错'), findsOneWidget);
      expect(find.text('第二条书评'), findsOneWidget);

      // Verify all icons in sheet are flutter_lucide
      for (final icon in tester.widgetList<Icon>(find.byType(Icon))) {
        expect(
          icon.icon?.fontPackage,
          'flutter_lucide',
          reason: 'Icon ${icon.icon} should belong to flutter_lucide',
        );
      }

      // Scroll to bottom or tap "加载更多" to trigger pagination
      final loadMoreFinder = find.text('加载更多');
      if (loadMoreFinder.evaluate().isNotEmpty) {
        await tester.tap(loadMoreFinder);
        await tester.pumpAndSettle();
        expect(loaderCalls, 1);
        expect(find.text('第三条追加书评'), findsOneWidget);
      }
    },
  );

  testWidgets('DetailReviewsSheet handles empty state gracefully', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDetailReviewsSheet(
                context,
                bookId: 'book_empty',
                title: '无评论书籍',
                initialComments: const BookCommentPage(
                  comments: [],
                  totalCount: 0,
                  hasMore: false,
                ),
              ),
              child: const Text('打开空书评'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开空书评'));
    await tester.pumpAndSettle();

    expect(find.text('全部书评'), findsOneWidget);
    expect(find.text('暂无书评'), findsOneWidget);
    // 空态改用共享紧凑态，不再自己拼图标 + 文案。
    expect(find.byType(HomeStateView), findsOneWidget);
  });

  testWidgets('首页评论加载失败走共享错误态，重试后恢复', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDetailReviewsSheet(
                context,
                bookId: 'book_retry',
                title: '重试书籍',
                initialComments: const BookCommentPage(
                  comments: [],
                  totalCount: 0,
                  hasMore: true,
                  nextOffset: 0,
                ),
                loader: (offset) async {
                  calls++;
                  if (calls == 1) throw StateError('offline');
                  return const BookCommentPage(
                    comments: [BookComment(id: 'c1', text: '恢复后的书评')],
                    totalCount: 1,
                    hasMore: false,
                  );
                },
              ),
              child: const Text('打开重试书评'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开重试书评'));
    await tester.pumpAndSettle();

    expect(find.byType(HomeStateView), findsOneWidget);
    expect(find.text('加载书评失败，点击重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('恢复后的书评'), findsOneWidget);
  });

  testWidgets('流尾：还有更多用加载更多，到底用共享 done 文案', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDetailReviewsSheet(
                context,
                bookId: 'book_more',
                title: '分页书籍',
                initialComments: const BookCommentPage(
                  comments: [BookComment(id: 'c1', text: '第一条书评')],
                  totalCount: 2,
                  hasMore: true,
                  nextOffset: 1,
                ),
                loader: (offset) async => const BookCommentPage(
                  comments: [BookComment(id: 'c2', text: '第二条书评')],
                  totalCount: 2,
                  hasMore: false,
                ),
              ),
              child: const Text('打开分页书评'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分页书评'));
    await tester.pumpAndSettle();
    expect(find.text('加载更多'), findsOneWidget);
    expect(find.text('已经到底了'), findsNothing);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(find.text('第二条书评'), findsOneWidget);
    expect(find.byType(HomeStreamFooter), findsOneWidget);
    expect(find.text('已经到底了'), findsOneWidget);
  });

  testWidgets('书评预览与详情行在 authorLiked 为 true 时展示作者赞过胶囊', (tester) async {
    const liked = BookComment(
      id: 'liked_review',
      userName: '铁粉读者',
      text: '写得太棒了',
      score: 10,
      authorLiked: true,
    );
    const plain = BookComment(
      id: 'plain_review',
      userName: '普通读者',
      text: '路过看看',
      score: 8,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                DetailReviews(
                  page: const BookCommentPage(
                    comments: [liked, plain],
                    totalCount: 2,
                    hasMore: false,
                  ),
                  bookId: 'book_liked',
                  onOpenAll: () {},
                ),
                const DetailCommentTile(comment: liked),
                const DetailCommentTile(comment: plain),
              ],
            ),
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('detail_preview_author_liked_liked_review')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('detail_preview_author_liked_plain_review')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('detail_author_liked_badge_liked_review')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('detail_author_liked_badge_plain_review')),
      findsNothing,
    );
    expect(find.text('作者赞过'), findsNWidgets(2));
  });
}
