import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/comment_images.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';

import 'support/flutter_test_compat.dart';

Future<void> _show(
  WidgetTester tester,
  ReaderIdeasMemory memory,
  Future<BookCommentPage> Function(ParagraphIdeas, String?) comments, {
  Future<CommentReplyPage> Function(BookComment, String?)? replies,
  bool hideImages = false,
  bool docked = true,
  double width = 416,
  Future<String> Function()? loadAuthorId,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: width,
          child: ReaderIdeasSheet(
            key: ObjectKey(memory),
            memory: memory,
            loadAuthorId: loadAuthorId,
            onDockClose: docked ? () {} : null,
            ideas: const ChapterIdeas(
              paragraphs: [ParagraphIdeas(paraIndex: 1, count: 1)],
            ),
            preset: ReaderThemePreset.light,
            hideImages: hideImages,
            loadComments: comments,
            pagedReplyLoader: replies,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('collapse thread and reopen', (t) async {
    final mem = ReaderIdeasMemory();
    Future<void> open() => _show(
      t,
      mem,
      (_, _) async => BookCommentPage(
        comments: [
          for (int i = 0; i < 60; i++)
            BookComment(id: 'c$i', text: '留言 $i', replyCount: i == 0 ? 20 : 0),
        ],
      ),
      replies: (_, _) async => CommentReplyPage(
        replies: [
          for (int i = 0; i < 20; i++) CommentReply(id: 'r$i', text: '回信 $i'),
        ],
      ),
    );
    final toggle = find.byKey(const Key('reader_reply_toggle_c0'));
    ScrollController sc() =>
        t.widget<ListView>(find.byType(ListView)).controller!;
    await open();
    await t.tap(toggle);
    await t.pumpAndSettle();
    sc().jumpTo(t.getCenter(toggle).dy - 300);
    await t.pumpAndSettle();
    await t.tap(toggle);
    await t.pumpAndSettle();
    final before = sc().offset;
    await _close(t);
    await open();
    expect(before, greaterThan(500));
    expect(sc().offset, closeTo(before, 1));
  });
  testWidgets('delayed image restored', (t) async {
    final mem = ReaderIdeasMemory();
    final pending = Completer<ImageInfo>();
    final provider = CachedNetworkImageProvider(
      'https://example.invalid/late.png',
      maxWidth: 480,
      maxHeight: 600,
    );
    PaintingBinding.instance.imageCache.putIfAbsent(
      provider,
      () => OneFrameImageStreamCompleter(pending.future),
    );
    addTearDown(() => PaintingBinding.instance.imageCache.evict(provider));
    final target = find.byKey(const ValueKey((1, 'c1')));
    final list = find.byType(ListView);
    double top() => t.getTopLeft(target).dy - t.getTopLeft(list).dy;
    await _show(
      t,
      mem,
      (_, _) async => BookCommentPage(
        comments: [
          for (int i = 0; i < 60; i++)
            BookComment(
              id: 'c$i',
              text: '留言 $i',
              imageUrls: i == 0
                  ? const ['https://example.invalid/late.png']
                  : const [],
            ),
        ],
      ),
      hideImages: true,
    );
    t.widget<ListView>(list).controller!.jumpTo(top() + 8);
    await t.pumpAndSettle();
    final before = top();
    await t.tap(find.byKey(const Key('reader-ideas-toggle-media')));
    await t.pumpAndSettle();
    final interim = top();
    expect(before, closeTo(-8, 1));
    expect(interim, closeTo(before, 1));
    expect(
      find.byType(ReaderIllustration, skipOffstage: false),
      findsOneWidget,
    );
    final rec = ui.PictureRecorder();
    ui.Canvas(rec);
    final picture = rec.endRecording();
    final frame = picture.toImageSync(600, 120);
    picture.dispose();
    pending.complete(ImageInfo(image: frame));
    await t.pumpAndSettle();
    expect(target, findsOneWidget);

    expect(top(), closeTo(before, 1));
  });

  testWidgets('pinch then move', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _show(
      t,
      ReaderIdeasMemory(),
      (_, _) async => const BookCommentPage(
        comments: [
          BookComment(
            id: 'a',
            text: 'hello',
            imageUrls: [
              'https://example.invalid/first.png',
              'https://example.invalid/second.png',
            ],
          ),
        ],
      ),
    );
    await t.tap(find.byType(ReaderIllustration).first);
    await t.pumpAndSettle();
    final viewer = find.byType(InteractiveViewer);
    final center = t.getCenter(viewer);
    double scale() => t
        .widget<InteractiveViewer>(viewer)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    final first = await t.startGesture(
      center - const Offset(55, 0),
      pointer: 36,
    );
    final second = await t.startGesture(
      center + const Offset(55, 0),
      pointer: 37,
    );
    await t.pump();
    for (int i = 1; i <= 10; i++) {
      await first.moveBy(
        const Offset(-7, 0),
        timeStamp: Duration(milliseconds: 16 * i),
      );
      await second.moveBy(
        const Offset(7, 0),
        timeStamp: Duration(milliseconds: 16 * i),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    await first.up(timeStamp: const Duration(milliseconds: 161));
    await second.up(timeStamp: const Duration(milliseconds: 162));
    await t.pump();
    expect(scale(), greaterThan(1));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(scale(), 1);
    await t.pump(const Duration(milliseconds: 64));
    expect(find.text('2 / 2'), findsOneWidget);

    expect(scale(), 1);
  });
  for (final docked in [false, true]) {
    testWidgets('配图从点击项打开，方向键和按钮只在当前组内切换，Esc 保留评论位置 docked=$docked', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const a = 'https://example.invalid/a.jpg';
      const b = 'https://example.invalid/b.heif';
      const c = 'https://example.invalid/c.png';
      await _show(
        t,
        ReaderIdeasMemory(),
        (_, _) async => BookCommentPage(
          comments: [
            for (var i = 0; i < 14; i++)
              BookComment(
                id: 'c$i',
                text: '留言 $i',
                imageUrls: i == 2 ? [a, b, a] : [],
                replyCount: i == 2 ? 1 : 0,
              ),
          ],
        ),
        docked: docked,
        replies: (_, _) async => const CommentReplyPage(
          replies: [
            CommentReply(id: 'r', text: '回复', imageUrls: [b, c]),
          ],
        ),
      );
      final scroll = t.widget<ListView>(find.byType(ListView)).controller!;
      final viewer = find.byKey(const Key('reader-illustration-viewer'));
      String current() => t
          .widget<ReaderIllustration>(
            find.descendant(
              of: viewer,
              matching: find.byType(ReaderIllustration),
            ),
          )
          .image
          .url;
      Future<void> press(LogicalKeyboardKey key) async {
        await t.sendKeyEvent(key);
        await t.pumpAndSettle();
      }

      scroll.jumpTo(140);
      await t.pumpAndSettle();
      await t.tap(find.byType(ReaderIllustration).at(1));
      await t.pumpAndSettle();
      expect(current(), b);
      expect(find.text('2 / 3'), findsOneWidget);
      double scale() => t
          .widget<InteractiveViewer>(viewer)
          .transformationController!
          .value
          .getMaxScaleOnAxis();
      Future<void> zoom() async {
        await t.sendEventToBinding(
          PointerScrollEvent(
            position: t.getCenter(viewer),
            scrollDelta: const Offset(0, -100),
          ),
        );
        await t.pumpAndSettle();
        expect(scale(), greaterThan(1));
      }

      await zoom();
      await t.tap(viewer);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(viewer);
      await t.pumpAndSettle();
      expect(scale(), 1);
      await zoom();
      await press(LogicalKeyboardKey.arrowRight);
      expect(current(), a);
      expect(find.text('3 / 3'), findsOneWidget);
      expect(scale(), 1);
      await press(LogicalKeyboardKey.arrowRight);
      expect(find.text('3 / 3'), findsOneWidget);
      await t.tap(find.byKey(const Key('comment-gallery-previous')));
      await t.pumpAndSettle();
      expect(current(), b);
      await press(LogicalKeyboardKey.arrowLeft);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(find.text('1 / 3'), findsOneWidget);
      await press(LogicalKeyboardKey.escape);
      expect(viewer, findsNothing);
      expect(scroll.offset, 140);
      await t.tap(find.byKey(const Key('reader_reply_toggle_c2')));
      await t.pumpAndSettle();
      await t.tap(find.byType(ReaderIllustration).last);
      await t.pumpAndSettle();
      expect(current(), c);
      expect(find.text('2 / 2'), findsOneWidget);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(current(), b);
      await press(LogicalKeyboardKey.escape);
      expect(find.byKey(const Key('reader_reply_list_c2')), findsOneWidget);
      expect(scroll.offset, 140);
      await _close(t);
    });
  }

  testWidgets('restored replies use the current book author and thread owner', (
    tester,
  ) async {
    final memory = ReaderIdeasMemory();
    var pageLoads = 0;
    var replyLoads = 0;
    Future<void> open(String authorId) => _show(
      tester,
      memory,
      (_, _) async {
        pageLoads++;
        return const BookCommentPage(
          comments: [
            BookComment(
              id: 'thread',
              userId: '42',
              userName: '听海',
              text: '灯亮了吗？',
              authorLiked: true,
              replyCount: 2,
            ),
          ],
        );
      },
      replies: (_, _) async {
        replyLoads++;
        return const CommentReplyPage(
          replies: [
            CommentReply(id: 'a', userId: '123', userName: '夜航', text: '再等一章'),
            CommentReply(id: 'b', userId: '42', userName: '听海', text: '好'),
          ],
        );
      },
      loadAuthorId: () async => authorId,
    );

    await open('');
    await tester.tap(find.byKey(const Key('reader_reply_toggle_thread')));
    await tester.pumpAndSettle();
    expect(find.text('本书作者'), findsNothing);
    await _close(tester);
    await open('2_123');

    expect(pageLoads, 1);
    expect(replyLoads, 1);
    expect(find.text('作者赞过'), findsOneWidget);
    expect(find.text('楼主'), findsOneWidget);
    expect(find.text('本书作者'), findsOneWidget);
    expect(
      tester.getCenter(find.text('本书作者')).dy,
      closeTo(tester.getCenter(find.text('夜航')).dy, 1),
    );
    expect(find.text('作者'), findsNothing);
  });

  testWidgets(
    'restores scroll and loaded pages and resumes from the last cursor',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final loads = <String?>[];
      Future<BookCommentPage> load(ParagraphIdeas _, String? cursor) async {
        loads.add(cursor);
        return switch (cursor) {
          null => const BookCommentPage(
            comments: [BookComment(id: 'one', text: '第一页')],
            hasMore: true,
            nextOffset: 11,
          ),
          '11' => BookCommentPage(
            comments: [
              for (int i = 0; i < 24; i++)
                BookComment(id: 'two-$i', text: '第二页 $i'),
            ],
            hasMore: true,
            nextOffset: 47,
          ),
          '47' => const BookCommentPage(
            comments: [BookComment(id: 'last', text: '最后一页')],
          ),
          _ => throw StateError('unexpected cursor'),
        };
      }

      ScrollController scroll() => tester
          .widget<ListView>(find.byKey(const Key('reader-ideas-comments')))
          .controller!;

      await _show(tester, memory, load);
      await tester.tap(find.text('加载更多评论'));
      await tester.pumpAndSettle();
      scroll().jumpTo(665);
      await tester.pumpAndSettle();
      expect(loads, [null, '11']);
      final row = find.byKey(const Key('reader-ideas-body-two-7'));
      final before = tester.getTopLeft(row);
      await _show(
        tester,
        ReaderIdeasMemory(),
        (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'one', text: '另一段')],
        ),
      );
      expect(scroll().offset, 0);
      expect(find.text('另一段', findRichText: true), findsOneWidget);
      await _show(tester, memory, load);
      expect(scroll().offset, 665);
      expect(tester.getTopLeft(row), before);
      expect(loads, [null, '11']);
      scroll().jumpTo(scroll().position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(loads, [null, '11', '47']);
      expect(find.text('最后一页', findRichText: true), findsOneWidget);
    },
  );

  testWidgets('用首条可见评论恢复窄侧栏与底部弹窗的位置，改变配图布局不串行', (t) async {
    final memory = ReaderIdeasMemory();
    var loads = 0;
    Future<void> open({required bool docked, bool hide = false}) => _show(
      t,
      memory,
      (_, _) async {
        loads++;
        return BookCommentPage(
          comments: [
            for (int i = 0; i < 75; i++)
              BookComment(
                id: 'item-$i',
                userName: '读者 $i',
                text: i < 30 ? '远处的灯光在雾里亮起。' * 5 : '第 $i 条留言',
                imageUrls: i.isEven && i < 30
                    ? const ['https://example.invalid/photo.png']
                    : const [],
                replyCount: i == 30 ? 1 : 0,
              ),
          ],
        );
      },
      replies: (_, _) async => const CommentReplyPage(
        replies: [CommentReply(id: 'r', userName: '回信人', text: '读到这里了')],
      ),
      hideImages: hide,
      docked: docked,
      width: docked ? 320 : 640,
    );
    final list = find.byKey(const Key('reader-ideas-comments'));
    final target = find.byKey(const ValueKey((30, 'item-30')));
    ScrollController scroll() => t.widget<ListView>(list).controller!;
    double top() => t.getTopLeft(target).dy - t.getTopLeft(list).dy;
    await open(docked: true, hide: true);
    await t.scrollUntilVisible(
      target,
      420,
      scrollable: find.byType(Scrollable),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('reader_reply_toggle_item-30')));
    await t.pumpAndSettle();
    scroll().jumpTo(scroll().offset + top() + 8);
    await t.pumpAndSettle();
    final before = top();
    expect(before, closeTo(-8, 1));
    await _close(t);
    await open(docked: false);
    expect(target, findsOneWidget);
    expect(top(), closeTo(before, 1));
    expect(find.text('回信人'), findsOneWidget);
    expect(loads, 1);
    await t.tap(find.byKey(const Key('reader-ideas-toggle-media')));
    await t.pumpAndSettle();
    expect(target, findsOneWidget);
    expect(top(), closeTo(before, 1));
    await open(docked: false, hide: true);
    await open(docked: true, hide: true);
    expect(top(), closeTo(before, 1));
    await _close(t);
    await open(docked: false);
    expect(top(), closeTo(before, 1));
    expect(loads, 1);
  });

  testWidgets('重开时跟随评论 ID，已移除的评论回退到滚动距离', (t) async {
    final memory = ReaderIdeasMemory();
    final rows = [
      for (var i = 0; i < 60; i++) BookComment(id: 'row-$i', text: '内容 $i'),
    ];
    Future<void> open() =>
        _show(t, memory, (_, _) async => BookCommentPage(comments: rows));
    ScrollController scroll() =>
        t.widget<ListView>(find.byType(ListView)).controller!;
    final target = find.byKey(const Key('reader-ideas-body-row-12'));
    await open();
    await t.scrollUntilVisible(
      target,
      300,
      scrollable: find.byType(Scrollable),
    );
    await t.pumpAndSettle();
    scroll().jumpTo(scroll().offset + 12);
    await t.pumpAndSettle();
    final before = t.getTopLeft(target).dy;
    await _close(t);
    rows.insert(29, rows.removeAt(12));
    await open();
    expect(t.getTopLeft(target).dy, closeTo(before, 1));
    final offset = scroll().offset;
    await _close(t);
    rows.removeAt(29);
    await open();
    expect(target, findsNothing);
    expect(scroll().offset, closeTo(offset, 1));
  });

  testWidgets(
    'expanded and explicitly collapsed replies retain pages independently',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final loads = <String?>[];
      Future<void> open() => _show(
        tester,
        memory,
        (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'one', text: '主评论', replyCount: 2)],
        ),
        replies: (_, cursor) async {
          loads.add(cursor);
          return cursor == null
              ? const CommentReplyPage(
                  replies: [CommentReply(id: 'a', text: '第一条')],
                  cursor: 'next',
                  hasMore: true,
                )
              : const CommentReplyPage(
                  replies: [CommentReply(id: 'b', text: '下一条')],
                );
        },
      );

      final toggle = find.byKey(const Key('reader_reply_toggle_one'));
      final replies = find.byKey(const Key('reader_reply_list_one'));
      await open();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(replies, findsOneWidget);
      await tester.tap(find.text('继续展开'));
      await tester.pumpAndSettle();
      expect(loads, [null, 'next']);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(replies, findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.textContaining('第一条', findRichText: true), findsOneWidget);
      expect(find.textContaining('下一条', findRichText: true), findsOneWidget);
      expect(loads, [null, 'next']);
    },
  );

  testWidgets(
    'restoring never reveals folded bodies or previously revealed images',
    (tester) async {
      final memory = ReaderIdeasMemory();
      Future<void> open() => _show(
        tester,
        memory,
        (_, _) async => const BookCommentPage(
          comments: [
            BookComment(
              id: 'fold',
              text: '被折叠',
              collapsedByServer: true,
              replyCount: 1,
            ),
            BookComment(
              id: 'photo',
              text: '主评论',
              imageUrls: ['https://example.invalid/photo'],
            ),
          ],
        ),
        hideImages: true,
        replies: (_, _) async => const CommentReplyPage(
          replies: [CommentReply(id: 'a', text: '折叠的回复')],
        ),
      );

      final photo = find.byKey(const Key('reader_ideas_hidden_images_photo'));
      final folded = find.byKey(const Key('reader_ideas_expand_fold'));
      final replies = find.byKey(const Key('reader_reply_list_fold'));
      await open();
      await tester.tap(folded);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader_reply_toggle_fold')));
      await tester.pumpAndSettle();
      expect(replies, findsOneWidget);
      await tester.tap(photo);
      await tester.pump();
      expect(find.byType(CommentImages), findsOneWidget);
      await _close(tester);
      await open();
      expect(find.byKey(const Key('reader-ideas-body-fold')), findsNothing);
      expect(replies, findsNothing);
      expect(photo, findsOneWidget);
      expect(find.byType(CommentImages), findsNothing);
      await tester.tap(folded);
      await tester.pumpAndSettle();
      expect(replies, findsNothing);
    },
  );

  testWidgets(
    'an empty page and a stale response do not replace a newer thread',
    (tester) async {
      final memory = ReaderIdeasMemory();
      final pending = Completer<BookCommentPage>();
      var loads = 0;
      Future<void> open() => _show(tester, memory, (_, _) async {
        loads++;
        if (loads == 1) return const BookCommentPage();
        if (loads == 2) return pending.future;
        return const BookCommentPage(
          comments: [BookComment(id: 'new', text: '新评论')],
        );
      });
      await open();
      await _close(tester);
      await open();
      await _close(tester);
      await open();
      pending.complete(
        const BookCommentPage(
          comments: [BookComment(id: 'old', text: '旧评论')],
        ),
      );
      await tester.pumpAndSettle();
      await _close(tester);
      await open();
      expect(loads, 3);
      expect(find.byKey(const Key('reader-ideas-body-new')), findsOneWidget);
      expect(find.byKey(const Key('reader-ideas-body-old')), findsNothing);
    },
  );
}
