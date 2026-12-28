import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_text_selection.dart';

void main() {
  for (final style in [ReaderPageTurnStyle.cover, ReaderPageTurnStyle.none]) {
    testWidgets(
      'queued ${style.name} turn continues after chapter settles without a host rebuild',
      (tester) async {
        final pages = <int>[];
        await _pumpPager(
          tester,
          style,
          chapterQueue: [1],
          onPageChanged: pages.add,
        );
        await tester.pumpAndSettle();
        final pager = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        expect(pages, [2]);
        expect(pager.currentPage, 2);
        expect(pager.pendingTurnDirections, isEmpty);
        expect(pager.isTurning, isFalse);
      },
    );
  }

  testWidgets('first cover turn after switching style during a slide drag', (
    tester,
  ) async {
    final style = await _pumpPager(tester, ReaderPageTurnStyle.slide);
    final pager = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    final viewport = find.byType(PageView);
    final gesture = await tester.startGesture(tester.getCenter(viewport));
    await gesture.moveBy(const Offset(-75, 0));
    await tester.pump();
    expect(pager.isTurning, isTrue);

    style.value = ReaderPageTurnStyle.cover;
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(pager.isTurning, isFalse);
    expect(pager.currentPage, 1);

    await tester.drag(viewport, const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(pager.currentPage, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unmarked adjacent pages skip selection painters', (
    tester,
  ) async {
    final geometry = ReaderSelectionGeometry();
    await _pumpPager(
      tester,
      ReaderPageTurnStyle.slide,
      selectionScope: ReaderSelectionScope(
        geometry: geometry,
        washColor: Colors.yellow,
        handleColor: Colors.black,
        underlineColor: Colors.black,
        narrationColor: Colors.yellow,
      ),
    );
    expect(find.byType(ReaderBlockMarkLayer), findsWidgets);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is ReaderBlockMarkPainter,
      ),
      findsNothing,
    );
    final layer = tester.widget<ReaderBlockMarkLayer>(
      find.byType(ReaderBlockMarkLayer).first,
    );
    final entry = geometry.entryFor(layer.block.index);
    expect(entry, isNotNull);
    expect(entry!.painter.height, greaterThan(0));
  });

  testWidgets(
    'explicit no-animation honours short advances and retreats without painting a transition',
    (tester) async {
      final pages = <int>[];
      await _pumpPager(
        tester,
        ReaderPageTurnStyle.none,
        onPageChanged: pages.add,
      );
      final view = find.byType(PageView);
      final controller = tester.widget<PageView>(view).controller!;
      final first = await tester.startGesture(tester.getCenter(view));
      await first.moveBy(const Offset(-50, 0));
      await tester.pump();
      expect(controller.page, 1);
      await first.up();
      expect(controller.page, 2);
      final second = await tester.startGesture(tester.getCenter(view));
      await second.moveBy(const Offset(260, 0));
      await second.moveBy(const Offset(-30, 0));
      await second.up();
      await tester.pumpAndSettle();
      expect(pages, [2]);
      expect(controller.page, 2);
    },
  );

  for (final style in ReaderPageTurnStyle.values) {
    testWidgets('$style slow reversal accumulates beyond finger jitter', (
      tester,
    ) async {
      final pages = <int>[];
      await _pumpPager(tester, style, onPageChanged: pages.add);
      final state = tester.state<ReaderPagedViewState>(
        find.byType(ReaderPagedView),
      );
      final center = tester.getCenter(find.byType(PageView));
      for (final sign in [-1, 1]) {
        final drag = await tester.startGesture(center);
        await drag.moveBy(Offset(sign * 90.0, 0));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await drag.moveBy(Offset(-sign * 1.0, 0));
        }
        await drag.up();
        // Interrupt the pending settle before a texture capture can finish.
        final next = await tester.startGesture(center);
        expect(state.currentPage, 1);
        expect(pages, isEmpty);
        await next.cancel();
        await tester.pumpAndSettle();
      }
      final advance = await tester.startGesture(center);
      await advance.moveBy(const Offset(-90, 0));
      await advance.moveBy(const Offset(26, 0));
      for (var i = 0; i < 8; i++) {
        await advance.moveBy(const Offset(-1, 0));
      }
      await advance.moveBy(const Offset(1.5, 0));
      await advance.up();
      final stop = await tester.startGesture(center);
      expect(pages, [2]);
      await stop.cancel();
      await tester.pumpAndSettle();
      expect(state.isTurning, isFalse);
    });

    testWidgets(
      '$style system cancel past midpoint rolls back on immediate takeover',
      (tester) async {
        final pages = <int>[];
        await _pumpPager(tester, style, onPageChanged: pages.add);
        final view = find.byType(PageView);
        final state = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        final start = tester.getRect(view).centerRight - const Offset(15, 0);
        final first = await tester.startGesture(start);
        await first.moveBy(const Offset(-300, 0));
        await tester.pump();
        await first.cancel();
        final second = await tester.startGesture(start);
        expect(state.currentPage, 1);
        expect(pages, isEmpty);
        await second.cancel();
        await tester.pumpAndSettle();
        expect(state.currentPage, 1);
        expect(state.isTurning, isFalse);
        expect(pages, isEmpty);
      },
    );
  }

  for (final style in [
    ReaderPageTurnStyle.slide,
    ReaderPageTurnStyle.cover,
    ReaderPageTurnStyle.curl,
  ]) {
    testWidgets('$style keys turn in 100ms without queuing repeats', (
      tester,
    ) async {
      final pages = <int>[];
      await _pumpPager(tester, style, onPageChanged: pages.add);
      final state = tester.state<ReaderPagedViewState>(
        find.byType(ReaderPagedView),
      );
      unawaited(state.turnPage(1, fromKey: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(state.isTurning, isTrue);
      await state.turnPage(1, fromKey: true);
      expect(pages, isEmpty);
      await tester.pump(const Duration(milliseconds: 51));
      expect(pages, [2]);
      await tester.pumpAndSettle();
      expect(state.currentPage, 2);
      expect(state.pendingTurnDirections, isEmpty);
    });
  }

  for (final style in [ReaderPageTurnStyle.slide, ReaderPageTurnStyle.cover]) {
    testWidgets(
      '$style short drag completes linearly, retreat cancels even past halfway',
      (tester) async {
        final pages = <int>[];
        await _pumpPager(tester, style, onPageChanged: pages.add);
        final view = find.byType(PageView);
        final controller = tester.widget<PageView>(view).controller!;
        final rect = tester.getRect(view);
        final first = await tester.startGesture(rect.center);
        await first.moveBy(Offset(-rect.width * .2, 0));
        await tester.pump();
        await first.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(controller.page, closeTo(1.6, .005));
        await tester.pump(const Duration(milliseconds: 120));
        expect(controller.page, closeTo(2, .005));
        final back = await tester.startGesture(
          rect.centerLeft + const Offset(10, 0),
        );
        await back.moveBy(Offset(rect.width * .8, 0));
        await tester.pump();
        await back.moveBy(Offset(-rect.width * .1, 0));
        await tester.pump();
        await back.up();
        await tester.pumpAndSettle();
        expect(controller.page, 2);
        expect(pages, [2]);
      },
    );

    testWidgets(
      '$style interruption honours the release direction before the midpoint',
      (tester) async {
        await _pumpPager(tester, style);
        final view = find.byType(PageView);
        final state = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        unawaited(state.turnPage(1));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final next = await tester.startGesture(tester.getCenter(view));
        expect(state.currentPage, 2);
        await next.moveBy(const Offset(-320, 0));
        await next.moveBy(const Offset(40, 0));
        await next.up();
        final third = await tester.startGesture(tester.getCenter(view));
        expect(state.currentPage, 2);
        expect(state.pendingTurnDirections, isEmpty);
        await third.cancel();
        await tester.pumpAndSettle();
        expect(state.currentPage, 2);
        expect(state.isTurning, isFalse);
      },
    );

    for (final waitForSettle in [false, true]) {
      testWidgets(
        '$style two real swipes advance twice (wait for settle: $waitForSettle)',
        (tester) async {
          await _pumpPager(tester, style);
          final view = find.byType(PageView);
          final controller = tester.widget<PageView>(view).controller!;
          final pager = tester.state<ReaderPagedViewState>(
            find.byType(ReaderPagedView),
          );
          final viewport = tester.getRect(view);
          final start = viewport.centerRight - const Offset(50, 0);
          final first = await tester.createGesture();
          await first.down(
            start,
            timeStamp: tester.binding.currentSystemFrameTimeStamp,
          );
          for (var sample = 0; sample < 3; sample++) {
            await tester.pump(const Duration(milliseconds: 16));
            await first.moveBy(
              Offset(-viewport.width * .2, 0),
              timeStamp: tester.binding.currentSystemFrameTimeStamp,
            );
          }
          expect(controller.page, closeTo(1.6, .01));
          await first.up(timeStamp: tester.binding.currentSystemFrameTimeStamp);
          expect(controller.position.isScrollingNotifier.value, isTrue);

          if (waitForSettle) {
            await tester.pumpAndSettle();
            expect(controller.page, 2);
            expect(controller.position.isScrollingNotifier.value, isFalse);
          }
          final second = await tester.createGesture();
          await second.down(
            start,
            timeStamp: tester.binding.currentSystemFrameTimeStamp,
          );
          for (var sample = 0; sample < 3; sample++) {
            await tester.pump(const Duration(milliseconds: 16));
            await second.moveBy(
              Offset(-viewport.width * .8 / 3, 0),
              timeStamp: tester.binding.currentSystemFrameTimeStamp,
            );
          }
          await second.up(
            timeStamp: tester.binding.currentSystemFrameTimeStamp,
          );
          await tester.pumpAndSettle();

          expect(controller.page, 3);
          expect(pager.isTurning, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '$style held interrupting pointer turns exactly once after settling',
      (tester) async {
        await _pumpPager(tester, style);
        final view = find.byType(PageView);
        final controller = tester.widget<PageView>(view).controller!;
        final pager = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        final viewport = tester.getRect(view);
        final firstTurn = pager.turnPage(1);
        await tester.pump(const Duration(milliseconds: 16));
        expect(controller.position.isScrollingNotifier.value, isTrue);
        final gesture = await tester.startGesture(
          viewport.centerRight - const Offset(50, 0),
        );

        // Only pointer down happens during the first turn. Moving after it
        // finishes must retain the captured gesture instead of also dragging.
        await tester.pumpAndSettle();
        await firstTurn;
        expect(controller.page, 2);
        expect(controller.position.isScrollingNotifier.value, isFalse);
        await gesture.moveBy(Offset(-viewport.width, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(controller.page, 3);
        expect(pager.isTurning, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '$style interrupted swipe tracks the finger and release schedules a frame',
      (tester) async {
        await _pumpPager(tester, style);
        final view = find.byType(PageView);
        final controller = tester.widget<PageView>(view).controller!;
        final pager = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        final viewport = tester.getRect(view);
        final firstTurn = pager.turnPage(1);
        await tester.pump(const Duration(milliseconds: 16));
        final gesture = await tester.startGesture(
          viewport.centerRight - const Offset(50, 0),
        );
        await gesture.moveBy(Offset(-viewport.width * .6, 0));

        // A held second swipe moves the page immediately and waits for release.
        await tester.pumpAndSettle();
        await firstTurn;
        expect(controller.page, closeTo(2.6, .001));
        expect(controller.position.isScrollingNotifier.value, isTrue);
        expect(pager.pendingTurnDirections, isEmpty);
        expect(tester.binding.hasScheduledFrame, isFalse);
        await gesture.up();
        // Check before pumping: pumpAndSettle would supply a frame itself and
        // conceal a release that failed to start the settling animation.
        expect(tester.binding.hasScheduledFrame, isTrue);
        await tester.pumpAndSettle();

        expect(controller.page, 3);
        expect(pager.isTurning, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('$style rapid reversals reuse the active pair and settle', (
      tester,
    ) async {
      await _pumpPager(tester, style);
      final view = find.byType(PageView);
      final controller = tester.widget<PageView>(view).controller!;
      final pager = tester.state<ReaderPagedViewState>(
        find.byType(ReaderPagedView),
      );
      final width = controller.position.viewportDimension;
      for (var attempt = 0; attempt < 12; attempt++) {
        final backward = attempt.isEven;
        // Interrupt a snap while the old page still owns the midpoint.
        controller.jumpTo(width * (backward ? 1.2 : 1.8));
        final gesture = await tester.startGesture(tester.getCenter(view));
        await gesture.moveBy(Offset(backward ? 270 : -270, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(controller.page, closeTo(backward ? 1 : 2, .001));
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 16));
        expect(pager.isTurning, isFalse);
      }
      expect(tester.takeException(), isNull);
    });

    for (final direction in [1, -1]) {
      for (final startX in [40.0, 140.0, 280.0, 360.0]) {
        testWidgets('$style 翻页从屏幕边沿滑入，与触点无关（direction $direction x=$startX）', (
          tester,
        ) async {
          await _pumpPager(tester, style);
          final viewport = tester.getRect(find.byType(PageView));
          final seamPage = direction > 0 ? 2 : 1;
          final gesture = await tester.startGesture(
            viewport.topLeft + Offset(startX, 300),
          );
          // 位移从「起手点以来的手指位移」算，因此接缝位置只跟拖了多远
          // 有关，跟手指按在屏幕哪个位置无关：下一页的左缘从右缘进入、
          // 上一页的右缘从左缘进入，中途反向也按位移退回去。
          for (final distance in [24.0, 60.0, 40.0]) {
            await gesture.moveTo(
              viewport.topLeft + Offset(startX - direction * distance, 300),
            );
            await tester.pump();
            final seam = style == ReaderPageTurnStyle.cover
                ? tester.getTopRight(
                    find.byKey(ValueKey('reader-text-page-${seamPage - 1}')),
                  )
                : tester.getTopLeft(
                    find.byKey(ValueKey('reader-text-page-$seamPage')),
                  );
            if (style == ReaderPageTurnStyle.cover) {
              final fixed = tester.getTopLeft(
                find.byKey(ValueKey('reader-text-page-$seamPage')),
              );
              expect(fixed.dx, closeTo(viewport.left, .1));
            }
            final expected = direction > 0
                ? viewport.right - distance
                : viewport.left + distance;
            expect(seam.dx, closeTo(expected, 0.1));
          }
          // 拖过屏宽一半以上再松手，翻页完成。
          await gesture.moveTo(
            viewport.topLeft + Offset(startX - direction * 320, 300),
          );
          await tester.pump();
          await gesture.up();
          await tester.pumpAndSettle();
          final controller = tester
              .widget<PageView>(find.byType(PageView))
              .controller!;
          expect(controller.page, (direction > 0 ? 2 : 0).toDouble());
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('$style drag cancellation allows another page turn', (
      tester,
    ) async {
      await _pumpPager(tester, style);
      final viewport = tester.getRect(find.byType(PageView));
      final gesture = await tester.startGesture(viewport.center);
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      await gesture.moveTo(Offset(viewport.right - 40, viewport.center.dy));
      await tester.pump();
      await gesture.cancel();
      await tester.pumpAndSettle();
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      expect(controller.page, 1);
      unawaited(
        tester
            .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
            .turnPage(1),
      );
      await tester.pumpAndSettle();
      expect(controller.page, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$style dragging outside the viewport cannot skip a page', (
      tester,
    ) async {
      await _pumpPager(tester, style);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PageView)),
      );
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-900, 0));
      await tester.pump();
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      expect(controller.page, 2);
      await tester
          .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
          .turnPage(1);
      await tester.pump();
      expect(controller.page, 2);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(controller.page, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$style can unmount during a drag', (tester) async {
      await _pumpPager(tester, style);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PageView)),
      );
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    for (final direction in [1, -1]) {
      testWidgets('$style fast release $direction never reveals a third page', (
        tester,
      ) async {
        await _pumpPager(tester, style);
        final controller = tester
            .widget<PageView>(find.byType(PageView))
            .controller!;
        final from = direction > 0 ? 1 : 2;
        controller.jumpToPage(from);
        await tester.pump();
        final positions = <double>[];
        controller.addListener(() => positions.add(controller.page!));

        // Release before reaching the edge so the fling still has velocity.
        await tester.fling(
          find.byType(PageView),
          Offset(-direction * 150, 0),
          8000,
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 8));

        expect(positions, isNotEmpty);
        expect(positions, everyElement(inInclusiveRange(1.0, 2.0)));
        expect(controller.page, from + direction);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$style fast drag $direction turns only one page', (
        tester,
      ) async {
        await _pumpPager(tester, style);
        final controller = tester
            .widget<PageView>(find.byType(PageView))
            .controller!;
        final from = direction > 0 ? 1 : 2;
        controller.jumpToPage(from);
        await tester.pump();
        await tester.fling(
          find.byType(PageView),
          Offset(-direction * 600, 0),
          1500,
        );
        await tester.pumpAndSettle();
        expect(controller.page, from + direction);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

Future<ValueNotifier<ReaderPageTurnStyle>> _pumpPager(
  WidgetTester tester,
  ReaderPageTurnStyle initialStyle, {
  ReaderSelectionScope? selectionScope,
  ValueChanged<int>? onPageChanged,
  List<int>? chapterQueue,
}) async {
  final style = ValueNotifier(initialStyle);
  addTearDown(style.dispose);
  await tester.binding.setSurfaceSize(const Size(600, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final layout = ReaderChapterLayout(
    title: '第一章 测试',
    content: ChapterContent(
      blocks: [
        for (var i = 0; i < 60; i++)
          ChapterParagraph('清晨的风从窗边吹来，带着山间草木的清香。林舟推开木窗。'),
      ],
    ),
    spec: ReaderLayoutSpec(
      viewport: const Size(400, 800),
      textScaler: TextScaler.noScaling,
      preferences: const ReaderPreferences(),
      fontFamily: null,
    ),
  );
  expect(layout.pages.length, greaterThan(3));
  final chapterTurn = chapterQueue == null
      ? null
      : ReaderChapterTurn(
          direction: 1,
          page: layout.pages.last,
          spec: layout.spec,
          queuedDirections: chapterQueue,
        );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 100),
          child: ValueListenableBuilder(
            valueListenable: style,
            builder: (context, value, _) => ReaderPagedView(
              layout: layout,
              chapterTurn: chapterTurn,
              pageIndex: 1,
              hasPreviousChapter: true,
              hasNextChapter: true,
              onPageChanged: onPageChanged ?? (_) {},
              onBoundary: (_) async {},
              onDragStart: () {},
              turnStyle: value,
              backgroundColor: Colors.white,
              selectionScope: selectionScope,
            ),
          ),
        ),
      ),
    ),
  );
  return style;
}
