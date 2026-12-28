import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

final _chapters = [
  Chapter(itemId: 'ch-1', title: '第一章 雾起', volumeName: ''),
  Chapter(itemId: 'ch-2', title: '第二章 归途', volumeName: ''),
];

Future<String> _longChapterLoader(Chapter chapter) async {
  final buffer = StringBuffer('${chapter.title}\n');
  for (var i = 1; i <= 48; i++) {
    buffer.writeln(
      '第 $i 段：这是一段用于测试桌面端空格翻页与阅读迷你窗的较长正文，确保单章在桌面窗口和迷你窗里都能分成多页并支持完整滚动。',
    );
  }
  return buffer.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);

  const windowChannel = MethodChannel('window_manager');
  const screenChannel = MethodChannel(
    'dev.leanflutter.plugins/screen_retriever',
  );

  setUp(() {
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    desktopTab.value = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      switch (call.method) {
        case 'isMaximized':
        case 'isMinimized':
        case 'isFullScreen':
        case 'isAlwaysOnTop':
          return false;
        case 'isVisible':
          return true;
        case 'getBounds':
          return <String, dynamic>{
            'x': 120.0,
            'y': 90.0,
            'width': 1280.0,
            'height': 800.0,
          };
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(screenChannel, (call) async {
      final display = <String, dynamic>{
        'id': 'primary',
        'name': 'DISPLAY1',
        'size': <String, dynamic>{'width': 1920.0, 'height': 1080.0},
        'visiblePosition': <String, dynamic>{'dx': 0.0, 'dy': 0.0},
        'visibleSize': <String, dynamic>{'width': 1920.0, 'height': 1040.0},
        'scaleFactor': 1.0,
      };
      if (call.method == 'getPrimaryDisplay') return display;
      if (call.method == 'getAllDisplays') {
        return <String, dynamic>{
          'displays': <dynamic>[display],
        };
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, null);
    messenger.setMockMethodCallHandler(screenChannel, null);
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  tearDownAll(disposeReaderPortTestConfiguration);

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  ]) {
    testWidgets(
      '$platform reader turns pages with Space and Shift+Space in paged mode',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        setSingleChapterPrefs({'reader_page_mode': 'paged'});
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          debugDefaultTargetPlatformOverride = null;
        });

        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: ReaderPage(
              bookId: 'book-space-paged',
              title: '桌面测试书',
              chapters: _chapters,
              startIndex: 0,
              localOnly: true,
              readerStore: MemoryReaderStore(),
              chapterLoader: _longChapterLoader,
            ),
          ),
        );
        await pumpReaderAndSettle(tester);

        int currentPage() => tester
            .widget<ReaderPagedView>(find.byType(ReaderPagedView))
            .pageIndex;

        expect(currentPage(), 0);

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await pumpReaderAndSettle(tester);
        expect(currentPage(), 1);

        // Ctrl+Space must be ignored (reserved for IME / OS).
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await pumpReaderAndSettle(tester);
        expect(currentPage(), 1);

        // Shift+Space turns back to the previous page.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await pumpReaderAndSettle(tester);
        expect(currentPage(), 0);

        await pumpReaderWidget(tester, const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'Windows reader Space scrolls down and ignores focused sidebar search',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'reader_desktop_sidebar_open': true,
      });
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        debugDefaultTargetPlatformOverride = null;
      });

      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: DesktopAppFrame(
            child: ReaderPage(
              bookId: 'book-space-scroll',
              title: '滚动测试书',
              chapters: _chapters,
              startIndex: 0,
              localOnly: true,
              readerStore: MemoryReaderStore(),
              chapterLoader: _longChapterLoader,
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      final listView = tester.widget<ListView>(
        find.byKey(const ValueKey('reader-paragraph-list')),
      );
      final controller = listView.controller!;
      expect(controller.offset, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await pumpReaderAndSettle(tester);
      final afterFirstSpace = controller.offset;
      expect(afterFirstSpace, greaterThan(0));

      // Open and focus the sidebar search TextField: Space must go to the input, not scroll.
      final sidebar = find.byKey(
        const ValueKey('reader-desktop-chapter-sidebar'),
      );
      await tester.tap(
        find.descendant(of: sidebar, matching: find.byTooltip('搜索')),
      );
      await pumpReaderAndSettle(tester);
      final searchField = find.byKey(const ValueKey('reader-chapter-search'));
      expect(searchField, findsOneWidget);
      await tester.tap(searchField);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await pumpReaderAndSettle(tester);
      expect(controller.offset, afterFirstSpace);

      // Clear search, select a chapter from the sidebar, and confirm Space works again.
      await tester.tap(find.byTooltip('关闭搜索'));
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.descendant(of: sidebar, matching: find.text('第二章 归途')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('第二章 归途'), findsWidgets);
      final chapterTwoController = tester
          .widget<ListView>(find.byKey(const ValueKey('reader-paragraph-list')))
          .controller!;
      expect(chapterTwoController.offset, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await pumpReaderAndSettle(tester);
      expect(chapterTwoController.offset, greaterThan(0));

      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );

  testWidgets(
    'Windows reader enters and exits mini-window cleanly with Space paging',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      setSingleChapterPrefs({
        'reader_page_mode': 'paged',
        'reader_desktop_sidebar_open': true,
      });
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        debugDefaultTargetPlatformOverride = null;
      });

      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: DesktopAppFrame(
            child: ReaderPage(
              bookId: 'book-mini',
              title: '摸鱼测试书',
              chapters: _chapters,
              startIndex: 0,
              localOnly: true,
              readerStore: MemoryReaderStore(),
              chapterLoader: _longChapterLoader,
            ),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      // Before: the desktop sidebar and More menu are visible. Mini-window
      // stays in More unless the user pins it in the reader settings.
      expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      expect(
        find.byKey(const Key('desktop-reader-mini-window-toggle')),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('desktop-reader-more')));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const Key('desktop-reader-mini-window-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-desktop-chapter-sidebar')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('reader-mini-window-bar')), findsNothing);

      // Enter mini-window mode and shrink surface to mini size.
      await tester.tap(
        find.byKey(const Key('desktop-reader-mini-window-toggle')),
      );
      await pumpReaderAndSettle(tester);
      await tester.binding.setSurfaceSize(const Size(380, 520));
      await pumpReaderAndSettle(tester);

      expect(
        DesktopPlatform.miniWindowMode.value,
        DesktopMiniWindowMode.reader,
      );
      expect(DesktopPlatform.alwaysOnTop.value, isTrue);
      expect(find.byKey(const Key('desktop-window-bar')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-desktop-chapter-sidebar')),
        findsNothing,
      );
      expect(find.byKey(const Key('reader-mini-window-bar')), findsOneWidget);
      expect(find.byKey(const Key('reader-mini-pin')), findsOneWidget);
      expect(find.byKey(const Key('reader-mini-restore')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Spacebar paging works inside the mini-window!
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex,
        0,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex,
        1,
      );

      // Pin toggle works inside the mini-window.
      await tester.tap(find.byKey(const Key('reader-mini-pin')));
      await tester.pump();
      expect(DesktopPlatform.alwaysOnTop.value, isFalse);

      // Restore normal window via restore button.
      await tester.tap(find.byKey(const Key('reader-mini-restore')));
      await pumpReaderAndSettle(tester);
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      await pumpReaderAndSettle(tester);

      expect(DesktopPlatform.miniWindowMode.value, DesktopMiniWindowMode.none);
      expect(find.byKey(const Key('reader-mini-window-bar')), findsNothing);
      expect(find.byKey(const Key('desktop-window-bar')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('reader-desktop-chapter-sidebar')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await pumpReaderWidget(tester, const SizedBox.shrink());
    },
  );
}
