import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_status_bar.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/reader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  const screenSize = Size(400, 800);
  const safePadding = EdgeInsets.only(top: 32, bottom: 24);
  final fullRect = Offset.zero & screenSize;
  final overlayFinder = find.byKey(
    const ValueKey('reader-full-page-turn-overlay'),
  );
  final surfaceFinder = find.byKey(const ValueKey('reader-page-surface'));

  Future<void> pumpFullPageReader(
    WidgetTester tester, {
    required ReaderPageTurnStyle style,
    int chapterCount = 2,
    int paragraphsPerChapter = 60,
  }) async {
    SharedPreferences.setMockInitialValues({
      'reader_page_mode': 'paged',
      'reader_page_turn_style': style.name,
      'reader_info_mode': 'detailed',
      'reader_show_reading_info': true,
    });
    await tester.binding.setSurfaceSize(screenSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final chapters = [
      for (var i = 0; i < chapterCount; i++)
        Chapter(
          itemId: 'c-${i + 1}',
          title: '第${i + 1}章 山中来信',
          volumeName: '正文',
        ),
    ];
    await pumpReaderWidget(
      tester,
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(padding: safePadding, viewPadding: safePadding),
          child: child!,
        ),
        home: ReaderPage(
          bookId: 'full-page-turn-test',
          title: '整页翻页测试',
          chapters: chapters,
          startIndex: 0,
          readerStore: MemoryReaderStore(),
          chapterCache: MemoryChapterCache(),
          chapterLoader: (chapter) async => List.generate(
            paragraphsPerChapter,
            (index) =>
                '${chapter.title} 第$index段：清晨的风从窗边吹来，带着山间草木的清香，林舟推开木窗望向远山。',
          ).join('\n\n'),
        ),
      ),
    );
    await pumpReaderAndSettle(tester);
  }

  testWidgets('仿真翻页将页眉、正文与页脚整页一起卷动，结束后恢复单状态栏', (tester) async {
    await pumpFullPageReader(tester, style: ReaderPageTurnStyle.curl);

    final bodyRect = tester.getRect(surfaceFinder);
    expect(bodyRect.top, greaterThan(safePadding.top));
    expect(bodyRect.bottom, lessThan(screenSize.height - safePadding.bottom));
    expect(overlayFinder, findsNothing);
    expect(find.byType(ReaderStatusBar), findsOneWidget);

    final gesture = await tester.startGesture(bodyRect.center);
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-120, 0));
    await tester.pump();

    expect(overlayFinder, findsOneWidget);
    expect(tester.getRect(overlayFinder), fullRect);
    final curlFinder = find.descendant(
      of: overlayFinder,
      matching: find.byType(ReaderPageCurl),
    );
    expect(curlFinder, findsOneWidget);
    expect(tester.getRect(curlFinder), fullRect);

    final overlayStatusBars = tester
        .widgetList<ReaderStatusBar>(
          find.descendant(
            of: overlayFinder,
            matching: find.byType(ReaderStatusBar),
          ),
        )
        .toList();
    expect(overlayStatusBars.map((bar) => bar.pageIndex), containsAll([0, 1]));
    expect(
      find.descendant(of: overlayFinder, matching: find.text('整页翻页测试')),
      findsWidgets,
    );

    await gesture.up();
    await pumpReaderAndSettle(tester);

    expect(overlayFinder, findsNothing);
    expect(find.byType(ReaderPageCurl), findsNothing);
    final settledStatus = tester.widget<ReaderStatusBar>(
      find.byType(ReaderStatusBar),
    );
    expect(settledStatus.pageIndex, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖翻页时旧页含页眉页脚一起移开，露出静止的新页', (tester) async {
    await pumpFullPageReader(tester, style: ReaderPageTurnStyle.cover);

    final bodyRect = tester.getRect(surfaceFinder);
    expect(overlayFinder, findsNothing);

    final gesture = await tester.startGesture(
      bodyRect.centerRight - const Offset(20, 0),
    );
    await gesture.moveBy(const Offset(-160, 0));
    await tester.pump();

    expect(overlayFinder, findsOneWidget);
    expect(tester.getRect(overlayFinder), fullRect);

    final bars = find.descendant(
      of: overlayFinder,
      matching: find.byType(ReaderStatusBar),
    );
    expect(bars, findsNWidgets(2));
    final outgoingRect = tester.getRect(bars.at(0));
    final incomingRect = tester.getRect(bars.at(1));
    expect(tester.widget<ReaderStatusBar>(bars.at(0)).pageIndex, 0);
    expect(tester.widget<ReaderStatusBar>(bars.at(1)).pageIndex, 1);
    expect(outgoingRect.left, closeTo(-160, 1.0));
    expect(incomingRect.left, closeTo(0, 1.0));

    final headers = find.descendant(
      of: overlayFinder,
      matching: find.text('整页翻页测试'),
    );
    expect(headers, findsNWidgets(2));
    expect(tester.getTopLeft(headers.at(0)).dx, closeTo(20 - 160, 1.0));
    expect(tester.getTopLeft(headers.at(1)).dx, closeTo(20, 1.0));

    await gesture.moveBy(const Offset(-160, 0));
    await gesture.up();
    await pumpReaderAndSettle(tester);

    expect(overlayFinder, findsNothing);
    expect(
      tester.widget<ReaderStatusBar>(find.byType(ReaderStatusBar)).pageIndex,
      1,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('平移翻页时新旧两页的页眉、正文与页脚同步水平平移', (tester) async {
    await pumpFullPageReader(tester, style: ReaderPageTurnStyle.slide);

    final bodyRect = tester.getRect(surfaceFinder);
    expect(overlayFinder, findsNothing);

    final gesture = await tester.startGesture(
      bodyRect.centerRight - const Offset(20, 0),
    );
    await gesture.moveBy(const Offset(-160, 0));
    await tester.pump();

    expect(overlayFinder, findsOneWidget);
    expect(tester.getRect(overlayFinder), fullRect);

    final bars = find.descendant(
      of: overlayFinder,
      matching: find.byType(ReaderStatusBar),
    );
    expect(bars, findsNWidgets(2));
    final outgoingRect = tester.getRect(bars.at(0));
    final incomingRect = tester.getRect(bars.at(1));
    expect(tester.widget<ReaderStatusBar>(bars.at(0)).pageIndex, 0);
    expect(tester.widget<ReaderStatusBar>(bars.at(1)).pageIndex, 1);
    expect(outgoingRect.left, closeTo(-160, 4.0));
    expect(incomingRect.left, closeTo(screenSize.width - 160, 4.0));

    final headers = find.descendant(
      of: overlayFinder,
      matching: find.text('整页翻页测试'),
    );
    expect(headers, findsNWidgets(2));
    expect(tester.getTopLeft(headers.at(0)).dx, closeTo(-160 + 20, 4.0));
    expect(
      tester.getTopLeft(headers.at(1)).dx,
      closeTo(screenSize.width - 160 + 20, 4.0),
    );

    await gesture.moveBy(const Offset(-160, 0));
    await gesture.up();
    await pumpReaderAndSettle(tester);

    expect(overlayFinder, findsNothing);
    expect(
      tester.widget<ReaderStatusBar>(find.byType(ReaderStatusBar)).pageIndex,
      1,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨章仿真翻页时旧章与新章页眉/页脚整页一起卷动', (tester) async {
    await pumpFullPageReader(
      tester,
      style: ReaderPageTurnStyle.curl,
      paragraphsPerChapter: 2,
    );

    final pager = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    unawaited(pager.turnPage(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(overlayFinder, findsOneWidget);
    expect(tester.getRect(overlayFinder), fullRect);
    final curlFinder = find.descendant(
      of: overlayFinder,
      matching: find.byType(ReaderPageCurl),
    );
    expect(curlFinder, findsOneWidget);
    expect(tester.getRect(curlFinder), fullRect);
    expect(
      find.descendant(of: overlayFinder, matching: find.text('第1章 山中来信')),
      findsWidgets,
    );
    // Header + chapter heading inside the incoming page both show the new title.
    expect(
      find.descendant(of: overlayFinder, matching: find.text('第2章 山中来信')),
      findsNWidgets(2),
    );
    final overlayStatusBars = tester
        .widgetList<ReaderStatusBar>(
          find.descendant(
            of: overlayFinder,
            matching: find.byType(ReaderStatusBar),
          ),
        )
        .toList();
    expect(
      overlayStatusBars.map((bar) => bar.chapterIndex),
      containsAll([0, 1]),
    );

    await pumpReaderAndSettle(tester);

    expect(overlayFinder, findsNothing);
    final settledStatus = tester.widget<ReaderStatusBar>(
      find.byType(ReaderStatusBar),
    );
    expect(settledStatus.chapterIndex, 1);
    expect(tester.takeException(), isNull);
  });
}
