import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_text_selection.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/reader/desktop_reader_top_bar.dart';
import 'package:fqapp/widgets/reader/reader_ideas_panel.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);
  final surface = find.byKey(const Key('reader-page-surface'));
  final directory = find.byKey(const Key('reader-desktop-chapter-sidebar'));
  final comments = find.byType(ReaderIdeasSheet);
  final dock = find.byKey(const Key('desktop-reader-dock'));
  final leftPin = find.byKey(const Key('desktop-directory-pin'));
  final rightPin = find.byKey(const Key('desktop-comments-pin'));

  Future<void> open(
    WidgetTester tester, {
    bool paged = true,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    const window = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      window,
      (call) async => call.method == 'setFullScreen',
    );
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() async {
      messenger.setMockMethodCallHandler(window, null);
      debugDefaultTargetPlatformOverride = null;
      DesktopPlatform.instance.resetWindowStateForTest();
      DesktopShellState.reset();
      await tester.binding.setSurfaceSize(null);
    });
    await tester.binding.setSurfaceSize(const Size(1540, 820));
    setSingleChapterPrefs({
      'reader_page_mode': paged ? 'paged' : 'scroll',
      'reader_column_mode': 'single',
      ReaderMenuSettings.preferenceKey: '{"desktopDockComments":true}',
      'reader_desktop_sidebar_open': true,
      'reader_info_mode': 'detailed',
    });
    final body = List.generate(
      80,
      (i) => '<p idx="$i">第 $i 段，清晨的风从窗边吹来。远处的街道传来一阵清脆的铃声。</p>',
    ).join();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        builder: (_, child) => DesktopAppFrame(child: child!),
        home: ReaderPage(
          bookId: 'immersive',
          title: '测试阅读',
          chapters: [Chapter(itemId: 'first', title: '第一章', volumeName: '')],
          startIndex: 0,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (_) async =>
              parseChapterContent('<article>$body</article>').toCacheText(),
          ideasLoader: (_) async => const ChapterIdeas(
            paragraphs: [
              ParagraphIdeas(paraIndex: 1, count: 17),
              ParagraphIdeas(paraIndex: 2, count: 32),
            ],
          ),
          commentResolver: (chapter, paragraph, cursor) async =>
              BookCommentPage(
                comments: [
                  BookComment(
                    id: 'test',
                    text: '测试评论',
                    userName: '读者',
                    userId: 'u',
                    userAvatar: '',
                  ),
                ],
                totalCount: 1,
              ),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
  }

  final more = find.byKey(const Key('desktop-reader-more'));
  final exit = find.byKey(const Key('desktop-reader-exit-immersive'));
  final status = find.byKey(const Key('reader-status-bar'));

  Future<void> click(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await pumpReaderAndSettle(tester);
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await pumpReaderAndSettle(tester);
  }

  Future<void> immerse(WidgetTester tester) async {
    await click(tester, more);
    await click(tester, find.text('沉浸阅读'));
    expect(DesktopPlatform.fullscreen.value, isTrue);
    expect(directory, findsNothing);
    expect(comments, findsNothing);
    expect(find.byType(DesktopReaderTopBar), findsNothing);
    expect(dock, findsNothing);
    expect(status, findsNothing);
  }

  int anchor(WidgetTester tester) {
    final view = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    return view.layout.pages[view.pageIndex].start;
  }

  testWidgets(
    'immersion hides chrome, bubbles open a sheet, Esc restores pinned panels and controls',
    (tester) async {
      await open(tester);
      await click(tester, leftPin);
      await click(tester, find.text('17'));
      await click(tester, rightPin);
      await click(tester, surface);
      expect(dock, findsOneWidget);
      expect(comments, findsOneWidget);
      await immerse(tester);
      await click(tester, find.text('32'));
      expect(find.byType(ReaderIdeasPanel), findsOneWidget);
      expect(tester.widget<ReaderIdeasSheet>(comments).initialParaIndex, 2);
      await click(tester, find.byKey(const Key('reader-ideas-close')));
      await press(tester, LogicalKeyboardKey.escape);
      expect(DesktopPlatform.fullscreen.value, isFalse);
      expect(
        tester.widget<ReaderIdeasSheet>(comments).quote,
        contains('第 1 段'),
      );
      expect(find.byTooltip('取消固定目录'), findsOneWidget);
      expect(find.byTooltip('取消固定评论'), findsOneWidget);
      expect(dock, findsOneWidget);
    },
  );

  testWidgets(
    'page turns carry their anchor across both resizes, and a body click offers a timed exit',
    (tester) async {
      await open(tester, platform: TargetPlatform.linux);
      await press(tester, LogicalKeyboardKey.pageDown);
      final initial = anchor(tester);
      expect(initial, greaterThan(0));
      await immerse(tester);
      expect(anchor(tester), initial);
      await press(tester, LogicalKeyboardKey.pageDown);
      final next = anchor(tester);
      expect(next, greaterThan(initial));
      await click(tester, surface);
      expect(exit, findsOneWidget);
      expect(dock, findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await pumpReaderAndSettle(tester);
      expect(exit, findsNothing);
      await click(tester, surface);
      await click(tester, exit);
      expect(DesktopPlatform.fullscreen.value, isFalse);
      expect(directory, findsOneWidget);
      expect(anchor(tester), next);
      expect(dock, findsNothing);
    },
  );

  testWidgets(
    'temporary hiding preserves unpinned discussions and releases fullscreen on dispose',
    (tester) async {
      await open(tester);
      await click(tester, find.text('17'));
      expect(status, findsOneWidget);
      await immerse(tester);
      await click(tester, surface);
      expect(exit, findsOneWidget);
      await press(tester, LogicalKeyboardKey.f11);
      expect(DesktopPlatform.fullscreen.value, isFalse);
      expect(status, findsOneWidget);
      expect(directory, findsOneWidget);
      expect(comments, findsOneWidget);
      expect(dock, findsNothing);
      await immerse(tester);
      await click(tester, surface);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpReaderAndSettle(tester);
      expect(DesktopPlatform.fullscreen.value, isFalse);
    },
  );

  testWidgets('Windows text menu and note editor keep the reader frame', (
    tester,
  ) async {
    await open(tester, paged: false);
    final paragraph = find.byKey(const Key('reader-paragraph-1'));
    final initial = tester.getRect(paragraph);
    void expectStableFrame() {
      expect(find.byType(DesktopReaderTopBar), findsOneWidget);
      expect(tester.getRect(paragraph), initial);
    }

    final mark = tester
        .widgetList<ReaderBlockMarkLayer>(find.byType(ReaderBlockMarkLayer))
        .firstWhere((w) => w.block.paraIndex == 1);
    final entry = mark.scope.geometry.entryFor(mark.block.index)!;
    final glyph = entry.painter
        .getBoxesForSelection(
          const TextSelection(baseOffset: 8, extentOffset: 9),
        )
        .first
        .toRect();
    await tester.tapAt(
      entry.box.localToGlobal(glyph.center),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await pumpReaderAndSettle(tester);
    expectStableFrame();
    await click(tester, find.byKey(const Key('reader-mouse-note')));
    expect(find.byKey(const Key('reader-underline-note')), findsOneWidget);
    expectStableFrame();
    await click(tester, find.text('取消'));
    expectStableFrame();
    await immerse(tester);
    await press(tester, LogicalKeyboardKey.escape);
    expectStableFrame();
  });

  testWidgets(
    'scroll mode keeps the current paragraph and permits text selection',
    (tester) async {
      await open(tester, paged: false);
      final list = find.byKey(const Key('reader-paragraph-list'));
      tester.widget<ListView>(list).controller!.jumpTo(950);
      await pumpReaderAndSettle(tester);
      final viewport = tester.getRect(list);
      final marker =
          Iterable.generate(
            80,
            (i) => find.byKey(Key('reader-paragraph-$i')),
          ).firstWhere(
            (f) =>
                f.evaluate().isNotEmpty &&
                viewport.deflate(120).contains(tester.getCenter(f)),
          );
      await immerse(tester);
      final text = tester.getRect(marker);
      expect(tester.getRect(list).contains(text.center), isTrue);
      await tester.longPressAt(text.topLeft + const Offset(45, 12));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const Key('reader-selection-handle-end')),
        findsOneWidget,
      );
      await click(tester, surface);
      await press(tester, LogicalKeyboardKey.escape);
      expect(directory, findsOneWidget);
      expect(tester.getRect(list).contains(tester.getCenter(marker)), isTrue);
    },
  );

  testWidgets(
    'F11 restores the initial fullscreen session and external exit restores normal controls',
    (tester) async {
      await open(tester, platform: TargetPlatform.macOS, paged: false);
      await press(tester, LogicalKeyboardKey.f11);
      expect(DesktopPlatform.fullscreen.value, isTrue);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(20, 8));
      await pumpReaderAndSettle(tester);
      await immerse(tester);
      await mouse.moveTo(const Offset(500, 812));
      await pumpReaderAndSettle(tester);
      expect(dock, findsNothing);
      await mouse.moveTo(const Offset(500, 400));
      await press(tester, LogicalKeyboardKey.f11);
      expect(DesktopPlatform.fullscreen.value, isTrue);
      expect(directory, findsNothing);
      await press(tester, LogicalKeyboardKey.f11);
      expect(DesktopPlatform.fullscreen.value, isFalse);
      expect(directory, findsOneWidget);
      await immerse(tester);
      await mouse.moveTo(const Offset(30, 10));
      await pumpReaderAndSettle(tester);
      expect(exit, findsOneWidget);
      DesktopPlatform.instance.onWindowLeaveFullScreen();
      await pumpReaderAndSettle(tester);
      expect(more, findsOneWidget);
      expect(directory, findsOneWidget);
      expect(exit, findsNothing);
      await mouse.removePointer();
    },
  );
}
