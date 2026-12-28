import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/text_replacement_rule.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/eink_refresh.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/text_replacement_engine.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';

import 'support/fakes.dart';

/// Upstream chapter markup: paragraph ids live in `<p idx="N">` and the idea
/// list is keyed by exactly those ids.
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

String _refreshLongText(String marker) => [
  '第一章',
  for (var index = 0; index < 80; index++)
    '$marker 第 $index 段：相同长度的正文用于保持来源坐标和阅读进度。',
].join('\n\n');

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 12,
        'infos': [
          {'comment_id': 'a1'},
          {'comment_id': 'a2'},
        ],
      },
      '2': {
        'count': 3,
        'infos': [
          {'comment_id': 'b1'},
        ],
      },
    },
  },
});

class _FailRefreshConversion extends TextReplacementEngine {
  bool fail = false;

  @override
  Future<TextReplacementResult> transform({
    required ChapterContent source,
    required String chapterTitle,
    required TextReplacementSnapshot snapshot,
    TextReplacementCancellation? cancellation,
    TextReplacementContext? context,
    TextReplacementTarget target = TextReplacementTarget.content,
    bool includeTitle = true,
  }) async {
    if (fail) throw StateError('conversion unavailable');
    return TextReplacementResult(
      source: source,
      content: source,
      snapshotRevision: snapshot.revision,
    );
  }
}

