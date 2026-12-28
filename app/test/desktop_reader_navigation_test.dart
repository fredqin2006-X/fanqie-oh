import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_directory_sheet.dart';
import 'package:fqapp/widgets/reader/reader_ideas_panel.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  Finder key(String s) => find.byKey(ValueKey(s));
  final back = key('desktop-reader-return');
  final pin = key('desktop-comments-pin');
  final surface = key('reader-page-surface');
  final comments = find.byType(ReaderIdeasSheet);
  final directory = find.byType(ReaderDirectorySheet);
  final store = MemoryReaderStore();
  final calls = <String>[];
  const ideas = ChapterIdeas(
    paragraphs: [
      ParagraphIdeas(paraIndex: 1, count: 17),
      ParagraphIdeas(paraIndex: 2, count: 32),
      ParagraphIdeas(paraIndex: 10000, count: 12),
    ],
  );

  Future<void> open(
    WidgetTester t, {
    bool scroll = false,
    bool joined = false,
    bool short = false,
    int paragraphCount = 100,
    bool docked = true,
    bool chapterSeek = false,
    TargetPlatform platform = TargetPlatform.windows,
    Future<ChapterIdeas> Function(String)? loadIdeas,
  }) async {
    DesktopShellState.reset();
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await t.binding.setSurfaceSize(null);
      DesktopShellState.reset();
    });
    await t.binding.setSurfaceSize(const Size(1540, 820));
    setSingleChapterPrefs({
      'reader_page_mode': scroll ? 'scroll' : 'paged',
      'reader_column_mode': 'single',
      if (chapterSeek)
        ReaderMenuSettings.preferenceKey:
            '{"progressBarBehavior":"chapter","desktopAutoHide":false}'
      else if (docked)
        ReaderMenuSettings.preferenceKey: '{"desktopDockComments":true}',
      if (joined) 'reader_scroll_chapter_mode': 'joined',
      'reader_desktop_sidebar_open': true,
    });
    calls.clear();
    store.entry = null;
    await pumpReaderWidget(
      t,
      MaterialApp(
        home: ReaderPage(
          bookId: 'nav',
          title: '导航测试',
          chapters: [
            for (final id in ['a', 'b', 'c'])
              Chapter(itemId: id, title: '章节$id', volumeName: ''),
          ],
          startIndex: 0,
          readerStore: store,
          chapterCache: MemoryChapterCache(),
          chapterLoader: (chapter) async {
            final body = List.generate(short ? 4 : paragraphCount, (i) {
              if (joined && i == 1) {
                return '<p idx="1">第 1 段，章节${chapter.itemId}。</p>';
              }
              final target = i == 75 ? '云海${chapter.itemId}' : '';
              return '<p idx="$i">第 $i 段，清晨的风从窗边吹来。远处的街道传来一阵清脆的铃声。$target</p>';
            }).join();
            return parseChapterContent(
              '<article>$body</article>',
            ).toCacheText();
          },
          ideasLoader: loadIdeas ?? (_) async => ideas,
          commentResolver: (chapter, paragraph, cursor) async {
            final id = '$chapter-${paragraph.paraIndex}';
            calls.add(id);
            return BookCommentPage(
              comments: [
                for (var i = 0; i < 26; i++)
                  BookComment(
                    id: '$id-$i',
                    text: '评论$id-$i',
                    userName: '读者',
                    userId: 'u',
                    userAvatar: '',
                  ),
              ],
              totalCount: 26,
            );
          },
        ),
      ),
    );
    await pumpReaderAndSettle(t);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await pumpReaderAndSettle(t);
  }

  Future<void> go(WidgetTester t, String id) async {
    await tap(t, key('reader-directory-chapter-$id'));
    expect(
      t.widget<ReaderDirectorySheet>(directory).currentIndex,
      'abc'.indexOf(id),
    );
  }

  Future<void> alt(WidgetTester t, {bool forward = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await t.sendKeyEvent(
      forward ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft,
    );
    await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await pumpReaderAndSettle(t);
  }

  Future<void> side(WidgetTester t, int button) async {
    final g = await t.startGesture(
      t.getCenter(surface),
      kind: PointerDeviceKind.mouse,
      buttons: button,
    );
    await g.up();
    await pumpReaderAndSettle(t);
  }

  int chapter(WidgetTester t) =>
      t.widget<ReaderDirectorySheet>(directory).currentIndex;
  ReaderPagedView page(WidgetTester t) =>
      t.widget<ReaderPagedView>(find.byType(ReaderPagedView));

  Future<void> pageDown(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await pumpReaderAndSettle(t);
  }

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  ]) {
    testWidgets(
      '$platform bubbles slide up at bottom center without moving text and remember the list',
      (t) async {
        await open(t, docked: false, platform: platform);
        final before = t.getRect(surface);
        final panel = key('reader-ideas-panel');
        final window = t.getRect(find.byType(Overlay).first);
        await t.tap(find.text('17'), kind: PointerDeviceKind.mouse);
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        final entering = t.getTopLeft(panel).dy;
        await pumpReaderAndSettle(t);
        final rect = t.getRect(panel);
        expect(entering, greaterThan(rect.top));
        expect(rect.center.dx, closeTo(window.center.dx, 1));
        expect(rect.bottom, closeTo(window.bottom, 1));
        expect(rect.width, closeTo(640, 1));
        expect(t.getRect(surface), before);
        expect(pin, findsNothing);
        expect(t.widget<ReaderIdeasSheet>(comments).quote, contains('第 1 段'));
        expect(key('reader-ideas-bottom-quote'), findsOneWidget);
        expect(find.text('评论a-1-0'), findsOneWidget);
        double position() => t
            .state<ScrollableState>(
              find
                  .descendant(of: comments, matching: find.byType(Scrollable))
                  .first,
            )
            .position
            .pixels;
        await t.drag(
          find.descendant(of: comments, matching: find.byType(ListView)),
          const Offset(0, -408),
        );
        await pumpReaderAndSettle(t);
        final saved = position();
        expect(saved, greaterThan(300));
        await t.tapAt(const Offset(300, 80));
        await pumpReaderAndSettle(t);
        expect(comments, findsNothing);
        expect(directory, findsOneWidget);
        expect(t.getRect(surface), before);
        await tap(t, find.text('17'));
        expect(position(), closeTo(saved, 1));
        expect(calls, ['a-1']);
        await tap(t, key('reader-ideas-close'));
        await tap(t, find.text('32'));
        expect(position(), 0);
        expect(t.widget<ReaderIdeasSheet>(comments).quote, contains('第 2 段'));
        expect(find.text('评论a-2-0'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await pumpReaderAndSettle(t);
        expect(comments, findsNothing);
        expect(t.getRect(surface), before);
        await pageDown(t);
        expect(page(t).pageIndex, greaterThan(0));
      },
    );
  }

  testWidgets(
    'settings can opt into the rail and switch back even with a pinned discussion',
    (t) async {
      await open(t, docked: false);
      await tap(t, key('desktop-directory-pin'));
      Future<void> choose(String label) async {
        if (key('desktop-reader-settings').evaluate().isEmpty) {
          await tap(t, surface);
        }
        await tap(t, key('desktop-reader-settings'));
        await tap(t, find.text('正文处理').first);
        final option = find.text(label);
        await t.ensureVisible(option);
        await pumpReaderAndSettle(t);
        await tap(t, option);
        await tap(t, find.byTooltip('关闭阅读设置'));
      }

      await choose('右侧栏');
      expect(
        (await ReaderMenuSettings.load()).flag('desktopDockComments'),
        isTrue,
      );
      await tap(t, find.text('17'));
      expect(pin, findsOneWidget);
      expect(find.byType(ReaderIdeasPanel), findsNothing);
      await tap(t, pin);
      await choose('底部弹出');
      expect(comments, findsNothing);
      final settings = await ReaderMenuSettings.load();
      expect(settings.flag('desktopDockComments'), isFalse);
      expect(settings.flag('desktopCommentsPinned'), isTrue);
      await tap(t, find.text('17'));
      expect(find.byType(ReaderIdeasPanel), findsOneWidget);
      expect(pin, findsNothing);
      await tap(t, key('reader-ideas-close'));
    },
  );

  testWidgets(
    'directory jump keeps source offsets, ignores page turns and prunes forward history',
    (t) async {
      await open(t);
      await pageDown(t);
      await pageDown(t);
      final start = page(t).pageIndex;
      expect(start, greaterThan(0));
      await alt(t);
      expect(page(t).pageIndex, start);
      await go(t, 'b');
      expect(back, findsOneWidget);
      await pageDown(t);
      final next = page(t).pageIndex;
      await alt(t);
      expect(chapter(t), 0);
      expect(page(t).pageIndex, start);
      await alt(t, forward: true);
      expect(chapter(t), 1);
      expect(page(t).pageIndex, next);
      await side(t, kBackMouseButton);
      expect(chapter(t), 0);
      await side(t, kForwardMouseButton);
      expect(chapter(t), 1);
      await alt(t);
      await go(t, 'c');
      await alt(t, forward: true);
      expect(chapter(t), 2);
      await tap(t, back);
      expect(chapter(t), 0);
      expect(page(t).pageIndex, start);
    },
  );

  testWidgets('全书进度条只记录松手后的跨章跳转，能回到原页再前进', (t) async {
    await open(t, chapterSeek: true);
    await pageDown(t);
    final start = page(t).pageIndex;
    expect(start, greaterThan(0));
    final slider = t.getRect(key('reader-chapter-seek'));
    final drag = await t.startGesture(
      slider.centerLeft + const Offset(10, 0),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(slider.center);
    await t.pump();
    expect(chapter(t), 0);
    expect(back, findsNothing);
    await drag.moveTo(slider.centerRight - const Offset(10, 0));
    await drag.up();
    await pumpReaderAndSettle(t);
    expect(chapter(t), 2);
    expect(back, findsOneWidget);
    await tap(t, back);
    expect(chapter(t), 0);
    expect(page(t).pageIndex, start);

    // A preview ending on the original chapter must not discard Forward.
    final preview = await t.startGesture(
      slider.centerLeft + const Offset(10, 0),
      kind: PointerDeviceKind.mouse,
    );
    await preview.moveTo(slider.center);
    await t.pump();
    await preview.moveTo(slider.centerLeft + const Offset(10, 0));
    await preview.up();
    await pumpReaderAndSettle(t);
    expect(chapter(t), 0);
    expect(page(t).pageIndex, start);
    expect(back, findsNothing);
    await alt(t, forward: true);
    expect(chapter(t), 2);
  });

  testWidgets(
    'bookmark return restores an interior paragraph after resize and chip expiry',
    (t) async {
      await open(t);
      await pageDown(t);
      final before = page(t);
      final source = before.layout.sourceOffsetForDisplay(
        before.layout.pages[before.pageIndex].start,
      );
      t.widget<ReaderDirectorySheet>(directory).onBookmarkSelected!(
        const ReaderBookmark(
          bookId: 'nav',
          chapterId: 'c',
          title: '章节c',
          text: '保存位置',
          sourceOffset: 1732,
          createdAt: 101,
        ),
      );
      await pumpReaderAndSettle(t);
      expect(chapter(t), 2);
      expect(page(t).pageIndex, greaterThan(0));
      expect(back, findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      expect(back, findsNothing);
      await t.binding.setSurfaceSize(const Size(1120, 720));
      await pumpReaderAndSettle(t);
      await alt(t);
      expect(chapter(t), 0);
      final restored = page(t);
      expect(
        restored.pageIndex,
        restored.layout.pageForOffset(
          restored.layout.displayOffsetForSource(source),
        ),
      );
      expect(store.entry?['textOffset'], source);
    },
  );

  testWidgets(
    'chapter and whole-book search return to where the reader started',
    (t) async {
      await open(t);
      for (final full in [false, true]) {
        final actions = DesktopShellState.readerChrome.value!.actions!;
        actions.onAction(
          full ? DesktopReaderAction.search : DesktopReaderAction.find,
        );
        await pumpReaderAndSettle(t);
        await t.enterText(
          key(full ? 'reader-full-search-field' : 'reader-find-field'),
          full ? '云海b' : '云海a',
        );
        await t.pump(const Duration(milliseconds: 450));
        await pumpReaderAndSettle(t);
        await tap(
          t,
          key(full ? 'reader-full-search-result-1-0' : 'reader-find-result-0'),
        );
        expect(chapter(t), full ? 1 : 0);
        expect(
          back,
          findsOneWidget,
          reason: 'jump history, full search = $full',
        );
        expect(page(t).pageIndex, greaterThan(0));
        await alt(t);
        expect(chapter(t), 0);
        expect(page(t).pageIndex, 0);
      }
    },
  );

  testWidgets('同章跨页定位段评可回退，原页重复定位不增加记录', (t) async {
    await open(t);
    await tap(t, find.text('17'));
    final quote = key('reader-ideas-quote');
    await pageDown(t);
    final start = page(t).pageIndex;
    expect(start, greaterThan(0));
    await tap(t, quote);
    expect(page(t).pageIndex, 0);
    expect(back, findsOneWidget);
    await tap(t, quote);
    await alt(t);
    expect(page(t).pageIndex, start);
    await alt(t, forward: true);
    expect(page(t).pageIndex, 0);
  });

  testWidgets(
    'pinned rail follows chapter end; close stays closed even if pinned',
    (t) async {
      await open(t, short: true);
      await tap(t, find.text('17'));
      await tap(t, pin);
      await pageDown(t);
      expect(chapter(t), 1);
      expect(find.text('评论b-10000-0'), findsOneWidget);
      expect(find.text('评论a-1-0'), findsNothing);
      expect(back, findsNothing);
      await go(t, 'c');
      expect(find.text('评论c-10000-0'), findsOneWidget);
      await alt(t);
      expect(find.text('评论b-10000-0'), findsOneWidget);
      await tap(t, key('reader-ideas-close'));
      await go(t, 'a');
      expect(comments, findsNothing);
      expect(pin, findsNothing);
    },
  );

  testWidgets('late chapter lookup never repopulates an empty or closed rail', (
    t,
  ) async {
    final pending = Completer<ChapterIdeas>();
    await open(
      t,
      loadIdeas: (id) async {
        if (id == 'b') return pending.future;
        return id == 'a' ? ideas : ChapterIdeas.empty;
      },
    );
    await tap(t, find.text('17'));
    await tap(t, pin);
    await go(t, 'b');
    expect(find.text('正在加载评论…'), findsOneWidget);
    await go(t, 'c');
    expect(find.text('本章暂无评论'), findsOneWidget);
    pending.complete(ideas);
    await pumpReaderAndSettle(t);
    expect(find.text('本章暂无评论'), findsOneWidget);
    expect(calls, ['a-1']);
    await tap(t, key('reader-ideas-close'));
    await go(t, 'b');
    expect(pin, findsNothing);
  });

  testWidgets(
    'desktop discussion remembers per-paragraph scroll and unpinned jump dismisses',
    (t) async {
      await open(t);
      await tap(t, find.text('17'));
      await tap(t, key('desktop-directory-pin'));
      double pixels() => t
          .state<ScrollableState>(
            find
                .descendant(of: comments, matching: find.byType(Scrollable))
                .first,
          )
          .position
          .pixels;
      await t.drag(
        find.descendant(of: comments, matching: find.byType(ListView)),
        const Offset(0, -435),
      );
      await pumpReaderAndSettle(t);
      final original = pixels();
      expect(original, greaterThan(300));
      await tap(t, find.text('32'));
      expect(pixels(), 0);
      await tap(t, surface);
      expect(comments, findsNothing);
      await tap(t, find.text('17'));
      expect(pixels(), closeTo(original, 1));
      await go(t, 'b');
      expect(comments, findsNothing);
      await tap(t, find.text('17'));
      expect(pixels(), 0);
      expect(calls, ['a-1', 'a-2', 'b-1']);
    },
  );

  testWidgets(
    'continuous scrolling keeps the pin at the chapter boundary without adding history',
    (t) async {
      await open(t, scroll: true, joined: true);
      await tap(t, find.text('17'));
      await tap(t, pin);
      ReaderJoinedScrollState joined() =>
          t.state<ReaderJoinedScrollState>(find.byType(ReaderJoinedScroll));
      final layout = joined().position!.chapter.layout;
      joined().jumpToChapterOffset(0, layout.maxScroll - 25);
      await pumpReaderAndSettle(t);
      expect(joined().chapterAt(1), isNotNull);
      joined().jumpToChapterOffset(1, 180);
      await pumpReaderAndSettle(t);
      expect(chapter(t), 1);
      expect(find.text('评论b-10000-0'), findsOneWidget);
      expect(back, findsNothing);
      final before = joined().position!;
      final anchor = before.chapter.layout.textOffsetAtScroll(before.scroll);
      await go(t, 'c');
      await alt(t);
      expect(chapter(t), 1);
      final returned = joined().position!;
      expect(
        returned.chapter.layout.textOffsetAtScroll(returned.scroll),
        anchor,
      );
      expect(find.text('评论b-10000-0'), findsOneWidget);
    },
  );

  testWidgets('closing an in-flight pinned discussion does not reopen it', (
    t,
  ) async {
    final pending = Completer<ChapterIdeas>();
    await open(t, loadIdeas: (id) async => id == 'b' ? pending.future : ideas);
    await tap(t, find.text('17'));
    await tap(t, pin);
    await go(t, 'b');
    expect(find.text('正在加载评论…'), findsOneWidget);
    await tap(t, key('reader-ideas-close'));
    pending.complete(ideas);
    await pumpReaderAndSettle(t);
    expect(comments, findsNothing);
    expect(pin, findsNothing);
    expect(calls, ['a-1']);
  });

  testWidgets('scroll return keeps the original line and can move forward', (
    t,
  ) async {
    await open(t, scroll: true);
    await t.drag(surface, const Offset(0, -680));
    await pumpReaderAndSettle(t);
    final view = find
        .descendant(of: surface, matching: find.byType(Scrollable))
        .first;
    double scrollTop() => t.state<ScrollableState>(view).position.pixels;
    final before = scrollTop();
    expect(before, greaterThan(600));
    await go(t, 'b');
    await alt(t);
    expect(chapter(t), 0);
    expect(
      store.entry?['textOffset'],
      isA<int>().having((n) => n, 'offset', greaterThan(0)),
    );
    expect(scrollTop(), closeTo(before, 50));
    await alt(t, forward: true);
    expect(chapter(t), 1);
  });

  testWidgets(
    'pinned failed lookup offers retry and can be explicitly closed',
    (t) async {
      var failed = true;
      await open(
        t,
        loadIdeas: (id) async {
          if (id == 'b' && failed) {
            throw StateError('simulated network failure');
          }
          return ideas;
        },
      );
      await tap(t, find.text('17'));
      await tap(t, pin);
      await go(t, 'b');
      expect(find.text('评论加载失败'), findsOneWidget);
      failed = false;
      await tap(t, find.text('重试'));
      expect(find.text('评论b-10000-0'), findsOneWidget);
      await tap(t, key('reader-ideas-close'));
      await go(t, 'c');
      expect(comments, findsNothing);
    },
  );
  testWidgets('合章滚动同时显示两章时，底部段评引用气泡所属章节', (t) async {
    await open(t, scroll: true, joined: true, docked: false);
    final joined = t.state<ReaderJoinedScrollState>(
      find.byType(ReaderJoinedScroll),
    );
    joined.jumpToChapterOffset(
      0,
      joined.position!.chapter.layout.maxScroll - 25,
    );
    await pumpReaderAndSettle(t);
    expect(joined.chapterAt(1), isNotNull);
    joined.jumpToChapterOffset(1, -360);
    await pumpReaderAndSettle(t);
    expect(chapter(t), 0);
    await tap(t, find.text('17').hitTestable());
    expect(calls, ['b-1']);
    expect(t.widget<ReaderIdeasSheet>(comments).quote, '第 1 段，章节b。');
    await tap(t, key('reader-ideas-close'));
    expect(chapter(t), 0);
    expect(back, findsNothing);
  });

  testWidgets('章末汇总没有对应段落时，保留底部评论且不显示引用', (t) async {
    await open(t, docked: false, scroll: true, short: true);
    await tap(t, key('reader-scroll-chapter-comments'));
    expect(find.text('评论a-10000-0'), findsOneWidget);
    expect(key('reader-ideas-bottom-quote'), findsNothing);
    await tap(t, key('reader-ideas-close'));
  });

  testWidgets('合章滚动至下一章并调整窗口后点击未固定的段评引用，应回到原章第 53 段', (t) async {
    await open(
      t,
      scroll: true,
      joined: true,
      paragraphCount: 240,
      loadIdeas: (_) async => const ChapterIdeas(
        paragraphs: [ParagraphIdeas(paraIndex: 53, count: 17)],
      ),
    );
    ReaderJoinedScrollState joined() =>
        t.state<ReaderJoinedScrollState>(find.byType(ReaderJoinedScroll));
    final layout = joined().position!.chapter.layout;
    final block = layout.blocks.firstWhere((b) => b.paraIndex == 53);
    final target = layout.scrollForTextOffset(block.start);
    joined().jumpToChapterOffset(0, target - 100);
    await pumpReaderAndSettle(t);
    await tap(t, find.text('17'));
    expect(find.text('评论a-53-0'), findsOneWidget);
    final quote = key('reader-ideas-quote');
    expect(quote, findsOneWidget);
    joined().jumpToChapterOffset(
      0,
      joined().position!.chapter.layout.maxScroll - 25,
    );
    await pumpReaderAndSettle(t);
    expect(joined().chapterAt(1), isNotNull);
    joined().jumpToChapterOffset(1, 180);
    await pumpReaderAndSettle(t);
    expect(chapter(t), 1);
    await t.binding.setSurfaceSize(const Size(1380, 720));
    await pumpReaderAndSettle(t);
    expect(chapter(t), 1);
    expect(quote, findsOneWidget);
    final origin = joined().position!.scroll;
    await tap(t, quote);
    expect(chapter(t), 0);
    final now = joined().position!;
    expect(now.index, 0);
    final expected = now.chapter.layout.scrollForTextOffset(
      now.chapter.layout.blocks.firstWhere((b) => b.paraIndex == 53).start,
    );
    expect(now.scroll, closeTo(expected, 50));
    expect(find.text('未找到原段落'), findsNothing);
    expect(back, findsOneWidget);
    await side(t, kBackMouseButton);
    expect(chapter(t), 1);
    expect(joined().position!.scroll, closeTo(origin, 50));
    await alt(t, forward: true);
    expect(chapter(t), 0);
    expect(joined().position!.scroll, closeTo(expected, 50));
  });
  for (final early in [true, false]) {
    testWidgets('固定侧栏在正文排版${early ? "前" : "后"}收到段评均可定位原文', (t) async {
      final pending = Completer<ChapterIdeas>();
      const target = ChapterIdeas(
        paragraphs: [ParagraphIdeas(paraIndex: 53, count: 17)],
      );
      if (early) pending.complete(target);
      await open(
        t,
        loadIdeas: (id) async => id == 'a' ? ideas : pending.future,
      );
      await tap(t, find.text('32'));
      await tap(t, pin);
      await go(t, 'b');
      if (!early) pending.complete(target);
      await pumpReaderAndSettle(t);
      expect(find.text('评论b-53-0'), findsOneWidget);
      expect(t.widget<ReaderIdeasSheet>(comments).quote, contains('第 53 段'));
      await tap(t, key('reader-ideas-quote'));
      final view = page(t);
      final block = view.layout.blocks.firstWhere((b) => b.paraIndex == 53);
      expect(view.pageIndex, view.layout.pageForOffset(block.start));
    });
  }
  for (final seek in [false, true]) {
    testWidgets('两章同屏返回保留分界线位置，选章=$seek', (t) async {
      await open(t, scroll: true, joined: true, chapterSeek: seek);
      if (!seek) await tap(t, find.text('17'));
      ReaderJoinedScrollState joined() =>
          t.state<ReaderJoinedScrollState>(find.byType(ReaderJoinedScroll));
      joined().jumpToChapterOffset(
        0,
        joined().position!.chapter.layout.maxScroll - 25,
      );
      await pumpReaderAndSettle(t);
      joined().jumpToChapterOffset(1, -360);
      await pumpReaderAndSettle(t);
      expect(chapter(t), 0);
      final before = joined().position!.scroll;
      final max = joined().position!.chapter.layout.maxScroll;
      if (seek) {
        final slider = t.getRect(key('reader-chapter-seek'));
        final drag = await t.startGesture(
          slider.centerLeft + const Offset(10, 0),
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(slider.centerRight - const Offset(10, 0));
        await drag.up();
        await pumpReaderAndSettle(t);
        expect(chapter(t), 2);
      } else {
        await tap(t, key('reader-ideas-quote'));
      }
      expect(back, findsOneWidget);
      await alt(t);
      final after = joined().position!.scroll;
      expect(before, greaterThan(max));
      expect(after, closeTo(before, 1));
    });
  }
  testWidgets('章末空桶回退时引用与实际评论段落一致', (t) async {
    await open(
      t,
      docked: false,
      scroll: true,
      short: true,
      loadIdeas: (_) async => const ChapterIdeas(
        paragraphs: [
          ParagraphIdeas(paraIndex: 1, count: 17),
          ParagraphIdeas(paraIndex: 2, count: 0),
        ],
      ),
    );
    await tap(t, key('reader-scroll-chapter-comments'));
    final quote = t.widget<ReaderIdeasSheet>(comments).quote;
    expect(calls, ['a-1']);
    expect(quote, contains('第 1 段'));
  });

  for (final show in [false, true]) {
    testWidgets('empty sheet quote $show', (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 460,
              width: 640,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ReaderIdeasPanel(
                  initialFactor: 0.45,
                  handleColor: Colors.black,
                  child: ReaderIdeasSheet(
                    quote: show ? '长段落' * 60 : null,
                    ideas: const ChapterIdeas(
                      paragraphs: [ParagraphIdeas(paraIndex: 1, count: 1)],
                    ),
                    preset: ReaderThemePreset.light,
                    loadComments: (_, _) async =>
                        const BookCommentPage(comments: []),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }
}
