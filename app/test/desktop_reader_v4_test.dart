import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/reader/desktop_reader_layout.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/reader/desktop_reader_top_bar.dart';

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

  DesktopReaderLayout layout(
    double width, {
    bool directory = false,
    bool comments = false,
    bool spread = false,
  }) {
    return DesktopReaderLayout.resolve(
      view: Size(width, 800),
      directory: directory,
      comments: comments,
      directoryWidth: 272,
      commentsWidth: 416,
      pageWidth: 1040,
      spreadAt: (s) => spread && s.width >= 1200,
      protectSpread: true,
    );
  }

  test('panels use the margins before moving text or reducing its width', () {
    final plain = layout(1920);
    final both = layout(1920, directory: true, comments: true);
    expect(both.width, plain.width);
    expect(both.left, plain.left);
    expect(both.directoryWidth, 272);
    expect(both.commentsWidth, 416);
    final laptop = layout(1240, directory: true, comments: true);
    expect(laptop.width, 552);
    expect(laptop.left, 272);
    final tight = layout(1100, directory: true, comments: true);
    expect(tight.directoryWidth, 0);
    expect(tight.commentsWidth, 416);
    expect(layout(800, comments: true).canDockComments, isFalse);
    expect(
      layout(1280, directory: true, spread: true).canDockDirectory,
      isFalse,
    );
  });

  Future<void> open(
    WidgetTester tester,
    TargetPlatform platform, {
    bool sidebar = false,
    bool withFrame = false,
    Size size = const Size(1440, 900),
  }) async {
    DesktopPlatform.instance.resetWindowStateForTest();
    DesktopShellState.reset();
    debugDefaultTargetPlatformOverride = platform;
    await tester.binding.setSurfaceSize(size);
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      DesktopPlatform.instance.resetWindowStateForTest();
      DesktopShellState.reset();
      await tester.binding.setSurfaceSize(null);
    });
    setSingleChapterPrefs({
      'reader_page_mode': 'scroll',
      'reader_desktop_sidebar_open': sidebar,
    });
    await pumpReaderWidget(
      tester,
      MaterialApp(
        builder: withFrame
            ? (_, child) => DesktopAppFrame(child: child!)
            : null,
        home: ReaderPage(
          bookId: 'desktop-v4',
          title: '雾港电台',
          chapters: _chapters,
          startIndex: 0,
          localOnly: true,
          readerStore: MemoryReaderStore(),
          chapterLoader: _longChapterLoader,
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
  }

  Finder byId(String id) => find.byKey(ValueKey('desktop-reader-$id'));

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  ]) {
    testWidgets('$platform dock follows pointer without resizing the page', (
      tester,
    ) async {
      await open(tester, platform);
      expect(find.byType(DesktopReaderTopBar), findsOneWidget);
      expect(byId('dock'), findsNothing);
      final page = tester.getRect(byId('page'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: page.center);
      await mouse.moveTo(page.bottomCenter - const Offset(0, 14));
      await tester.pump();
      expect(tester.getSize(byId('dock')).height, 48);
      expect(tester.getRect(byId('page')), page);
      expect(find.text('Aa'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-listen-entry')), findsNothing);
      for (final action in ['auto', 'listen', 'style', 'settings']) {
        expect(byId(action), findsOneWidget);
      }
      await mouse.moveTo(page.center);
      await tester.pump();
      expect(byId('dock'), findsNothing);
      await mouse.removePointer();
    });
  }

  testWidgets(
    'resize only commits on release and narrow width retains controls',
    (tester) async {
      await open(tester, TargetPlatform.windows, sidebar: true);
      final sidebar = find.byKey(
        const ValueKey('reader-desktop-chapter-sidebar'),
      );
      final initial = tester.getSize(sidebar).width;
      final handle = find.byKey(const ValueKey('desktop-directory-divider'));
      final drag = await tester.startGesture(tester.getCenter(handle));
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(tester.getSize(sidebar).width, initial);
      await drag.up();
      await pumpReaderAndSettle(tester);
      expect(tester.getSize(sidebar).width, initial + 40);
      await tester.binding.setSurfaceSize(const Size(480, 720));
      await pumpReaderAndSettle(tester);
      expect(sidebar, findsNothing);
      await tester.tapAt(tester.getCenter(byId('page')));
      await pumpReaderAndSettle(tester);
      expect(byId('settings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Aa previews font size and links to all five sections', (
    tester,
  ) async {
    await open(tester, TargetPlatform.windows, withFrame: true);
    await tester.tapAt(tester.getCenter(byId('page')));
    await pumpReaderAndSettle(tester);
    await tester.tap(byId('style'));
    await pumpReaderAndSettle(tester);
    final slider = find.byKey(const ValueKey('desktop-slider-字号'));
    expect(find.text('快速排版'), findsOneWidget);
    expect(
      tester
          .getBottomLeft(find.byKey(const ValueKey('desktop-quick-layout')))
          .dy,
      lessThan(tester.getTopLeft(byId('dock')).dy),
    );
    final initial = tester.widget<Slider>(slider).value;
    await tester.tapAt(
      tester.getRect(slider).centerRight - const Offset(25, 0),
    );
    await pumpReaderAndSettle(tester);
    expect(tester.widget<Slider>(slider).value, isNot(initial));
    await tester.tap(find.text('进阶排版'));
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('desktop-settings-0')), findsOneWidget);
    const panels = ['翻页与操作', '阅读辅助', '正文处理', '工具栏自定义'];
    for (final (index, label) in panels.indexed) {
      await tester.tap(find.text(label).first);
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(ValueKey('desktop-settings-${index + 1}')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byTooltip('关闭阅读设置'));
    await pumpReaderAndSettle(tester);
    expect(find.text('阅读设置'), findsNothing);
  });

  testWidgets('listening menu routes to assistance without starting playback', (
    tester,
  ) async {
    await open(tester, TargetPlatform.linux);
    await tester.tapAt(tester.getCenter(byId('page')));
    await pumpReaderAndSettle(tester);
    await tester.tap(byId('listen-more'));
    await pumpReaderAndSettle(tester);
    expect(find.text('听书方式'), findsOneWidget);
    await tester.tap(find.text('听书设置'));
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('desktop-settings-2')), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('$platform tablet keeps touch reader', (tester) async {
      await open(tester, platform, sidebar: true);
      expect(find.byType(DesktopReaderTopBar), findsNothing);
      expect(byId('page'), findsNothing);
      await tester.tapAt(const Offset(720, 450));
      await pumpReaderAndSettle(tester);
      expect(byId('dock'), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-desktop-chapter-sidebar')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
