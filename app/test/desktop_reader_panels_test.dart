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
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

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
    bool longParagraphs = false,
    bool left = true,
    bool docked = true,
    double fontSize = ReaderPreferences.defaultFontSize,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
    });
    await tester.binding.setSurfaceSize(const Size(1540, 820));
    setSingleChapterPrefs({
      'reader_page_mode': paged ? 'paged' : 'scroll',
      'reader_column_mode': 'single',
      'reader_font_size': fontSize,
      ReaderMenuSettings.preferenceKey: '{"desktopDockComments":$docked}',
      'reader_desktop_sidebar_open': left,
    });
    final body = List.generate(
      longParagraphs ? 12 : 80,
      (i) =>
          '<p idx="$i">第 $i 段，${'清晨的风从窗边吹来。远处的街道传来一阵清脆的铃声。' * (longParagraphs ? 24 : 1)}</p>',
    ).join();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: ReaderPage(
          bookId: 'panels',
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

  Future<void> click(
    WidgetTester tester,
    Finder target, {
    double fraction = .5,
  }) async {
    final rect = tester.getRect(target);
    await tester.tapAt(
      Offset(rect.left + rect.width * fraction, rect.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await pumpReaderAndSettle(tester);
  }

  ReaderPagedView page(WidgetTester tester) =>
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));

  double font(WidgetTester tester) {
    final dynamic state = tester.state(find.byType(ReaderPage));
    final ReaderPreferences prefs = state.debugPreferences;
    return prefs.fontSize;
  }

  Future<void> wheel(WidgetTester tester, Finder target, double dy) =>
      tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(target),
          scrollDelta: Offset(0, dy),
        ),
      );

  testWidgets(
    'Repeated zoom preserves the source line until the user scrolls',
    (t) async {
      await open(
        t,
        paged: false,
        left: false,
        longParagraphs: true,
        fontSize: 18,
      );
      final list = find.byKey(const Key('reader-paragraph-list'));
      ScrollController sc() => t.widget<ListView>(list).controller!;
      for (final start in [2700.0, 4000.0]) {
        sc().jumpTo(start);
        await pumpReaderAndSettle(t);
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        for (int n = 0; n < 6; n++) {
          await wheel(t, surface, -120);
          await pumpReaderAndSettle(t);
          expect(font(t), 19);
          await wheel(t, surface, 120);
          await pumpReaderAndSettle(t);
          expect(font(t), 18);
          expect(sc().offset, closeTo(start, 50));
        }
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
    },
  );

  testWidgets('mouse drag from body into panel', (t) async {
    await open(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    final body = t.getCenter(surface);
    await mouse.addPointer(location: body);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(body + const Offset(5, 5));
    await t.pump();
    await mouse.down(body + const Offset(5, 5));
    await mouse.moveTo(t.getCenter(directory));
    await mouse.up();
    await pumpReaderAndSettle(t);
    expect(directory, findsOneWidget);
    final before = font(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.equal);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpReaderAndSettle(t);
    expect(font(t), before);
  });

  testWidgets('Ctrl+wheel only resizes the body, even with both panels open', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('17'));
    await pumpReaderAndSettle(tester);
    final initial = font(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(directory));
    addTearDown(mouse.removePointer);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (final panel in [directory, comments]) {
      await mouse.moveTo(tester.getCenter(panel));
      await wheel(tester, panel, -120);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pump();
      expect(font(tester), initial);
    }
    await mouse.moveTo(tester.getCenter(surface));
    await wheel(tester, surface, 120);
    await tester.pump();
    expect(font(tester), initial - 1);
    expect(find.text('字号 ${initial.round() - 1}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpReaderAndSettle(tester);
    expect(font(tester), initial);
    expect(page(tester).pageIndex, 0);
    expect(directory, findsOneWidget);
    expect(comments, findsOneWidget);
    await wheel(tester, surface, 120);
    await pumpReaderAndSettle(tester);
    expect(page(tester).pageIndex, 1);
    final original = page(tester);
    final anchor = original.layout.pages[original.pageIndex].start;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, surface, -120);
    await wheel(tester, surface, -120);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpReaderAndSettle(tester);
    final larger = page(tester);
    expect(font(tester), initial + 2);
    expect(larger.pageIndex, larger.layout.pageForOffset(anchor));
  });

  testWidgets('font keys share Aa limits, reset, hint and saved size', (
    tester,
  ) async {
    await open(tester, fontSize: 49);
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    expect(font(tester), 49);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlRight);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(font(tester), 50);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
    expect(font(tester), 50);
    await tester.sendKeyEvent(
      LogicalKeyboardKey.numpadSubtract,
      platform: 'windows',
    );
    expect(font(tester), 49);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    expect(font(tester), ReaderPreferences.defaultFontSize);
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlRight);
    await tester.pump();
    expect(find.text('字号 17'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await pumpReaderAndSettle(tester);
    expect(find.text('字号 17'), findsNothing);
    expect((await ReaderPreferences.load()).fontSize, 17);
  });

  testWidgets(
    'Ctrl+wheel consumes scroll before the body list, even at minimum',
    (tester) async {
      await open(
        tester,
        paged: false,
        platform: TargetPlatform.macOS,
        fontSize: 5,
      );
      final list = find.byKey(const Key('reader-paragraph-list'));
      final controller = tester.widget<ListView>(list).controller!;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await wheel(tester, surface, 120);
      expect(controller.offset, 0);
      expect(font(tester), 5);
      await wheel(tester, surface, -120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpReaderAndSettle(tester);
      expect(font(tester), 6);
      expect(controller.offset, 0);
      await wheel(tester, surface, 120);
      expect(controller.offset, greaterThan(0));
    },
  );

  testWidgets('a directory input and a modal comment sheet keep their keys', (
    tester,
  ) async {
    await open(tester, docked: false, platform: TargetPlatform.linux);
    final initial = font(tester);
    await tester.tap(
      find.descendant(of: directory, matching: find.byTooltip('搜索')),
    );
    await tester.pump();
    final field = find.descendant(
      of: directory,
      matching: find.byType(EditableText),
    );
    await tester.tap(field.first);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(font(tester), initial);
    await click(tester, find.text('17'));
    expect(rightPin, findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, comments, -120);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(font(tester), initial);
  });

  testWidgets('a body click dismisses both panels before the next-page zone', (
    tester,
  ) async {
    await open(tester);
    await click(tester, find.text('17'));
    expect(directory, findsOneWidget);
    expect(comments, findsOneWidget);
    await click(tester, find.text('32'));
    expect(tester.widget<ReaderIdeasSheet>(comments).quote, contains('第 2 段'));
    expect(directory, findsOneWidget);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(surface),
        scrollDelta: const Offset(0, 120),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(directory, findsOneWidget);
    expect(comments, findsOneWidget);
    final original = page(tester);
    expect(original.pageIndex, greaterThan(0));
    final anchor = original.layout.pages[original.pageIndex].start;
    await click(tester, surface, fraction: .88);
    expect(directory, findsNothing);
    expect(comments, findsNothing);
    expect(dock, findsNothing);
    final resized = page(tester);
    expect(resized.layout.pages[resized.pageIndex].start, anchor);
    await click(tester, surface, fraction: .88);
    expect(page(tester).pageIndex, resized.pageIndex + 1);
  });

  testWidgets(
    'pins act independently, remember the setting and allow explicit close',
    (tester) async {
      await open(tester, platform: TargetPlatform.linux);
      await click(tester, leftPin);
      expect(find.byTooltip('取消固定目录'), findsOneWidget);
      await click(tester, find.text('17'));
      await click(tester, surface);
      expect(comments, findsNothing);
      expect(directory, findsOneWidget);
      expect(dock, findsNothing);
      await click(tester, find.text('17'));
      await click(tester, rightPin);
      expect(find.byTooltip('取消固定评论'), findsOneWidget);
      await click(tester, surface);
      expect(dock, findsOneWidget);
      expect(directory, findsOneWidget);
      expect(comments, findsOneWidget);
      await click(tester, surface);
      expect(dock, findsNothing);
      await click(tester, leftPin);
      await click(tester, surface);
      expect(directory, findsNothing);
      expect(comments, findsOneWidget);
      expect(dock, findsNothing);
      final settings = await ReaderMenuSettings.load();
      expect(settings.flag('desktopDirectoryPinned'), isFalse);
      expect(settings.flag('desktopCommentsPinned'), isTrue);
      await click(tester, find.byKey(const Key('reader-ideas-close')));
      expect(comments, findsNothing);
      await click(tester, find.text('17'));
      expect(find.byTooltip('取消固定评论'), findsOneWidget);
      await click(tester, rightPin);
      await click(tester, surface);
      expect(comments, findsNothing);
      expect(dock, findsNothing);
      await click(tester, surface);
      expect(dock, findsOneWidget);
    },
  );

  testWidgets(
    'selection and scrolling keep the directory, single click closes it',
    (tester) async {
      await open(tester, paged: false, platform: TargetPlatform.macOS);
      final text = tester.getRect(
        find.byKey(const ValueKey('reader-paragraph-0')),
      );
      await tester.longPressAt(text.topLeft + const Offset(45, 12));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const ValueKey('reader-selection-handle-end')),
        findsOneWidget,
      );
      expect(directory, findsOneWidget);
      await click(tester, surface);
      expect(directory, findsOneWidget);
      await tester.drag(surface, const Offset(0, -300));
      await pumpReaderAndSettle(tester);
      expect(directory, findsOneWidget);
      await click(tester, surface);
      expect(directory, findsNothing);
      expect(dock, findsNothing);
    },
  );

  testWidgets('wide touch readers do not get desktop pins', (tester) async {
    await open(tester, platform: TargetPlatform.android);
    final initial = font(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, surface, -120);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(font(tester), initial);
    await click(tester, find.text('17'));
    expect(comments, findsOneWidget);
    expect(leftPin, findsNothing);
    expect(rightPin, findsNothing);
  });
}
