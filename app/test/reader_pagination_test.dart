import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_page_ripple.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_status_bar.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';
import 'support/reader_settings_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // These page-count/anchor scenarios use the original 24 pt typography.
    SharedPreferences.setMockInitialValues({'reader_font_size': 24.0});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  testWidgets(
    'default pagination supports taps, swipes and real chapter pages',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      final initial = _pager(tester);
      expect(initial.layout.pages.length, greaterThan(3));
      expect(initial.pageIndex, 0);
      expect(find.byKey(const ValueKey('reader-paragraph-list')), findsNothing);
      var status = tester.widget<ReaderStatusBar>(find.byType(ReaderStatusBar));
      expect(status.pageIndex, 0);
      expect(status.pageCount, initial.layout.pages.length);
      await _tapSide(tester, 1);
      expect(_pager(tester).pageIndex, 1);
      expect(store.entry?['textOffset'], initial.layout.pages[1].start);
      expect(store.entry?['positionVersion'], 2);
      expect(store.entry?['episode'], 0);
      await _swipe(tester, 1);
      expect(_pager(tester).pageIndex, 2);
      await _tapSide(tester, -1);
      expect(_pager(tester).pageIndex, 1);
      await _swipe(tester, -1);
      expect(_pager(tester).pageIndex, 0);
      status = tester.widget<ReaderStatusBar>(find.byType(ReaderStatusBar));
      expect(status.pageIndex, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('opening menus does not repaginate or move the current page', (
    tester,
  ) async {
    await _size(tester, const Size(390, 760));
    final store = MemoryReaderStore();
    await pumpReaderWidget(tester, _app(store: store));
    await pumpReaderAndSettle(tester);
    await _tapSide(tester, 1);
    final layout = _pager(tester).layout;
    final saved = store.entry?['textOffset'];
    final viewport = tester.getRect(_surface);
    for (var i = 0; i < 4; i++) {
      await tester.tapAt(viewport.center);
      await tester.pump(const Duration(milliseconds: 80));
      expect(_pager(tester).layout, same(layout));
      expect(_pager(tester).pageIndex, 1);
      expect(tester.getRect(_surface), viewport);
      await pumpReaderAndSettle(tester);
      expect(store.entry?['textOffset'], saved);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'rapid taps commit each interrupted turn without replaying a queue',
    (tester) async {
      await _size(tester, const Size(390, 760));
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      final rect = tester.getRect(_surface);
      final right = Offset(rect.left + rect.width * .9, rect.center.dy);
      await tester.tapAt(right);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(right);
      await tester.tapAt(right);
      await pumpReaderAndSettle(tester);
      expect(_pager(tester).pageIndex, 3);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final style in ReaderPageTurnStyle.shaderStyles) {
    testWidgets(
      '${style.name}: saved e-ink suppresses shader under custom palette',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_font_size': 24.0,
          'reader_theme_preset': 'eink',
          'reader_page_turn_style': style.name,
        });
        await _size(tester, const Size(390, 760));
        final store = MemoryReaderStore();
        await pumpReaderWidget(tester, _app(store: store, customPalette: true));
        await pumpReaderAndSettle(tester);
        expect(
          _pager(tester).layout.spec.preferences.themePreset,
          ReaderThemePreset.light,
        );
        expect(_pager(tester).turnStyle, ReaderPageTurnStyle.none);
        expect(_pager(tester).instantSwipe, isTrue);
        await _swipe(tester, 1);
        expect(_pager(tester).pageIndex, 1);
        expect(find.byType(ReaderPageRipple), findsNothing);
        final state = tester.state<ReaderPagedViewState>(
          find.byType(ReaderPagedView),
        );
        state.followPage(_pager(tester).layout.pages.length - 1);
        await pumpReaderAndSettle(tester);
        await _tapSide(tester, 1);
        expect(store.entry?['chapterId'], 'chapter-2');
        expect(_pager(tester).chapterTurn, isNull);
        expect(find.byType(ReaderPageRipple), findsNothing);
        expect((await ReaderPreferences.load()).pageTurnStyle, style);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final style in ReaderPageTurnStyle.values.where(
    (style) => style != ReaderPageTurnStyle.none,
  )) {
    testWidgets('${style.name}: rapid taps survive a chapter rebuild', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'reader_font_size': 24.0,
        'reader_page_turn_style': style.name,
      });
      if (style.usesPageShader) {
        await tester.runAsync(() => ReaderPageRipple.preload(style));
      }
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      final last = _pager(tester).layout.pages.length - 1;
      var state = tester.state<ReaderPagedViewState>(
        find.byType(ReaderPagedView),
      );
      state.followPage(last - 1);
      await pumpReaderAndSettle(tester);
      expect(_pager(tester).pageIndex, last - 1);

      Future<void> settle() async {
        for (var frame = 0; frame < 180; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          final pager = find.byType(ReaderPagedView);
          if (pager.evaluate().isNotEmpty &&
              !tester.state<ReaderPagedViewState>(pager).isTurning) {
            await tester.pump(const Duration(milliseconds: 600));
            await pumpReaderAndSettle(tester);
            return;
          }
        }
        fail('queued chapter turns did not settle');
      }

      for (var tap = 0; tap < 3; tap++) {
        unawaited(state.turnPage(1));
      }
      await settle();
      expect(store.entry?['chapterId'], 'chapter-2');
      expect(_pager(tester).pageIndex, 1);

      state = tester.state<ReaderPagedViewState>(find.byType(ReaderPagedView));
      for (var tap = 0; tap < 3; tap++) {
        unawaited(state.turnPage(-1));
      }
      await settle();
      expect(store.entry?['chapterId'], 'chapter-1');
      expect(_pager(tester).pageIndex, last - 1);

      // Start directly on the boundary: later taps can arrive while the host
      // is still saving progress, before it creates the chapter snapshot.
      state = tester.state<ReaderPagedViewState>(find.byType(ReaderPagedView));
      state.followPage(last);
      await pumpReaderAndSettle(tester);
      final rect = tester.getRect(_surface);
      final right = Offset(rect.left + rect.width * .9, rect.center.dy);
      for (var tap = 0; tap < 3; tap++) {
        await tester.tapAt(right);
      }
      await settle();
      expect(store.entry?['chapterId'], 'chapter-2');
      expect(_pager(tester).pageIndex, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'swiping across chapters enters the next first or previous last page',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore(
        entry: {
          'id': 'paged-book',
          'kind': 'book',
          'chapterId': 'chapter-1',
          'positionVersion': 1,
          'textOffset': 1000000,
        },
      );
      final cache = MemoryChapterCache();
      var requests = 0;
      await pumpReaderWidget(
        tester,
        _app(
          store: store,
          cache: cache,
          loader: (chapter) async {
            requests++;
            return _text(chapter);
          },
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(_pager(tester).pageIndex, _pager(tester).layout.pages.length - 1);
      final loaded = requests;
      await _swipe(tester, 1);
      expect(find.text('本章完'), findsNothing);
      expect(store.entry?['chapterId'], 'chapter-2');
      expect(_pager(tester).pageIndex, 0);
      await _swipe(tester, -1);
      expect(find.text('本章完'), findsNothing);
      expect(store.entry?['chapterId'], 'chapter-1');
      expect(_pager(tester).pageIndex, _pager(tester).layout.pages.length - 1);
      expect(
        requests,
        lessThanOrEqualTo(loaded + 1),
      ); // Only the next prefetch.
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final style in ReaderPageTurnStyle.values) {
    testWidgets(
      'one tap crosses chapters with ${style.name}, even with continuous reading off',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_turn_style': style.name,
          'reader_continuous_reading': false,
        });
        await _size(tester, const Size(390, 760));
        final store = MemoryReaderStore(
          entry: {
            'id': 'paged-book',
            'kind': 'book',
            'chapterId': 'chapter-1',
            'positionVersion': 2,
            'textOffset': 1000000,
          },
        );
        await pumpReaderWidget(tester, _app(store: store));
        await pumpReaderAndSettle(tester);
        expect(
          _pager(tester).pageIndex,
          _pager(tester).layout.pages.length - 1,
        );
        await _tapSide(tester, 1);
        expect(find.text('本章完'), findsNothing);
        expect(store.entry?['chapterId'], 'chapter-2');
        expect(_pager(tester).pageIndex, 0);
        var status = tester.widget<ReaderStatusBar>(
          find.byType(ReaderStatusBar),
        );
        expect(status.chapterIndex, 1);
        expect(status.pageIndex, 0);
        await _tapSide(tester, -1);
        expect(store.entry?['chapterId'], 'chapter-1');
        status = tester.widget<ReaderStatusBar>(find.byType(ReaderStatusBar));
        expect(status.chapterIndex, 0);
        expect(status.pageIndex, status.pageCount! - 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'failed previous chapter keeps history and retry still opens its end',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      var failPrevious = true;
      await pumpReaderWidget(
        tester,
        _app(
          store: store,
          startIndex: 1,
          loader: (chapter) async {
            if (chapter.itemId == 'chapter-1' && failPrevious) {
              throw StateError('上一章暂时不可用');
            }
            return _text(chapter);
          },
        ),
      );
      await pumpReaderAndSettle(tester);
      final saved = Map<String, dynamic>.of(store.entry!);
      await _swipe(tester, -1);
      expect(find.text(_chapters.first.title).hitTestable(), findsOneWidget);
      expect(find.text('加载失败，请稍后重试').hitTestable(), findsOneWidget);
      expect(find.textContaining('上一章暂时不可用'), findsNothing);
      expect(store.entry?['chapterId'], saved['chapterId']);
      expect(store.entry?['textOffset'], saved['textOffset']);
      failPrevious = false;
      await tester.tap(find.text('重试'));
      await pumpReaderAndSettle(tester);
      expect(store.entry?['chapterId'], 'chapter-1');
      expect(_pager(tester).pageIndex, _pager(tester).layout.pages.length - 1);
      expect(_pager(tester).pageIndex, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'orientation and repeated font changes retain the same text anchor',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      await _tapSide(tester, 1);
      await _tapSide(tester, 1);
      final anchor = store.entry!['textOffset'] as int;
      final oldCount = _pager(tester).layout.pages.length;
      await tester.binding.setSurfaceSize(const Size(760, 390));
      await pumpReaderAndSettle(tester);
      _expectAnchor(tester, store, anchor);
      await _openAppearance(tester);
      // 字号在「字体」分类里；每次改一级都要保住段落锚点。
      // 滑条拖的是官方档位表下标：19~22 落在第 4~7 格。
      await openReaderSettingsCategory(tester, 'font');
      for (var size = 19; size <= 22; size++) {
        await setReaderSliderValue(
          tester,
          'reader-font-size',
          ReaderPreferences.fontSizeIndex(size.toDouble()).toDouble(),
        );
        _expectAnchor(tester, store, anchor);
      }
      await closeReaderSettingsSheet(tester);
      expect(_pager(tester).layout.pages.length, isNot(oldCount));
      await tester.binding.setSurfaceSize(const Size(390, 760));
      await pumpReaderAndSettle(tester);
      _expectAnchor(tester, store, anchor);
      expect((await ReaderPreferences.load()).fontSize, 22);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  // #456：字号最大档（官方 44）必须仍能正常分页、守住段落锚点。
  testWidgets('the 44 pt cap paginates and keeps the paragraph anchor', (
    tester,
  ) async {
    await _size(tester, const Size(390, 760));
    final store = MemoryReaderStore();
    await pumpReaderWidget(tester, _app(store: store));
    await pumpReaderAndSettle(tester);
    await _tapSide(tester, 1);
    final anchor = store.entry!['textOffset'] as int;
    final defaultPages = _pager(tester).layout.pages.length;

    await _openAppearance(tester);
    await openReaderSettingsCategory(tester, 'font');
    await setReaderSliderValue(
      tester,
      'reader-font-size',
      (ReaderPreferences.fontSizes.length - 1).toDouble(),
    );

    _expectAnchor(tester, store, anchor);
    final pager = _pager(tester);
    expect(pager.layout.spec.bodyStyle.fontSize, ReaderPreferences.maxFontSize);
    expect(
      pager.layout.pages.length,
      greaterThan(defaultPages),
      reason: '44 号每页装得更少，页数必须多于默认 24 号',
    );

    // 最大档下转横屏再回来：重排不能丢掉当前段落。
    await tester.binding.setSurfaceSize(const Size(760, 390));
    await pumpReaderAndSettle(tester);
    _expectAnchor(tester, store, anchor);
    await tester.binding.setSurfaceSize(const Size(390, 760));
    await pumpReaderAndSettle(tester);
    _expectAnchor(tester, store, anchor);

    await closeReaderSettingsSheet(tester);
    expect(
      (await ReaderPreferences.load()).fontSize,
      ReaderPreferences.maxFontSize,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'tablet and Windows spreads preserve reading width and settings choices',
    (tester) async {
      await _size(tester, const Size(1120, 746));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);

      var pager = _pager(tester);
      expect(pager.layout.spec.columns, 2);
      expect(find.byKey(const ValueKey('reader-column-divider')), findsWidgets);
      final firstPage = pager.layout.pages.first;
      expect(
        firstPage.fragments.map((fragment) => fragment.column).toSet(),
        equals({0, 1}),
      );
      // Text flows strictly from the left column (0) into the right column (1).
      final leftFragments = firstPage.fragments
          .where((fragment) => fragment.column == 0)
          .toList();
      final rightFragments = firstPage.fragments
          .where((fragment) => fragment.column == 1)
          .toList();
      expect(
        leftFragments.last.end,
        lessThanOrEqualTo(rightFragments.first.start),
      );

      await _tapSide(tester, 1);
      final anchor = store.entry!['textOffset'] as int;
      expect(anchor, greaterThan(0));

      // Switch to single-column mode via reader settings -> 屏幕 -> 页面分栏.
      await _openAppearance(tester);
      await openReaderSettingsCategory(tester, 'page');
      final singleChip = find.byKey(const ValueKey('reader-column-single'));
      await tester.ensureVisible(singleChip);
      await tester.tap(singleChip);
      await tester.pump(const Duration(milliseconds: 150));
      await pumpReaderAndSettle(tester);
      await closeReaderSettingsSheet(tester);
      await pumpReaderAndSettle(tester);

      pager = _pager(tester);
      expect(pager.layout.spec.columns, 1);
      expect(find.byKey(const ValueKey('reader-column-divider')), findsNothing);
      _expectAnchor(tester, store, anchor);
      expect(
        (await ReaderPreferences.load()).columnMode,
        ReaderColumnMode.single,
      );

      // Switch to explicit dual-column mode and verify it stays two columns
      // even on a narrower portrait tablet viewport.
      await _openAppearance(tester);
      await openReaderSettingsCategory(tester, 'page');
      final dualChip = find.byKey(const ValueKey('reader-column-dual'));
      await tester.ensureVisible(dualChip);
      await tester.tap(dualChip);
      await tester.pump(const Duration(milliseconds: 150));
      await pumpReaderAndSettle(tester);
      await closeReaderSettingsSheet(tester);
      await pumpReaderAndSettle(tester);

      await tester.binding.setSurfaceSize(const Size(746, 1120));
      await pumpReaderAndSettle(tester);
      pager = _pager(tester);
      expect(pager.layout.spec.columns, 2);
      _expectAnchor(tester, store, anchor);
      expect(
        (await ReaderPreferences.load()).columnMode,
        ReaderColumnMode.dual,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());

      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        for (final scenario in [
          (size: const Size(1920, 1080), hasSidebar: true),
          (size: const Size(1080, 900), hasSidebar: false),
        ]) {
          await _size(tester, scenario.size);
          await pumpReaderWidget(tester, _app());
          await pumpReaderAndSettle(tester);

          pager = _pager(tester);
          expect(pager.layout.spec.columns, 2, reason: '${scenario.size}');
          expect(
            pager.layout.spec.viewport.width,
            greaterThan(880),
            reason: 'spreads should use the available desktop width',
          );
          expect(
            find.byKey(const ValueKey('reader-desktop-chapter-sidebar')),
            scenario.hasSidebar ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'desktop wide spread fills ultrawide viewport while single-column caps at 1040dp',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        SharedPreferences.setMockInitialValues({});
        await _size(tester, const Size(2194, 1234));
        await pumpReaderWidget(tester, _app());
        await pumpReaderAndSettle(tester);

        var pager = _pager(tester);
        expect(pager.layout.spec.columns, 2);
        // 2194dp window minus 248dp docked sidebar = 1946dp, well past the old 1440dp cap.
        expect(pager.layout.spec.viewport.width, greaterThan(1800));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());

        SharedPreferences.setMockInitialValues({
          'reader_column_mode': ReaderColumnMode.single.name,
        });
        await _size(tester, const Size(2194, 1234));
        await pumpReaderWidget(tester, _app());
        await pumpReaderAndSettle(tester);

        pager = _pager(tester);
        expect(pager.layout.spec.columns, 1);
        expect(pager.layout.spec.viewport.width, lessThanOrEqualTo(1040.0));
        expect(pager.layout.spec.viewport.width, greaterThan(880.0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'switching between scrolling and pagination preserves text and choice',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      await _tapSide(tester, 1);
      await _tapSide(tester, 1);
      final anchor = store.entry!['textOffset'] as int;
      await _openAppearance(tester);
      await openReaderSettingsCategory(tester, 'turn');
      await tester.tap(find.byKey(const ValueKey('reader-mode-scroll')));
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderPagedView), findsNothing);
      expect(store.entry?['textOffset'], anchor);
      final joined = tester.state<ReaderJoinedScrollState>(
        find.byType(ReaderJoinedScroll),
      );
      expect(joined.position!.scroll, greaterThan(0));
      await closeReaderSettingsSheet(tester);
      await pumpReaderAndSettle(tester);
      expect((await ReaderPreferences.load()).pageMode, ReaderPageMode.scroll);
      await tester.drag(_surface, const Offset(0, -280));
      await pumpReaderAndSettle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      final newAnchor = store.entry!['textOffset'] as int;
      expect(newAnchor, greaterThan(anchor));
      await _openAppearance(tester);
      await openReaderSettingsCategory(tester, 'turn');
      await tester.tap(find.byKey(const ValueKey('reader-mode-paged')));
      await pumpReaderAndSettle(tester);
      _expectAnchor(tester, store, newAnchor);
      await closeReaderSettingsSheet(tester);
      await pumpReaderAndSettle(tester);
      expect((await ReaderPreferences.load()).pageMode, ReaderPageMode.paged);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('reopening waits for pending page saves before restoring text', (
    tester,
  ) async {
    await _size(tester, const Size(390, 760));
    final store = _DelayedStore();
    final cache = MemoryChapterCache();
    await pumpReaderWidget(tester, _app(store: store, cache: cache));
    await pumpReaderAndSettle(tester);
    final delayed = Completer<void>();
    store.delay = delayed.future;
    await _tapSide(tester, 1);
    final wanted = _pager(tester).layout.pages[1].start;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.idle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(find.byType(ReaderPage), findsNothing);
    await tester.binding.setSurfaceSize(const Size(760, 390));
    await pumpReaderWidget(tester, _app(store: store, cache: cache));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    delayed.complete();
    store.delay = null;
    await pumpReaderAndSettle(tester);
    _expectAnchor(tester, store, wanted);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'old pixel history migrates when first opened in pagination mode',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore(
        entry: {
          'id': 'paged-book',
          'chapterId': 'chapter-1',
          'episode': 0,
          'position': 500.0,
          'maxScroll': 1000.0,
        },
      );
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      expect(_pager(tester).pageIndex, greaterThan(0));
      expect(store.entry?['positionVersion'], 2);
      expect(store.entry?['textOffset'], greaterThan(0));
      final anchor = store.entry!['textOffset'] as int;
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      _expectAnchor(tester, store, anchor);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'book edges stay readable and chapter directory opens the first page',
    (tester) async {
      await _size(tester, const Size(390, 760));
      final store = MemoryReaderStore();
      await pumpReaderWidget(tester, _app(store: store));
      await pumpReaderAndSettle(tester);
      await _tapSide(tester, -1);
      expect(find.text('已是第一页'), findsOneWidget);
      expect(_pager(tester).pageIndex, 0);
      await tester.tapAt(tester.getRect(_surface).center);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('目录'));
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('reader-directory-chapter-chapter-3')),
      );
      await pumpReaderAndSettle(tester);
      expect(store.entry?['chapterId'], 'chapter-3');
      expect(_pager(tester).pageIndex, 0);
      expect(_pager(tester).layout.pages.length, 1);
      await _swipe(tester, 1);
      expect(find.text('本章完').hitTestable(), findsOneWidget);
      expect(find.text('已是最后一章'), findsNothing);
      expect(store.entry?['chapterId'], 'chapter-3');
      expect(_pager(tester).pageIndex, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final scenario in [
    (size: const Size(280, 600), scale: 2.0),
    (size: const Size(780, 360), scale: 1.4),
  ]) {
    testWidgets(
      'paged reader fits ${scenario.size} at ${scenario.scale} scale',
      (tester) async {
        await _size(tester, scenario.size);
        await pumpReaderWidget(tester, _app(scale: scenario.scale));
        await pumpReaderAndSettle(tester);
        expect(_pager(tester).layout.pages.length, greaterThan(1));
        await _tapSide(tester, 1);
        expect(_pager(tester).pageIndex, 1);
        await _openAppearance(tester);
        expect(find.text('翻页'), findsOneWidget);
        await closeReaderSettingsSheet(tester);
        await pumpReaderAndSettle(tester);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('pagination previews show full lines and the mode selector', (
    tester,
  ) async {
    final oldShadows = debugDisableShadows;
    try {
      await _size(tester, const Size(390, 844));
      await _loadPreviewFont(tester);
      await pumpReaderWidget(tester, _app());
      await pumpReaderAndSettle(tester);
      expect(_pager(tester).layout.pages.length, greaterThan(1));
      expect(_pager(tester).pageIndex, 0);
      await _capture(tester, 'paged-reading');
      await _tapSide(tester, 1);
      expect(_pager(tester).pageIndex, 1);
      await _capture(tester, 'paged-second');
      await _openAppearance(tester);
      expect(find.text('翻页'), findsOneWidget);
      await _capture(tester, 'mode-choice');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDisableShadows = oldShadows;
    }
  });
}

final _surface = find.byKey(const ValueKey('reader-page-surface'));
final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章 山间来信', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章 远山', volumeName: '正文'),
  Chapter(itemId: 'chapter-3', title: '尾声', volumeName: '正文'),
];
const _paragraphs = [
  '清晨的风从窗边吹来，带着山间草木的清香。林舟推开木窗，看见远处的云正慢慢越过山脊。',
  '桌上放着一封尚未拆开的信，纸张微微泛黄，封口处印着一个熟悉的名字。他在窗前坐下，将信小心地展开。',
  '“如果有一天，你再次走到这条路的尽头，请记得停下来，听一听风的声音。”',
  '窗外传来鸟鸣，清亮又遥远。那些被时光掩藏的往事，仿佛随着这句话，重新有了颜色。',
  '他把信收进口袋，带上那本翻过许多遍的旧书。山路就在门外，阳光落在石阶上，一直延伸向远方。',
];

String _text(Chapter chapter) => chapter.itemId == 'chapter-3'
    ? '故事在这里告一段落。'
    : List.generate(
        24,
        (index) => _paragraphs[index % _paragraphs.length],
      ).join('\n');

Widget _app({
  MemoryReaderStore? store,
  ChapterCache? cache,
  ChapterTextLoader? loader,
  int startIndex = 0,
  double scale = 1,
  bool customPalette = false,
}) => MaterialApp(
  theme: customPalette
      ? ThemeData(extensions: [ThemeColors.fromTheme(ThemeData())])
      : null,
  builder: (context, child) => RepaintBoundary(
    key: const ValueKey('pagination-preview'),
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
  ),
  home: ReaderPage(
    bookId: 'paged-book',
    title: '山川来信',
    chapters: _chapters,
    startIndex: startIndex,
    readerStore: store ?? MemoryReaderStore(),
    chapterCache: cache ?? MemoryChapterCache(),
    chapterLoader: loader ?? (chapter) async => _text(chapter),
    readerDevice: _Device(),
  ),
);

ReaderPagedView _pager(WidgetTester tester) =>
    tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));

Future<void> _size(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Future<void> _tapSide(WidgetTester tester, int direction) async {
  final rect = tester.getRect(_surface);
  await tester.tapAt(
    Offset(rect.left + rect.width * (direction > 0 ? .9 : .1), rect.center.dy),
  );
  await pumpReaderAndSettle(tester);
  // The page callback deliberately defers persistence until its animation has
  // settled. Assertions using the store need the final saved position.
  await tester.pump(const Duration(milliseconds: 600));
  await pumpReaderAndSettle(tester);
}

Future<void> _swipe(WidgetTester tester, int direction) async {
  await tester.drag(
    _surface,
    Offset(-direction * tester.getRect(_surface).width * .8, 0),
  );
  await pumpReaderAndSettle(tester);
}

Future<void> _openAppearance(WidgetTester tester) async {
  final settings = find.byKey(const ValueKey('reader-settings'));
  if (settings.evaluate().isEmpty) {
    await tester.tapAt(tester.getRect(_surface).center);
    await pumpReaderAndSettle(tester);
  }
  await tester.tap(settings);
  await pumpReaderAndSettle(tester);
}

void _expectAnchor(WidgetTester tester, MemoryReaderStore store, int anchor) {
  expect(store.entry?['textOffset'], anchor);
  final pager = _pager(tester);
  final page = pager.layout.pages[pager.pageIndex];
  expect(page.start, lessThanOrEqualTo(anchor));
  expect(page.end, greaterThanOrEqualTo(anchor));
}

class _DelayedStore extends MemoryReaderStore {
  Future<void>? delay;
  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    await delay;
    await super.addHistory(value);
  }
}

class _Device extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();
  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(
    time: DateTime(2026, 9, 10, 21, 16),
    battery: 64,
    systemBrightness: .45,
  );
  @override
  Future<void> suspend() async {}
  @override
  Future<void> close() async {}
}

const _previewFont = String.fromEnvironment('READER_PREVIEW_FONT');

Future<void> _loadPreviewFont(WidgetTester tester) async {
  if (_previewFont.isEmpty) return;
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto')
      ..addFont(
        Future.value(
          ByteData.sublistView(await File(_previewFont).readAsBytes()),
        ),
      );
    await loader.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_previewFont.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('pagination-preview')),
  );
  await tester.runAsync(() async {
    final picture = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        'build/validation/reader-pagination-20260910/$name.png',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      picture.dispose();
    }
  });
}
