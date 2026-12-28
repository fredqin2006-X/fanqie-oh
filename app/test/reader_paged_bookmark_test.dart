import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_bookmark_ribbon.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

const _savedKey = ValueKey('reader-bookmark-saved-ribbon');
const _oldColor = Colors.orange;
const _newColor = Colors.blue;
const _turnCaptureKey = ValueKey('reader-turn-capture');
const _turnViewport = Rect.fromLTWH(80, 80, 240, 260);
const _outsideColor = Color(0xffd6edac);
const _pageColor = Color(0xffe5f6ff);

void main() {
  for (final style in [ReaderPageTurnStyle.slide, ReaderPageTurnStyle.cover]) {
    for (final direction in [1, -1]) {
      testWidgets(
        '$style bookmark stays with its page during drag $direction',
        (tester) async {
          await _pumpPager(tester, style);
          final viewport = tester.getRect(find.byType(PageView));
          final ribbon = find.byKey(_savedKey);
          final origin = tester.getTopLeft(ribbon);
          final gesture = await tester.startGesture(viewport.center);
          await gesture.moveBy(Offset(-direction * 80, 0));
          await tester.pump();
          await gesture.moveBy(Offset(-direction * 40, 0));
          await tester.pump();

          final page = find.byKey(const ValueKey('reader-text-page-1'));
          final pageLeft = tester.getTopLeft(page).dx;
          expect(ribbon, findsOneWidget);
          expect(
            tester.getTopLeft(ribbon).dx,
            closeTo(pageLeft + viewport.width - 14, 0.1),
          );
          // Backward cover brings back the previous sheet over the pinned page.
          final expectedShift =
              style == ReaderPageTurnStyle.cover && direction < 0
              ? 0.0
              : -direction * 120.0;
          expect(
            tester.getTopLeft(ribbon).dx,
            closeTo(origin.dx + expectedShift, 0.1),
          );
          final incoming = find.byKey(
            ValueKey('reader-text-page-${1 + direction}'),
          );
          expect(incoming, findsOneWidget);

          // Retreat beyond the starting point, then cancel: the same bookmark
          // must return with the page and no mark may remain on its neighbour.
          await gesture.moveTo(viewport.center + Offset(direction * 20, 0));
          await tester.pump();
          await gesture.cancel();
          await tester.pumpAndSettle();
          expect(
            tester
                .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
                .currentPage,
            1,
          );
          expect(ribbon, findsOneWidget);
          expect(tester.getTopLeft(ribbon).dx, closeTo(origin.dx, 0.1));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'curl includes the mark on both outgoing faces and cancels cleanly',
    (tester) async {
      await _pumpPager(tester, ReaderPageTurnStyle.curl);
      final origin = tester.getTopLeft(find.byKey(_savedKey));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PageView)),
      );
      await gesture.moveBy(const Offset(-40, 0));
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();

      final curlFinder = find.byType(ReaderPageCurl);
      final curl = tester.widget<ReaderPageCurl>(curlFinder);
      expect(curl.progress, greaterThan(0));
      expect(curl.progress, lessThan(1));
      final outgoingMarks = find.descendant(
        of: curlFinder,
        matching: find.byKey(_savedKey),
      );
      // The front and reflected back both use the outgoing page surface.
      expect(outgoingMarks, findsNWidgets(2));
      final positions = outgoingMarks.evaluate().map((element) {
        final box = element.findRenderObject()! as RenderBox;
        return box.localToGlobal(Offset.zero).dx;
      }).toList();
      expect((positions[0] - positions[1]).abs(), greaterThan(10));
      expect(
        find.descendant(
          of: find.byWidget(curl.incoming),
          matching: find.byKey(_savedKey),
        ),
        findsNothing,
      );

      await gesture.moveBy(const Offset(80, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPageCurl), findsNothing);
      expect(find.byKey(_savedKey), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(_savedKey)).dx,
        closeTo(origin.dx, 0.1),
      );
      expect(
        tester
            .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
            .currentPage,
        1,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final style in [
    ReaderPageTurnStyle.slide,
    ReaderPageTurnStyle.cover,
    ReaderPageTurnStyle.curl,
  ]) {
    for (final outgoingMarked in [true, false]) {
      testWidgets(
        '$style chapter snapshot keeps independent bookmark state ($outgoingMarked)',
        (tester) async {
          final oldLayout = _layout('旧章节', horizontalPadding: 8);
          final turn = ReaderChapterTurn(
            direction: 1,
            page: oldLayout.pages.last,
            spec: oldLayout.spec,
            bookmarked: outgoingMarked,
            bookmarkColor: _oldColor,
          );
          await _pumpPager(
            tester,
            style,
            bookmarkedPages: outgoingMarked ? const {} : const {1},
            chapterTurn: turn,
            horizontalPadding: 48,
          );
          await tester.pump(const Duration(milliseconds: 70));
          final oldMark = find.byWidgetPredicate(
            (widget) =>
                widget is ReaderBookmarkRibbon && widget.color == _oldColor,
          );
          final newMark = find.byWidgetPredicate(
            (widget) =>
                widget is ReaderBookmarkRibbon && widget.color == _newColor,
          );
          final viewport = tester.getRect(find.byType(PageView));
          if (outgoingMarked) {
            expect(newMark, findsNothing);
            for (final mark in tester.widgetList<ReaderBookmarkRibbon>(
              oldMark,
            )) {
              expect(mark.textInset, 8);
            }
            if (style == ReaderPageTurnStyle.curl) {
              expect(oldMark, findsNWidgets(2));
            } else {
              expect(oldMark, findsOneWidget);
              final x = tester.getTopLeft(oldMark).dx;
              expect(
                x,
                closeTo(viewport.right - 6 - viewport.width * 70 / 300, .1),
              );
            }
          } else {
            expect(oldMark, findsNothing);
            // One live destination and one animated destination surface.
            expect(newMark, findsNWidgets(2));
            for (final mark in tester.widgetList<ReaderBookmarkRibbon>(
              newMark,
            )) {
              expect(mark.textInset, 48);
            }
            if (style == ReaderPageTurnStyle.curl) {
              final curl = tester.widget<ReaderPageCurl>(
                find.byType(ReaderPageCurl),
              );
              expect(
                find.descendant(
                  of: find.byWidget(curl.outgoing),
                  matching: find.byKey(_savedKey),
                ),
                findsNothing,
              );
            }
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final inset in [8.0, 20.0, 48.0]) {
    testWidgets(
      'page ribbon stays in the $inset text margin with a right gap',
      (tester) async {
        await _pumpPager(
          tester,
          ReaderPageTurnStyle.slide,
          horizontalPadding: inset,
        );
        final page = tester.getRect(
          find.byKey(const ValueKey('reader-text-page-1')),
        );
        final ribbon = tester.getRect(find.byKey(_savedKey));
        expect(ribbon.right, lessThan(page.right));
        expect(ribbon.left, greaterThanOrEqualTo(page.right - inset + 2));
        expect(ribbon.width, inset == 8 ? 4 : 10);
        expect(
          tester.widget<ReaderBookmarkRibbon>(find.byKey(_savedKey)).textInset,
          inset,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final style in [
    ReaderPageTurnStyle.slide,
    ReaderPageTurnStyle.cover,
    ReaderPageTurnStyle.curl,
  ]) {
    for (final direction in [1, -1]) {
      for (final imageBackground in [false, true]) {
        final label =
            '${style.name}-${direction > 0 ? 'forward' : 'backward'}-'
            '${imageBackground ? 'image' : 'color'}';
        testWidgets(
          'chapter frame matches an in-chapter turn with a short last page ($label)',
          (tester) async {
            final layout = _shortLastPageLayout();
            expect(layout.pages, hasLength(2));
            expect(
              layout.pages.last.height,
              lessThan(layout.spec.pageHeight * .65),
            );
            final withinChapter = await _captureTurnFrame(
              tester,
              layout: layout,
              style: style,
              direction: direction,
              imageBackground: imageBackground,
              crossingChapter: false,
              label: 'within-$label',
            );
            final acrossChapter = await _captureTurnFrame(
              tester,
              layout: layout,
              style: style,
              direction: direction,
              imageBackground: imageBackground,
              crossingChapter: true,
              label: 'chapter-$label',
            );

            _expectViewportClipped(acrossChapter, label);
            // This area belongs to the short page throughout this frame. Its
            // blank paper must mask the long page beneath it, independently of
            // the reference comparison (cover/curl used to leak there too).
            _expectShortPageMasksText(withinChapter, 'within-$label');
            _expectShortPageMasksText(acrossChapter, 'chapter-$label');
            _expectSamePagePixels(withinChapter, acrossChapter, label);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets(
    'backward chapter cover slides the previous page over the pinned current page',
    (tester) async {
      final layout = _shortLastPageLayout();
      await _pumpTurnPager(
        tester,
        layout: layout,
        style: ReaderPageTurnStyle.cover,
        direction: -1,
        imageBackground: true,
        crossingChapter: true,
        bookmarks: true,
      );
      final oldMark = find.byWidgetPredicate(
        (widget) => widget is ReaderBookmarkRibbon && widget.color == _oldColor,
      );
      final newMarks = find.byWidgetPredicate(
        (widget) => widget is ReaderBookmarkRibbon && widget.color == _newColor,
      );
      expect(oldMark, findsOneWidget);
      // The destination remains mounted underneath its animated copy.
      expect(newMarks, findsNWidgets(2));
      final oldOrigin = tester.getTopLeft(oldMark).dx;
      await tester.pump(const Duration(milliseconds: 100));
      final distance = _turnViewport.width * (1 / 3);
      expect(tester.getTopLeft(oldMark).dx, closeTo(oldOrigin, .1));
      final positions = newMarks.evaluate().map((mark) {
        final box = mark.findRenderObject()! as RenderBox;
        return box.localToGlobal(Offset.zero).dx;
      }).toList()..sort();
      expect(
        positions.first,
        closeTo(oldOrigin - _turnViewport.width + distance, .1),
      );
      expect(positions.last, closeTo(oldOrigin, .1));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pager without bookmarked pages adds no decorations', (
    tester,
  ) async {
    await _pumpPager(
      tester,
      ReaderPageTurnStyle.slide,
      bookmarkedPages: const {},
    );
    expect(find.byType(ReaderBookmarkRibbon), findsNothing);
  });
}

Future<void> _pumpPager(
  WidgetTester tester,
  ReaderPageTurnStyle style, {
  Set<int> bookmarkedPages = const {1},
  ReaderChapterTurn? chapterTurn,
  double horizontalPadding = 20,
}) async {
  await tester.binding.setSurfaceSize(const Size(400, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderPagedView(
          layout: _layout('新章节', horizontalPadding: horizontalPadding),
          pageIndex: 1,
          hasPreviousChapter: true,
          hasNextChapter: true,
          onPageChanged: (_) {},
          onBoundary: (_) async {},
          onDragStart: () {},
          turnStyle: style,
          backgroundColor: Colors.white,
          bookmarkedPages: bookmarkedPages,
          bookmarkColor: _newColor,
          chapterTurn: chapterTurn,
        ),
      ),
    ),
  );
}

ReaderChapterLayout _layout(String title, {double horizontalPadding = 20}) {
  final layout = ReaderChapterLayout(
    title: title,
    content: ChapterContent(
      blocks: [
        for (var i = 0; i < 60; i++)
          ChapterParagraph('清晨的风从窗边吹来，带着山间草木的清香。林舟推开木窗。', paraIndex: i),
      ],
    ),
    spec: ReaderLayoutSpec(
      viewport: const Size(400, 800),
      textScaler: TextScaler.noScaling,
      preferences: ReaderPreferences(horizontalPadding: horizontalPadding),
      fontFamily: null,
    ),
  );
  assert(layout.pages.length > 2);
  return layout;
}

ReaderChapterLayout _shortLastPageLayout() => ReaderChapterLayout(
  title: '',
  content: ChapterContent(
    blocks: [ChapterParagraph(List.filled(132, 'M').join(), paraIndex: 0)],
  ),
  spec: ReaderLayoutSpec(
    viewport: _turnViewport.size,
    textScaler: TextScaler.noScaling,
    preferences: const ReaderPreferences(
      fontSize: 20,
      horizontalPadding: 16,
      verticalPadding: 16,
      firstLineIndent: false,
      justifyText: false,
      columnMode: ReaderColumnMode.single,
    ),
    fontFamily: 'Ahem',
  ),
);

Widget _pageBackground(BuildContext context) => const Stack(
  fit: StackFit.expand,
  children: [
    ColoredBox(color: _pageColor),
    Positioned(
      left: 0,
      right: 0,
      top: 110,
      height: 40,
      child: ColoredBox(color: Color(0xff84dbe9)),
    ),
    Positioned(
      left: 32,
      top: 35,
      width: 48,
      height: 65,
      child: ColoredBox(color: Color(0xffc6a1ed)),
    ),
  ],
);

Future<ReaderPagedViewState> _pumpTurnPager(
  WidgetTester tester, {
  required ReaderChapterLayout layout,
  required ReaderPageTurnStyle style,
  required int direction,
  required bool imageBackground,
  required bool crossingChapter,
  bool bookmarks = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(400, 420));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  // A fresh pager ensures both animations start at the same timestamp.
  await tester.pumpWidget(const SizedBox.shrink());
  final from = direction > 0 ? 0 : 1;
  final to = 1 - from;
  final key = GlobalKey<ReaderPagedViewState>();
  await tester.pumpWidget(
    MaterialApp(
      home: RepaintBoundary(
        key: _turnCaptureKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: _outsideColor),
            Positioned.fromRect(
              rect: _turnViewport,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (imageBackground)
                    Builder(builder: _pageBackground)
                  else
                    const ColoredBox(color: _pageColor),
                  ReaderPagedView(
                    key: key,
                    layout: layout,
                    pageIndex: crossingChapter ? to : from,
                    hasPreviousChapter: true,
                    hasNextChapter: true,
                    onPageChanged: (_) {},
                    onBoundary: (_) async {},
                    onDragStart: () {},
                    turnStyle: style,
                    backgroundColor: imageBackground
                        ? Colors.transparent
                        : _pageColor,
                    pageBackgroundBuilder: imageBackground
                        ? _pageBackground
                        : null,
                    bookmarkedPages: bookmarks ? {to} : const {},
                    bookmarkColor: _newColor,
                    chapterTurn: crossingChapter
                        ? ReaderChapterTurn(
                            direction: direction,
                            page: layout.pages[from],
                            spec: layout.spec,
                            bookmarked: bookmarks,
                            bookmarkColor: _oldColor,
                          )
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  return key.currentState!;
}

Future<Uint8List> _captureTurnFrame(
  WidgetTester tester, {
  required ReaderChapterLayout layout,
  required ReaderPageTurnStyle style,
  required int direction,
  required bool imageBackground,
  required bool crossingChapter,
  required String label,
}) async {
  final pager = await _pumpTurnPager(
    tester,
    layout: layout,
    style: style,
    direction: direction,
    imageBackground: imageBackground,
    crossingChapter: crossingChapter,
  );
  if (!crossingChapter) {
    unawaited(pager.turnPage(direction));
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 100));
  if (style == ReaderPageTurnStyle.curl) {
    expect(
      tester.widget<ReaderPageCurl>(find.byType(ReaderPageCurl)).progress,
      closeTo(1 / 3, .001),
    );
  } else if (!crossingChapter) {
    final from = direction > 0 ? 0 : 1;
    final expected = from + direction * (1 / 3);
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page,
      closeTo(expected, .001),
    );
  }
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_turnCaptureKey),
  );
  final pixels = (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      expect(image.width, 400);
      expect(image.height, 420);
      const captureDirectory = String.fromEnvironment(
        'READER_TURN_CAPTURE_DIR',
      );
      if (captureDirectory.isNotEmpty) {
        await Directory(captureDirectory).create(recursive: true);
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$captureDirectory/$label.png').writeAsBytes(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        );
      }
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  }))!;
  await tester.pumpAndSettle();
  return pixels;
}

void _expectViewportClipped(Uint8List pixels, String label) {
  var leakedPixels = 0;
  for (var y = 0; y < 420; y++) {
    for (var x = 0; x < 400; x++) {
      if (_turnViewport.contains(Offset(x.toDouble(), y.toDouble()))) continue;
      final offset = (y * 400 + x) * 4;
      if (pixels[offset] != 214 ||
          pixels[offset + 1] != 237 ||
          pixels[offset + 2] != 172 ||
          pixels[offset + 3] != 255) {
        leakedPixels++;
      }
    }
  }
  expect(
    leakedPixels,
    0,
    reason: '$label must clip paint to the reader viewport',
  );
}

void _expectSamePagePixels(Uint8List expected, Uint8List actual, String label) {
  var differentPixels = 0;
  for (var y = _turnViewport.top.toInt(); y < _turnViewport.bottom; y++) {
    for (var x = _turnViewport.left.toInt(); x < _turnViewport.right; x++) {
      final offset = (y * 400 + x) * 4;
      for (var channel = 0; channel < 4; channel++) {
        if ((expected[offset + channel] - actual[offset + channel]).abs() >
            12) {
          differentPixels++;
          break;
        }
      }
    }
  }
  // PageView and Transform can round an edge to adjacent subpixels. Permit
  // those edge pixels while rejecting visible duplicate text or missing paper.
  expect(
    differentPixels / (_turnViewport.width * _turnViewport.height),
    lessThan(.01),
    reason: '$label must paint the same two sheets as the in-chapter turn',
  );
}

void _expectShortPageMasksText(Uint8List pixels, String label) {
  var coveredPixels = 0;
  for (var y = 180; y < 210; y++) {
    for (var x = 210; x < 220; x++) {
      final offset =
          ((y + _turnViewport.top.toInt()) * 400 +
              x +
              _turnViewport.left.toInt()) *
          4;
      if (pixels[offset] == 229 &&
          pixels[offset + 1] == 246 &&
          pixels[offset + 2] == 255 &&
          pixels[offset + 3] == 255) {
        coveredPixels++;
      }
    }
  }
  expect(
    coveredPixels,
    300,
    reason: '$label must paint opaque paper below the short page text',
  );
}