void main() {
  tearDownAll(disposeReaderPortTestConfiguration);

  // The reader resolves its preferences through SharedPreferences, which never
  // answers in a widget test unless a mock store is installed first.
  setUp(() {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'paged'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  group('paragraph ids', () {
    test('parses the upstream idx attribute', () {
      final content = parseChapterContent(_html);
      final paragraphs = content.blocks.whereType<ChapterParagraph>().toList();
      // The first block is the chapter-title div, which carries no idx.
      expect(paragraphs.map((p) => p.paraIndex).toList(), [null, 0, 1, 2]);
      expect(paragraphs.first.text, '第一章');
      expect(paragraphs[1].text, '“对不起......”');
      expect(paragraphs.last.paraIndex, 2);
    });

    test('leaves paraIndex null without the attribute', () {
      final content = parseChapterContent('<p>第一段</p><p>第二段</p>');
      final paragraphs = content.blocks.whereType<ChapterParagraph>().toList();
      expect(paragraphs, hasLength(2));
      expect(paragraphs.every((p) => p.paraIndex == null), isTrue);
    });

    test('survives the structured cache round trip', () {
      final original = parseChapterContent(_html);
      final restored = ChapterContent.fromCacheText(original.toCacheText());
      final paragraphs = restored.blocks.whereType<ChapterParagraph>().toList();
      expect(paragraphs.map((p) => p.paraIndex).toList(), [null, 0, 1, 2]);
    });

    test('reads an older cache without ids as null', () {
      const legacy =
          '\u001efqapp:chapter:2\n'
          '{"version":2,"illustrationsChecked":true,"legacyText":"a",'
          '"blocks":[{"type":"text","text":"旧缓存段落"}]}';
      final content = ChapterContent.fromCacheText(legacy);
      final paragraphs = content.blocks.whereType<ChapterParagraph>().toList();
      expect(paragraphs.single.paraIndex, isNull);
      expect(paragraphs.single.text, '旧缓存段落');
    });
  });

  group('ReaderIdeasSheet', () {
    Future<void> pumpSheet(
      WidgetTester tester, {
      required Future<BookCommentPage> Function(ParagraphIdeas, String?) load,
      Future<CommentReplyPage> Function(BookComment comment)? replyLoader,
      Future<CommentReplyPage> Function(BookComment comment, String? cursor)?
      pagedReplyLoader,
      String authorId = '',
      Future<String> Function()? loadAuthorId,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.light,
              loadComments: load,
              replyLoader: replyLoader,
              pagedReplyLoader: pagedReplyLoader,
              authorId: authorId,
              loadAuthorId: loadAuthorId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows paragraph images and opens the zoomable viewer', (
      tester,
    ) async {
      final page = parseParagraphComments({
        'data': {
          'data_list': [
            {
              'comment': {
                'common': {
                  'content': {
                    'text': '带图评论',
                    'image_data_list': {
                      'image_data': [
                        {'web_url': 'https://example.test/comment.jpg'},
                      ],
                    },
                  },
                },
              },
            },
          ],
        },
      });
      await pumpSheet(tester, load: (_, _) async => page);
      expect(find.text('带图评论'), findsOneWidget);
      expect(find.byType(ReaderIllustration), findsOneWidget);
      await tester.tap(find.byType(ReaderIllustration));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byTooltip('关闭插图'));
      await tester.pumpAndSettle();
      expect(find.text('带图评论'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the selected count above a direct comment list', (
      tester,
    ) async {
      await pumpSheet(tester, load: (_, _) async => const BookCommentPage());
      expect(find.text('12条评论'), findsOneWidget);
      expect(find.text('共 15 条 · 2 段'), findsNothing);
      expect(find.text('全部'), findsNothing);
      expect(find.text('最新'), findsNothing);
      expect(find.text('第 1 段 · 12'), findsNothing);
      expect(find.text('“对不起......”'), findsNothing);
      // 空态现在是一整块插画区（D8），文案随官方改成「这里缺个灵魂评论」。
      expect(find.byKey(const Key('reader-ideas-empty')), findsOneWidget);
    });

    testWidgets('opens on the first paragraph and shows its comments', (
      tester,
    ) async {
      final requested = <int>[];
      await pumpSheet(
        tester,
        load: (paragraph, _) async {
          requested.add(paragraph.paraIndex);
          return BookCommentPage(
            comments: [
              BookComment(
                id: 'a1',
                text: '这段太真实了',
                userName: '读者甲',
                diggCount: 4,
                replyCount: 2,
                createdAt: DateTime(2024, 2, 29),
              ),
            ],
          );
        },
      );
      // The official panel is a single paragraph's list, so the selected one
      // loads as soon as it opens rather than waiting for a tap.
      expect(requested, [0]);
      expect(find.text('这段太真实了'), findsOneWidget);
      expect(find.text('读者甲'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(find.text('回复 2'), findsOneWidget);
      expect(find.text('2024-02-29'), findsOneWidget);
      // The date stays below the body; the expandable reply affordance is on
      // its own row below the metadata line.
      expect(
        tester.getTopLeft(find.text('2024-02-29')).dy,
        greaterThan(tester.getBottomLeft(find.text('这段太真实了')).dy),
      );
      expect(
        tester.getTopLeft(find.text('回复 2')).dy,
        greaterThan(tester.getTopLeft(find.text('2024-02-29')).dy),
      );
    });

    testWidgets('点「回复 N」就地展开回复，再点收起（issue #95）', (tester) async {
      var loads = 0;
      final page = CommentReplyPage(
        totalCount: 2,
        replies: [
          CommentReply(
            id: 'r1',
            text: '同感',
            userName: '读者乙',
            createdAt: DateTime(2024, 3, 1),
          ),
          CommentReply(
            id: 'r2',
            text: '我也这么想',
            userName: '读者丙',
            createdAt: DateTime(2024, 3, 2),
          ),
        ],
      );
      await pumpSheet(
        tester,
        load: (_, _) async => BookCommentPage(
          comments: [
            BookComment(
              id: 'a1',
              text: '这段太真实了',
              userName: '读者甲',
              replyCount: 2,
              createdAt: DateTime(2024, 2, 29),
            ),
          ],
        ),
        replyLoader: (_) async {
          loads++;
          return page;
        },
      );

      // 展开前：官方 b9g「展开%d条回复」，只有计数没有正文。
      expect(find.text('展开 2 条回复'), findsOneWidget);
      expect(find.text('同感'), findsNothing);

      await tester.tap(find.text('展开 2 条回复'));
      await tester.pumpAndSettle();
      expect(loads, 1);
      expect(find.textContaining('同感', findRichText: true), findsOneWidget);
      expect(find.textContaining('我也这么想', findRichText: true), findsOneWidget);
      // 展开后：官方 b9i「收起」。
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('展开 2 条回复'), findsNothing);

      // 再点收起，回到可展开态且不重复请求。
      await tester.tap(find.text('收起'));
      await tester.pumpAndSettle();
      expect(loads, 1);
      expect(find.text('展开 2 条回复'), findsOneWidget);
      expect(find.textContaining('同感', findRichText: true), findsNothing);
      await tester.tap(find.text('展开 2 条回复'));
      await tester.pumpAndSettle();
      expect(find.textContaining('同感', findRichText: true), findsOneWidget);
      expect(loads, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同一页的 user_id_str 都是作者账号时，仍按发言人区分身份和点赞', (tester) async {
      final raw = <Map<String, dynamic>>[
        {'user_name': '读者甲', 'user_id': '#_readerA'},
        {'user_name': '读者乙', 'user_id': 456},
        {'user_name': '信息缺失'},
        {'user_name': '写书人', 'user_id': '123'},
      ];
      final page = parseParagraphComments({
        'data': {
          'data_list': [
            for (var i = 0; i < raw.length; i++)
              {
                'comment': {
                  'comment_id': '$i',
                  'common': {
                    'user_info': {
                      'base_info': {...raw[i], 'user_id_str': '123'},
                      'user_tag': {'is_author': i == 1},
                    },
                    'content': {'text': '段评$i'},
                  },
                  if (i == 0) 'user_action': {'author_digg_time': 1},
                },
              },
          ],
        },
      });
      await pumpSheet(tester, authorId: '2_123', load: (_, _) async => page);
      expect(find.text('作者'), findsNothing);
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('作者赞过'), findsOneWidget);
      expect(page.comments.map((c) => c.userId), [
        '#_readerA',
        '456',
        '',
        '123',
      ]);
      expect(
        tester.getCenter(find.text('本书作者')).dy,
        closeTo(tester.getCenter(find.text('写书人')).dy, 1),
      );
      expect(
        tester.getCenter(find.text('作者赞过')).dy,
        closeTo(tester.getCenter(find.text('读者甲')).dy, 1),
      );
    });

    testWidgets('楼中楼按回复人标注本书作者和楼主，不能用昵称或回复对象代替', (tester) async {
      await pumpSheet(
        tester,
        authorId: '2_123',
        load: (_, _) async => const BookCommentPage(
          comments: [
            BookComment(
              id: 'a1',
              text: '正文',
              userId: '42',
              userName: '小树',
              replyCount: 3,
            ),
          ],
        ),
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(id: 'r1', userId: '99', userName: '小树', text: '同名'),
            CommentReply(
              id: 'r2',
              userId: '123',
              userName: '写书人',
              text: '解答',
              replyToUserId: '42',
            ),
            CommentReply(
              id: 'r3',
              userId: '42',
              userName: '改名后',
              text: '收到',
              replyToReplyId: 'r2',
            ),
          ],
        ),
      );
      expect(find.text('楼主'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();
      for (final pair in {'本书作者': '写书人', '楼主': '改名后'}.entries) {
        expect(find.text(pair.key), findsOneWidget);
        expect(
          tester.getCenter(find.text(pair.key)).dy,
          closeTo(tester.getCenter(find.text(pair.value)).dy, 1),
        );
      }
      expect(
        find.textContaining('回复 @写书人', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('本书作者在自己段评下回复时并排显示本书作者与楼主，且兼容 2_ 前缀', (tester) async {
      await pumpSheet(
        tester,
        authorId: '2_123',
        load: (_, _) async => const BookCommentPage(
          comments: [
            BookComment(
              id: 'a1',
              text: '作者段评',
              userId: '2_123',
              userName: '写书人',
              replyCount: 2,
            ),
          ],
        ),
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(
              id: 'r1',
              userId: '123',
              userName: '写书人',
              text: '第一条补充',
            ),
            CommentReply(
              id: 'r2',
              userId: '2_123',
              userName: '写书人',
              text: '第二条补充',
            ),
          ],
        ),
      );
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('楼主'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();
      expect(find.text('本书作者'), findsNWidgets(3));
      expect(find.text('楼主'), findsNWidgets(2));
      final firstReplyAuthor = tester.getTopLeft(find.text('本书作者').at(1));
      final firstReplyOwner = tester.getTopLeft(find.text('楼主').first);
      expect(firstReplyAuthor.dy, closeTo(firstReplyOwner.dy, 1));
      expect(firstReplyAuthor.dx, lessThan(firstReplyOwner.dx));
      expect(tester.takeException(), isNull);
    });

    testWidgets('作者标记只跟随本书作者账号', (tester) async {
      await pumpSheet(
        tester,
        authorId: '2_123',
        load: (_, _) async => const BookCommentPage(
          comments: [
            BookComment(id: 'a1', text: '作者留言', userId: '123'),
            BookComment(
              id: 'a2',
              text: '其他作品的作者留言',
              userId: '456',
              isAuthor: true,
            ),
          ],
        ),
      );
      expect(find.text('本书作者'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('本书作者')).dy,
        lessThan(tester.getTopLeft(find.text('作者留言')).dy),
      );
    });

    testWidgets('原始 JSON：详情缺 author_info.user_id 时，段评用顶层 author_id 标注本书作者与作者赞过', (
      tester,
    ) async {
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
      expect(detail.author.name, '写书人');
      final page = parseParagraphComments({
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'a1',
                'common': {
                  'content': {'text': '作者段评'},
                  'user_info': {
                    'base_info': {
                      'user_id': '123',
                      'user_name': '作者新名',
                      'user_avatar':
                          'https://p1.example.test/avatar/0123456789abcdef0123456789abcdef~small.jpg',
                    },
                    'user_id': '123',
                    'user_tag': {'is_author': false},
                  },
                },
                'user_action': {'author_digg_time': 1},
              },
            },
            {
              'comment': {
                'comment_id': 'a2',
                'common': {
                  'content': {'text': '同名其他作者'},
                  'user_info': {
                    'base_info': {
                      'user_id': '456',
                      'user_name': '写书人',
                      'user_avatar':
                          'https://p1.example.test/avatar/0123456789abcdef0123456789abcdef~small.jpg',
                    },
                    'user_id': '456',
                    'user_tag': {'is_author': true},
                  },
                },
              },
            },
          ],
        },
      });
      await pumpSheet(
        tester,
        authorId: detail.author.id,
        load: (_, _) async => page,
      );
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('作者赞过'), findsOneWidget);
      expect(
        tester.getCenter(find.text('本书作者')).dy,
        closeTo(tester.getCenter(find.text('作者新名')).dy, 1),
      );
      expect(
        tester.getCenter(find.text('作者赞过')).dy,
        closeTo(tester.getCenter(find.text('作者新名')).dy, 1),
      );
      expect(find.text('作者'), findsNothing);
    });

    testWidgets('原始 JSON：主评论内层掩码由外层数字账号补全，只有改名的真实楼主被标注', (tester) async {
      const asset = '0123456789abcdef0123456789abcdef';
      final page = parseParagraphComments({
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'a1',
                'common': {
                  'content': {'text': '主评论'},
                  'user_info': {
                    'base_info': {
                      'user_id': '#_masked',
                      'user_name': '林',
                      'user_avatar':
                          'https://p1.example.test/avatar/$asset~small.jpeg?x=1',
                    },
                    'user_id': 123,
                  },
                },
                'stat': {'reply_count': 2},
              },
            },
          ],
        },
      });
      expect(page.comments.single.userId, '123');
      final replies = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': 'r456',
              'Common': {
                'content': {'text': '冒充楼主'},
                'user_info': {
                  'base_info': {
                    'user_id': '456',
                    'user_name': '林',
                    'user_avatar':
                        'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
                  },
                  'user_id': '456',
                },
              },
            },
            {
              'reply_id': 'r123',
              'Common': {
                'content': {'text': '真实楼主'},
                'user_info': {
                  'base_info': {
                    'user_id': '123',
                    'user_name': '改名后',
                    'user_avatar':
                        'https://p3.example.test/other/ffffffffffffffffffffffffffffffff.png',
                  },
                  'user_id': 123,
                },
              },
            },
          ],
        },
      });
      await pumpSheet(
        tester,
        authorId: '2_900',
        load: (_, _) async => page,
        replyLoader: (_) async => replies,
      );
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();
      expect(find.text('楼主'), findsOneWidget);
      expect(
        tester.getCenter(find.text('楼主')).dy,
        closeTo(tester.getCenter(find.text('改名后')).dy, 1),
      );
      expect(find.textContaining('冒充楼主', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('原始 JSON：作者在自己的段评下回复时并排显示本书作者与楼主', (tester) async {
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
      final page = parseParagraphComments({
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'a1',
                'common': {
                  'content': {'text': '作者自己的段评'},
                  'user_info': {
                    'base_info': {
                      'user_id': '123',
                      'user_name': '写书人',
                      'user_avatar':
                          'https://p1.example.test/avatar/$asset~small.jpg',
                    },
                    'user_id': '123',
                  },
                },
                'stat': {'reply_count': 1},
              },
            },
          ],
        },
      });
      final replies = CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': 'r1',
              'Common': {
                'content': {'text': '作者回复自己'},
                'user_info': {
                  'base_info': {
                    'user_id': '2_123',
                    'user_name': '写书人新名',
                    'user_avatar':
                        'https://p2.example.test/avatar/$asset~large.jpg',
                  },
                  'user_id': '123',
                },
              },
            },
          ],
        },
      });
      await pumpSheet(
        tester,
        authorId: detail.author.id,
        load: (_, _) async => page,
        replyLoader: (_) async => replies,
      );
      expect(find.text('本书作者'), findsOneWidget);
      expect(find.text('楼主'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();
      expect(find.text('本书作者'), findsNWidgets(2));
      expect(find.text('楼主'), findsOneWidget);
      final replyAuthor = tester.getTopLeft(find.text('本书作者').at(1));
      final replyOwner = tester.getTopLeft(find.text('楼主').first);
      expect(replyAuthor.dy, closeTo(replyOwner.dy, 1));
      expect(replyAuthor.dx, lessThan(replyOwner.dx));
      expect(tester.takeException(), isNull);
    });

    testWidgets('跨页出现多个同名同头像候选账号时撤销楼主的推断标签', (tester) async {
      const asset = '0123456789abcdef0123456789abcdef';
      final page = parseParagraphComments({
        'code': 0,
        'data': {
          'data_list': [
            {
              'comment': {
                'comment_id': 'a1',
                'common': {
                  'content': {'text': '仅掩码主评论'},
                  'user_info': {
                    'base_info': {
                      'user_id': '#_masked',
                      'user_name': '林',
                      'user_avatar':
                          'https://p1.example.test/avatar/$asset~small.jpeg?x=1',
                    },
                  },
                },
                'stat': {'reply_count': 2},
              },
            },
          ],
        },
      });
      CommentReplyPage replyPage(
        String id,
        String userId, {
        required bool hasMore,
        String cursor = '',
      }) => CommentReplyPage.fromPayload({
        'code': 0,
        'data': {
          'reply_list': [
            {
              'reply_id': id,
              'Common': {
                'content': {'text': '第 $id 条回复'},
                'user_info': {
                  'base_info': {
                    'user_id': userId,
                    'user_name': '林',
                    'user_avatar':
                        'https://p2.example.test/avatar/$asset~large.jpeg?x=2',
                  },
                  'user_id': userId,
                },
              },
            },
          ],
          'comment_list_info': {
            'cursor': cursor,
            'has_more': hasMore,
            'total': 2,
          },
        },
      });
      await pumpSheet(
        tester,
        authorId: '2_900',
        load: (_, _) async => page,
        pagedReplyLoader: (_, cursor) async => cursor == null
            ? replyPage('r1', '456', hasMore: true, cursor: 'page-2')
            : replyPage('r2', '789', hasMore: false),
      );
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();
      expect(find.text('楼主'), findsOneWidget);
      expect(
        find.textContaining('第 r1 条回复', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader_reply_more_a1')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('第 r2 条回复', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('楼主'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手动加载抛异常时保留重试入口，再点可看到回复', (tester) async {
      var attempts = 0;
      await pumpSheet(
        tester,
        load: (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'a1', text: '正文', replyCount: 2)],
        ),
        replyLoader: (_) async => ++attempts == 1
            ? throw StateError('temporary request failure')
            : const CommentReplyPage(
                replies: [CommentReply(id: 'r1', text: '重新加载的回复')],
              ),
      );
      final toggle = find.text('展开 2 条回复');
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final retry = find.text('回复加载失败，点击重试');
      expect(retry, findsOneWidget);
      expect(toggle, findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(retry, findsNothing);
      expect(
        find.textContaining('重新加载的回复', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('收起'), findsOneWidget);
    });

    testWidgets('没有 replyLoader 时回复计数只读，不出现可点控件', (tester) async {
      await pumpSheet(
        tester,
        load: (_, _) async => BookCommentPage(
          comments: [
            BookComment(
              id: 'a1',
              text: '只读',
              userName: '读者甲',
              replyCount: 2,
              createdAt: DateTime(2024, 2, 29),
            ),
          ],
        ),
      );
      expect(find.text('回复 2'), findsOneWidget);
      // 离线调用方拿不到只有失败可能的控件。
      expect(
        find.byKey(const ValueKey('reader_reply_toggle_a1')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('无二级评论时不出现回复入口，也不显示暂无回复（issue #173）', (tester) async {
      var loads = 0;
      await pumpSheet(
        tester,
        load: (_, _) async => BookCommentPage(
          comments: [
            BookComment(
              id: 'a1',
              text: '没有回复的评论',
              userName: '读者甲',
              createdAt: DateTime(2024, 2, 29),
            ),
          ],
        ),
        replyLoader: (_) async {
          loads++;
          return CommentReplyPage.empty;
        },
      );

      expect(find.text('没有回复的评论'), findsOneWidget);
      expect(find.text('展开 0 条回复'), findsNothing);
      expect(find.text('回复'), findsNothing);
      expect(
        find.byKey(const ValueKey('reader_reply_toggle_a1')),
        findsNothing,
      );
      expect(find.text('暂无回复'), findsNothing);
      // 没有可点的 0 回复入口，自然也没有发出请求。
      expect(loads, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('展开的回复显示头像与配图（issue #179）', (tester) async {
      await pumpSheet(
        tester,
        load: (_, _) async => BookCommentPage(
          comments: [BookComment(id: 'a1', text: '这段太真实了', replyCount: 2)],
        ),
        replyLoader: (_) async => const CommentReplyPage(
          replies: [
            CommentReply(
              id: 'r1',
              text: '配图回复',
              userName: '读者乙',
              imageUrls: ['https://example.test/reply.jpg'],
            ),
            // 纯图回复：没有正文也要显示配图，且不多出空行。
            CommentReply(
              id: 'r2',
              userName: '读者丙',
              imageUrls: ['https://example.test/only.jpg'],
            ),
          ],
          totalCount: 2,
        ),
      );
      // 父评论本身无配图。
      expect(find.byType(ReaderIllustration), findsNothing);

      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_a1')));
      await tester.pumpAndSettle();

      expect(find.textContaining('配图回复', findRichText: true), findsOneWidget);
      expect(find.byType(ReaderIllustration), findsNWidgets(2));
      for (final id in ['r1', 'r2']) {
        final avatar = find.byKey(ValueKey('reader_reply_avatar_$id'));
        expect(avatar, findsOneWidget);
        // 无头像地址时退回占位图标。
        expect(
          find.descendant(of: avatar, matching: find.byType(Icon)),
          findsOneWidget,
        );
      }
      // 名字要显示，且后面不能跟着空行。
      expect(find.textContaining('读者丙', findRichText: true), findsOneWidget);
      expect(find.textContaining('读者丙\n', findRichText: true), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('评论正文里的表情令牌渲染成图片（issue #173）', (tester) async {
      await pumpSheet(
        tester,
        load: (_, _) async => BookCommentPage(
          comments: [BookComment(id: 'a1', text: '这段[微笑]太真实了')],
        ),
      );

      expect(find.text('[微笑]'), findsNothing);
      expect(find.text('这段[微笑]太真实了'), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('opens on the tapped paragraph', (tester) async {
      final requested = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: _ideas(),
              preset: ReaderThemePreset.light,
              initialParaIndex: 2,
              loadComments: (paragraph, _) async {
                requested.add(paragraph.paraIndex);
                return const BookCommentPage();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requested, [2]);
      expect(find.text('3条评论'), findsOneWidget);
    });

    testWidgets(
      'keeps upstream order and shows the total rather than page size',
      (tester) async {
        final requested = <int>[];
        await pumpSheet(
          tester,
          load: (paragraph, _) async {
            requested.add(paragraph.paraIndex);
            return BookCommentPage(
              totalCount: 522,
              comments: [
                BookComment(
                  id: 'old',
                  text: '较早的评论',
                  createdAt: DateTime(2026, 1, 1),
                ),
                BookComment(
                  id: 'new',
                  text: '最新的评论',
                  createdAt: DateTime(2026, 9, 1),
                ),
              ],
            );
          },
        );
        expect(requested, [0]);
        expect(find.text('522条评论'), findsOneWidget);
        final newest = tester.getTopLeft(find.text('最新的评论')).dy;
        final older = tester.getTopLeft(find.text('较早的评论')).dy;
        expect(older, lessThan(newest));
      },
    );

    testWidgets('retries a failed load for the same paragraph', (tester) async {
      final requested = <int>[];
      await pumpSheet(
        tester,
        load: (paragraph, _) async {
          requested.add(paragraph.paraIndex);
          if (requested.length == 1) throw StateError('offline');
          return const BookCommentPage(
            comments: [BookComment(id: 'retry', text: '重新加载的评论')],
          );
        },
      );
      await tester.pumpAndSettle();
      expect(find.text('评论加载失败'), findsOneWidget);
      expect(find.text('12条评论'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(requested, [0, 0]);
      expect(find.text('重新加载的评论'), findsOneWidget);
      expect(find.text('评论加载失败'), findsNothing);
    });

    testWidgets('failed load shows real error and retry recovers', (
      tester,
    ) async {
      var calls = 0;
      await pumpSheet(
        tester,
        load: (paragraph, _) async {
          calls++;
          if (calls == 1) {
            throw const ApiException('未知异常', upstreamCode: 110001);
          }
          return const BookCommentPage(
            comments: [BookComment(id: 'ok', text: '重试恢复的段评')],
            totalCount: 1,
          );
        },
      );
      expect(find.text('评论加载失败'), findsOneWidget);
      expect(find.text('未知异常（错误码 110001）'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('重试恢复的段评'), findsOneWidget);
      expect(find.text('评论加载失败'), findsNothing);
    });

    testWidgets('pages in more comments as the list reaches the bottom', (
      tester,
    ) async {
      final cursors = <String?>[];
      final firstPage = BookCommentPage(
        comments: [
          for (var i = 0; i < 30; i++) BookComment(id: 'p1-$i', text: '第一页 $i'),
        ],
        totalCount: 35,
        hasMore: true,
        nextOffset: 20,
      );
      await pumpSheet(
        tester,
        load: (paragraph, cursor) async {
          cursors.add(cursor);
          if (cursor == null) return firstPage;
          return const BookCommentPage(
            comments: [BookComment(id: 'p2', text: '第二页的唯一评论')],
            totalCount: 35,
            nextOffset: 40,
          );
        },
      );
      await tester.pumpAndSettle();
      expect(cursors, [null]);
      expect(find.text('第二页的唯一评论'), findsNothing);

      await tester.drag(
        find.byKey(const Key('reader-ideas-comments')),
        const Offset(0, -3000),
      );
      await tester.pumpAndSettle();
      expect(cursors, [null, '20']);
      expect(find.text('第二页的唯一评论'), findsOneWidget);

      // Exhausted: scrolling further issues no more requests.
      await tester.drag(
        find.byKey(const Key('reader-ideas-comments')),
        const Offset(0, -3000),
      );
      await tester.pumpAndSettle();
      expect(cursors, [null, '20']);
    });

    testWidgets('a failed next page offers a retry that appends', (
      tester,
    ) async {
      var allowSecondPage = false;
      final firstPage = BookCommentPage(
        comments: [
          for (var i = 0; i < 30; i++) BookComment(id: 'p1-$i', text: '第一页 $i'),
        ],
        totalCount: 31,
        hasMore: true,
        nextOffset: 20,
      );
      await pumpSheet(
        tester,
        load: (paragraph, cursor) async {
          if (cursor == null) return firstPage;
          // Fails until the test allows it, so the auto-retry that further
          // scroll events trigger cannot heal the list before the tap.
          if (!allowSecondPage) throw StateError('offline');
          return const BookCommentPage(
            comments: [BookComment(id: 'p2', text: '重试后的第二页')],
            nextOffset: 40,
          );
        },
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const Key('reader-ideas-comments')),
        const Offset(0, -3000),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载失败，点击重试'), findsOneWidget);
      expect(find.text('重试后的第二页'), findsNothing);

      allowSecondPage = true;
      await tester.tap(find.text('加载失败，点击重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试后的第二页'), findsOneWidget);
    });

    testWidgets('a short first page waits for explicit loading', (
      tester,
    ) async {
      final cursors = <String?>[];
      await pumpSheet(
        tester,
        load: (paragraph, cursor) async {
          cursors.add(cursor);
          if (cursor == null) {
            return const BookCommentPage(
              comments: [BookComment(id: 'p1', text: '只有一条的第一页')],
              totalCount: 2,
              hasMore: true,
              nextOffset: 20,
            );
          }
          return const BookCommentPage(
            comments: [BookComment(id: 'p2', text: '补进来的第二条')],
            totalCount: 2,
            nextOffset: 40,
          );
        },
      );
      await tester.pumpAndSettle();
      expect(cursors, [null]);
      expect(find.text('补进来的第二条'), findsNothing);
      await tester.tap(find.text('加载更多评论'));
      await tester.pumpAndSettle();
      expect(cursors, [null, '20']);
      expect(find.text('只有一条的第一页'), findsOneWidget);
      expect(find.text('补进来的第二条'), findsOneWidget);
    });

    testWidgets('says so when the chapter has no ideas', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: ChapterIdeas.empty,
              preset: ReaderThemePreset.light,
              loadComments: (_, _) async => const BookCommentPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-ideas-empty')), findsOneWidget);
      expect(find.text('0条评论'), findsOneWidget);
    });
  });

  group('ReaderPage ideas', () {
    Future<void> pumpReader(
      WidgetTester tester, {
      required ChapterIdeasLoader ideasLoader,
      ParagraphCommentResolver? commentResolver,
      List<Chapter>? chapters,
      MemoryChapterCache? chapterCache,
      Future<String> Function(Chapter)? chapterLoader,
      MemoryReaderStore? readerStore,
      bool localOnly = false,
      bool? canRefreshChapter,
      String bookId = 'book',
      TextReplacementEngine? replacementEngine,
    }) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ReaderPage(
            bookId: bookId,
            title: '测试书',
            chapters: chapters ?? _chapters,
            startIndex: 0,
            localOnly: localOnly,
            canRefreshChapter: canRefreshChapter,
            replacementEngine: replacementEngine,
            readerStore: readerStore ?? MemoryReaderStore(),
            // Injected so the reader neither touches Hive nor (per the offline
            // rule) fetches ideas on its own.
            chapterCache: chapterCache ?? MemoryChapterCache(),
            chapterLoader:
                chapterLoader ??
                (_) async => parseChapterContent(_html).toCacheText(),
            ideasLoader: ideasLoader,
            commentResolver: commentResolver,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
    }

    Future<void> openControls(WidgetTester tester) async {
      await tester.tapAt(const Offset(200, 400));
      await tester.pumpAndSettle();
    }

    testWidgets('opens the sheet from the in-text bubble', (tester) async {
      final resolved = <String>[];
      await pumpReader(
        tester,
        ideasLoader: (_) async => _ideas(),
        commentResolver: (itemId, paragraph, _) async {
          resolved.add('$itemId:${paragraph.paraIndex}');
          return const BookCommentPage(
            comments: [BookComment(id: 'a1', text: '第一段的段评')],
          );
        },
      );
      // The in-text bubble is the only entry point now; the menu row was
      // removed once bubbles carried the same information.
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('12条评论'), findsOneWidget);
      expect(resolved, ['c1:0']);
      expect(find.text('第一段的段评'), findsOneWidget);
      final panel = tester.getRect(find.byType(BottomSheet));
      // The reference leaves roughly the upper third of the reader visible.
      expect(panel.top, inInclusiveRange(230, 270));
      expect(
        tester.getCenter(find.byKey(const Key('reader-ideas-title'))).dx,
        closeTo(200, 1),
      );
      await tester.tap(find.byKey(const Key('reader-ideas-close')));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderIdeasSheet), findsNothing);
      expect(find.byType(ReaderPage), findsOneWidget);
    });

    testWidgets('reopening the sheet reuses the first page', (tester) async {
      var resolved = 0;
      await pumpReader(
        tester,
        ideasLoader: (_) async => _ideas(),
        commentResolver: (itemId, paragraph, _) async {
          resolved++;
          return const BookCommentPage(
            comments: [BookComment(id: 'a1', text: '第一段的段评')],
          );
        },
      );
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('第一段的段评'), findsOneWidget);
      await tester.tap(find.byKey(const Key('reader-ideas-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('第一段的段评'), findsOneWidget);
      expect(resolved, 1);
    });

    testWidgets('an empty first page is not cached as if it were final', (
      tester,
    ) async {
      var resolved = 0;
      await pumpReader(
        tester,
        ideasLoader: (_) async => _ideas(),
        commentResolver: (itemId, paragraph, _) async {
          resolved++;
          return resolved == 1
              ? const BookCommentPage()
              : const BookCommentPage(
                  comments: [BookComment(id: 'a2', text: '第二次加载的段评')],
                );
        },
      );
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-ideas-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(resolved, 2);
      expect(find.text('第二次加载的段评'), findsOneWidget);
    });

    testWidgets('long-pressing a commented paragraph offers 段评', (
      tester,
    ) async {
      final resolved = <String>[];
      await pumpReader(
        tester,
        ideasLoader: (_) async => _ideas(),
        commentResolver: (itemId, paragraph, _) async {
          resolved.add('$itemId:${paragraph.paraIndex}');
          return const BookCommentPage(
            comments: [BookComment(id: 'a1', text: '第一段的段评')],
          );
        },
      );
      final paragraph = find.byKey(const ValueKey('reader-paragraph-0'));
      await tester.ensureVisible(paragraph);
      await tester.pumpAndSettle();
      await tester.longPress(paragraph);
      await tester.pumpAndSettle();

      // The bubble stays the primary entry; this one covers paragraphs whose
      // bubble the reader is not drawing (long press 命中段落 → para_index).
      expect(find.byKey(const ValueKey('reader-action-ideas')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-action-ideas')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-action-ideas')));
      await tester.pumpAndSettle();

      expect(resolved, ['c1:0']);
      expect(find.text('第一段的段评'), findsOneWidget);
    });

    testWidgets('a paragraph without ideas gets no 段评 action', (tester) async {
      await pumpReader(tester, ideasLoader: (_) async => _ideas());
      final paragraph = find.byKey(const ValueKey('reader-paragraph-1'));
      await tester.ensureVisible(paragraph);
      await tester.pumpAndSettle();
      await tester.longPress(paragraph);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('reader-action-ideas')), findsNothing);
      expect(find.byKey(const ValueKey('reader-action-copy')), findsOneWidget);
    });

    testWidgets('closing the sheet in e-ink mode does not blank the page', (
      tester,
    ) async {
      // #172: on devices without the vendor EPD channel the sheet-close
      // refresh used to fall back to the software white flash, blanking the
      // body behind the closing sheet. E-ink sheet close must never flash.
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = false);
      final flash = EinkRefreshService.instance.flashRequest;
      final before = flash.value;
      await pumpReader(
        tester,
        ideasLoader: (_) async => _ideas(),
        commentResolver: (_, _, _) async => const BookCommentPage(),
      );
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('12条评论'), findsOneWidget);
      await tester.tap(find.byKey(const Key('reader-ideas-close')));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderIdeasSheet), findsNothing);
      expect(flash.value, before);
    });

    testWidgets('the control menu has no ideas entry any more', (tester) async {
      await pumpReader(tester, ideasLoader: (_) async => ChapterIdeas.empty);
      await openControls(tester);
      // Bubbles replaced the menu row; the primary actions remain.
      expect(find.text('段评'), findsNothing);
      expect(find.text('目录'), findsOneWidget);
      // 缓存挪进了顶栏「更多阅读操作」菜单。
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reader-cache')), findsOneWidget);
    });

    testWidgets('a failed idea load leaves the reader usable', (tester) async {
      await pumpReader(
        tester,
        ideasLoader: (_) async => throw StateError('offline'),
      );
      await openControls(tester);
      expect(find.text('段评'), findsNothing);
      expect(tester.takeException(), isNull);
      // The primary actions stay available.
      expect(find.text('目录'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reader-cache')), findsOneWidget);
    });

    Future<void> tapRefreshChapter(
      WidgetTester tester, {
      void Function()? beforeTap,
    }) async {
      await tester.tapAt(const Offset(200, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await tester.pumpAndSettle();
      beforeTap?.call();
      await tester.tap(find.byKey(const ValueKey('reader-refresh-chapter')));
      await tester.pump();
    }

    ChapterContent cacheText(String text) =>
        ChapterContent.fromPlainText(text, illustrationsChecked: true);

    testWidgets('refreshes current online chapter and preserves pinned cache', (
      tester,
    ) async {
      final cache = MemoryChapterCache();
      final oldText = _refreshLongText('旧内容');
      final newText = _refreshLongText('新内容');
      cache.content['book'] = {'c1': cacheText(oldText).toCacheText()};
      cache.pinned['book'] = {'c1'};
      final readerStore = MemoryReaderStore(
        entry: {
          'id': 'book',
          'kind': 'book',
          'chapterId': 'c1',
          'positionVersion': 2,
          'textOffset': 360,
        },
      );
      var chapterFetches = 0;
      await pumpReader(
        tester,
        ideasLoader: (_) async => ChapterIdeas.empty,
        chapterCache: cache,
        readerStore: readerStore,
        chapterLoader: (chapter) async {
          if (chapter.itemId == 'c1') chapterFetches++;
          return cacheText(newText).toCacheText();
        },
      );

      final oldOffset = readerStore.entry!['textOffset'] as int;
      final earlierFetches = chapterFetches;
      await tapRefreshChapter(tester);
      await pumpReaderAndSettle(tester);
      expect(chapterFetches, earlierFetches + 1);
      expect(
        cacheText(cache.content['book']!['c1']!).legacyText,
        contains('新内容 第 20 段'),
      );
      expect(cache.pinned['book'], contains('c1'));
      expect(
        readerStore.entry!['textOffset'],
        closeTo(oldOffset, 20),
        reason: '正文更新继续保存原来的 source offset',
      );
      expect(
        find.textContaining('新内容 第 20 段', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('本章已刷新'), findsOneWidget);
    });

    testWidgets('failed refresh keeps visible and cached chapter text', (
      tester,
    ) async {
      final cache = MemoryChapterCache();
      final old = cacheText(_refreshLongText('旧内容')).toCacheText();
      cache.content['book'] = {'c1': old};
      final readerStore = MemoryReaderStore(
        entry: {
          'id': 'book',
          'kind': 'book',
          'chapterId': 'c1',
          'positionVersion': 2,
          'textOffset': 300,
        },
      );
      await pumpReader(
        tester,
        ideasLoader: (_) async => ChapterIdeas.empty,
        chapterCache: cache,
        readerStore: readerStore,
        chapterLoader: (_) async => throw StateError('offline'),
      );

      final progressBefore = Map<String, dynamic>.of(readerStore.entry!);
      await tapRefreshChapter(tester);
      await pumpReaderAndSettle(tester);
      expect(cache.content['book']!['c1'], old);
      expect(
        find.textContaining('旧内容 第 20 段', findRichText: true),
        findsOneWidget,
      );
      expect(readerStore.entry, progressBefore);
      expect(find.text('刷新本章失败，已保留原文和阅读进度'), findsOneWidget);
    });

    testWidgets('refresh conversion failure preserves old body and cache', (
      tester,
    ) async {
      final cache = MemoryChapterCache();
      final old = cacheText(_refreshLongText('旧内容')).toCacheText();
      cache.content['book'] = {'c1': old};
      final engine = _FailRefreshConversion();
      await pumpReader(
        tester,
        ideasLoader: (_) async => ChapterIdeas.empty,
        chapterCache: cache,
        chapterLoader: (_) async =>
            cacheText(_refreshLongText('新内容')).toCacheText(),
        replacementEngine: engine,
      );
      expect(
        find.textContaining('旧内容 第 0 段', findRichText: true),
        findsOneWidget,
      );
      engine.fail = true;

      await tapRefreshChapter(tester);
      await pumpReaderAndSettle(tester);

      expect(cache.content['book']!['c1'], old);
      expect(
        find.textContaining('旧内容 第 0 段', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('刷新本章失败，已保留原文和阅读进度'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final source in [
      'shuqi:123',
      'legado:test',
      'org.example.reader:book:123',
    ]) {
      testWidgets('online custom loader refreshes $source', (tester) async {
        var calls = 0;
        await pumpReader(
          tester,
          bookId: source,
          chapters: [_chapters.first],
          localOnly: true,
          canRefreshChapter: true,
          ideasLoader: (_) async => ChapterIdeas.empty,
          chapterLoader: (_) async {
            calls++;
            return cacheText(
              _refreshLongText(calls == 1 ? '旧内容' : '新内容'),
            ).toCacheText();
          },
        );
        expect(calls, 1);
        await tapRefreshChapter(tester);
        await pumpReaderAndSettle(tester);
        expect(calls, 2);
        expect(
          find.textContaining('新内容 第 0 段', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('本章已刷新'), findsOneWidget);
      });
    }

    testWidgets('explicit offline capability hides refresh for built-in IDs', (
      tester,
    ) async {
      var calls = 0;
      await pumpReader(
        tester,
        chapters: [_chapters.first],
        canRefreshChapter: false,
        ideasLoader: (_) async => ChapterIdeas.empty,
        chapterLoader: (_) async {
          calls++;
          return cacheText('离线缓存正文').toCacheText();
        },
      );
      await openControls(tester);
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const ValueKey('reader-refresh-chapter')),
        findsNothing,
      );
      expect(calls, 1);
    });

    testWidgets('manual edits hide network refresh and stay authoritative', (
      tester,
    ) async {
      await prepareReaderPortTestConfiguration(tester);
      await completeReaderIo(tester, () async {
        await ReaderStyleStore.instance.updateBook('book', {
          'chapterContentEdits': {'c1': '第一章\n本机编辑正文'},
        });
      });
      addTearDown(() async {
        await completeReaderIo(tester, () async {
          await ReaderStyleStore.instance.updateBook('book', {
            'chapterContentEdits': null,
          });
        });
      });

      var chapterOneFetches = 0;
      await pumpReader(
        tester,
        ideasLoader: (_) async => ChapterIdeas.empty,
        chapterLoader: (chapter) async {
          if (chapter.itemId == 'c1') chapterOneFetches++;
          return cacheText('第一章网络正文').toCacheText();
        },
      );
      await openControls(tester);
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('reader-refresh-chapter')),
        findsNothing,
      );
      expect(find.textContaining('本机编辑正文', findRichText: true), findsOneWidget);
      expect(chapterOneFetches, 0);
    });

    testWidgets(
      'late refresh after chapter switch cannot replace new chapter',
      (tester) async {
        final cache = MemoryChapterCache();
        final old = cacheText('第一章旧正文').toCacheText();
        cache.content['book'] = {
          'c1': old,
          'c2': cacheText('第二章当前正文').toCacheText(),
        };
        final response = Completer<String>();
        var manualRefreshStarted = false;
        var manualRefreshCalls = 0;
        await pumpReader(
          tester,
          ideasLoader: (_) async => ChapterIdeas.empty,
          chapterCache: cache,
          chapterLoader: (chapter) {
            if (chapter.itemId != 'c1') {
              return Future.value(cacheText('第二章当前正文').toCacheText());
            }
            if (!manualRefreshStarted) {
              return Future.value(cacheText('第一章初始网络内容').toCacheText());
            }
            manualRefreshCalls++;
            return response.future;
          },
        );

        await tapRefreshChapter(
          tester,
          beforeTap: () => manualRefreshStarted = true,
        );
        for (
          var attempt = 0;
          attempt < 20 && manualRefreshCalls == 0;
          attempt++
        ) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(manualRefreshCalls, 1);
        // The suite runs in paged mode. A left swipe advances this single-page
        // cached chapter while the refresh future remains unresolved.
        await tester.drag(
          find.byKey(const ValueKey('reader-page-surface')),
          const Offset(-240, 0),
        );
        await pumpReaderAndSettle(tester);
        expect(
          find.textContaining('第二章当前正文', findRichText: true),
          findsOneWidget,
        );

        response.complete(cacheText('第一章迟到更新').toCacheText());
        await pumpReaderAndSettle(tester);
        expect(cache.content['book']!['c1'], old);
        expect(
          find.textContaining('第二章当前正文', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.textContaining('第一章迟到更新', findRichText: true),
          findsNothing,
        );
      },
    );

    testWidgets('refetches ideas for the next chapter', (tester) async {
      final calls = <String>[];
      await pumpReader(
        tester,
        ideasLoader: (itemId) async {
          calls.add(itemId);
          return itemId == 'c1' ? _ideas() : ChapterIdeas.empty;
        },
      );
      // The reader also prefetches the neighbour's ideas for the sliced
      // layout pre-build, so c2 is requested before it is opened.
      expect(calls, ['c2', 'c1']);
      await openControls(tester);
      await tester.tap(find.byTooltip('下一章'));
      await pumpReaderAndSettle(tester);
      expect(calls, ['c2', 'c1', 'c1', 'c2']);
    });
  });
}
