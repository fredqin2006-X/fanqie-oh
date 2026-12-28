import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/services/reader_background_store.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/reader/reader_listen_button.dart';
import 'package:fqapp/widgets/reader/reader_custom_background.dart';
import 'package:fqapp/widgets/reader/reader_directory_sheet.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);

  setUp(() {
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  testWidgets(
    'global package colors override reader paper without changing preferences',
    (tester) async {
      const colors = ThemeColors(
        accent: Color(0xff365f99),
        background: Color(0xffedf2f8),
        card: Color(0xfffafdff),
        text: Color(0xff20324b),
        muted: Color(0xff526782),
      );
      const package = ThemePackage(
        id: 'reader.test',
        name: '雾蓝',
        baseStyle: AppThemeStyle.classic,
        light: colors,
        dark: colors,
        radius: 12,
      );
      final theme = AppTheme.createTheme(Brightness.light, package: package);
      await pumpReaderWidget(tester, _readerApp(theme: theme));
      await pumpReaderAndSettle(tester);
      final dynamic state = tester.state(find.byType(ReaderPage));
      final ReaderPreferences saved = state.debugPreferences;
      final ReaderPreferences display = state.debugDisplayPreferences;
      expect(state.debugEffectiveBackgroundColor, colors.background);
      expect(display.effectiveTextColor, colors.text);
      expect(saved.effectiveBackgroundColor, isNot(colors.background));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('package image is painted behind scroll and paged text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('reader-bg-alpha-'),
    ))!;
    final backgrounds = ReaderBackgroundStore(
      rootDirectoryProvider: () async => root,
    );
    ReaderBackgroundStore.debugInstance = backgrounds;
    addTearDown(() async {
      ReaderBackgroundStore.debugInstance = null;
      if (await root.exists()) await root.delete(recursive: true);
    });
    final bytes = (await tester.runAsync(
      () => File('test/fixtures/reader_custom_background.png').readAsBytes(),
    ))!;
    final path = (await tester.runAsync(
      () => backgrounds.importBytes(bytes, 'reader_custom_background.png'),
    ))!;
    const colors = ThemeColors(
      accent: Colors.blue,
      background: Colors.white,
      card: Colors.white,
      text: Colors.black,
      muted: Color(0xff555555),
    );
    final package = ThemePackage(
      id: 'reader.image',
      name: '背景图片',
      baseStyle: AppThemeStyle.classic,
      light: colors,
      dark: colors,
      radius: 12,
      extensions: {
        'presentation': {
          'dayBackground': {'path': path, 'dim': 0},
        },
      },
    );
    for (final mode in ReaderPageMode.values) {
      await tester.pumpWidget(const SizedBox.shrink());
      await const ReaderPreferences().copyWith(pageMode: mode).save();
      await prepareReaderPortTestConfiguration(tester);
      await completeReaderIo(tester, () async {
        await ReaderStyleStore.instance.saveForBook(
          'reader-test',
          await ReaderPreferences.load(),
        );
      });
      await tester.runAsync(() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('package-image-capture'),
            child: _readerApp(
              theme: AppTheme.createTheme(Brightness.light, package: package),
              chapterLoader: _longChapterLoader,
            ),
          ),
        );
        final clock = Stopwatch()..start();
        while (find.textContaining('第 1 段').evaluate().isEmpty) {
          if (clock.elapsed > const Duration(seconds: 10)) {
            throw TimeoutException('Package image reader did not load: $mode');
          }
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
        }
        await precacheImage(
          FileImage(File(path)),
          tester.element(find.byType(ReaderPage)),
        );
      });
      await tester.pump(const Duration(milliseconds: 100));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('package-image-capture')),
      );
      final pixel = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final offset = ((image.height ~/ 2) * image.width + 5) * 4;
          return List.generate(4, (i) => data.getUint8(offset + i));
        } finally {
          image.dispose();
        }
      }))!;
      expect(pixel[1] - pixel[0], greaterThan(35), reason: '$mode: $pixel');
      expect(pixel[2] - pixel[0], greaterThan(45), reason: '$mode: $pixel');
      expect(pixel[3], 255);
      final dynamic state = tester.state(find.byType(ReaderPage));
      expect(state.debugPreferences.useCustomImage, isFalse);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'partial reader image opacity keeps the reader paper beneath it',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 560));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('reader-bg-partial-alpha-'),
      ))!;
      final backgrounds = ReaderBackgroundStore(
        rootDirectoryProvider: () async => root,
      );
      ReaderBackgroundStore.debugInstance = backgrounds;
      addTearDown(() async {
        ReaderBackgroundStore.debugInstance = null;
        if (await root.exists()) await root.delete(recursive: true);
      });
      final bytes = (await tester.runAsync(
        () => File('test/fixtures/reader_custom_background.png').readAsBytes(),
      ))!;
      final path = (await tester.runAsync(
        () => backgrounds.importBytes(bytes, 'reader_custom_background.png'),
      ))!;
      await const ReaderPreferences()
          .copyWith(
            customImagePath: path,
            useCustomImage: true,
            style: const ReaderConfigValues({'bgAlpha': 40}),
          )
          .save();
      await prepareReaderPortTestConfiguration(tester);
      await completeReaderIo(tester, () async {
        await ReaderStyleStore.instance.saveForBook(
          'reader-test',
          await ReaderPreferences.load(),
        );
      });
      await tester.runAsync(() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('partial-reader-image-capture'),
            child: _readerApp(
              theme: ThemeData(scaffoldBackgroundColor: Colors.red),
              chapterLoader: _longChapterLoader,
            ),
          ),
        );
        final clock = Stopwatch()..start();
        while (find.textContaining('第 1 段').evaluate().isEmpty) {
          if (clock.elapsed > const Duration(seconds: 10)) {
            throw TimeoutException(
              'Reader image with partial opacity did not load',
            );
          }
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
        }
        await _precacheReaderImage(tester, path);
      });
      await tester.pump(const Duration(milliseconds: 100));
      final dynamic readerState = tester.state(find.byType(ReaderPage));
      final ReaderPreferences display = readerState.debugDisplayPreferences;
      expect(display.useCustomImage, isTrue);
      expect(display.backgroundImageAlpha, .4);
      expect(find.byType(ReaderCustomBackground), findsOneWidget);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('partial-reader-image-capture')),
      );
      final pixel = (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final offset = ((image.height ~/ 2) * image.width + 5) * 4;
          return List.generate(4, (i) => data.getUint8(offset + i));
        } finally {
          image.dispose();
        }
      }))!;
      // The 40% image and its 28% white readability veil composite over the
      // reader's #FAF9F6 paper, independently of the app's red scaffold.
      final expected = Color.alphaBlend(
        Colors.white.withValues(alpha: .28),
        Color.alphaBlend(
          const Color(0xff00dcff).withValues(alpha: .4),
          ReaderThemePreset.light.backgroundColor,
        ),
      );
      final argb = expected.toARGB32();
      expect((pixel[0] - ((argb >> 16) & 0xff)).abs(), lessThanOrEqualTo(3));
      expect((pixel[1] - ((argb >> 8) & 0xff)).abs(), lessThanOrEqualTo(3));
      expect((pixel[2] - (argb & 0xff)).abs(), lessThanOrEqualTo(3));
      expect(pixel[3], 255);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a long chapter error can be scrolled to retry', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    await pumpReaderWidget(
      tester,
      _readerApp(
        chapterLoader: (chapter) async {
          if (chapter.itemId == 'chapter-1' && ++attempts == 1) {
            throw StateError(List.filled(60, '正文请求失败，连接中断。').join('\n'));
          }
          return _shortChapterLoader(chapter);
        },
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('重试'));
    await pumpReaderAndSettle(tester);
    expect(find.text('重试').hitTestable(), findsOneWidget);
    await tester.tap(find.text('重试'));
    await pumpReaderAndSettle(tester);
    expect(find.textContaining('这是 第一章 的正文。'), findsOneWidget);
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'local-only reader skips ideas and offers system listening without caching',
    (tester) async {
      setSingleChapterPrefs({'reader_page_mode': 'paged'});
      var ideaRequests = 0;
      final store = _FakeReaderStore()
        ..entry = {
          'id': 'reader-test',
          'kind': 'book',
          'chapterId': 'chapter-1',
          'positionVersion': 2,
          'textOffset': 120,
        };
      await pumpReaderWidget(
        tester,
        _readerApp(
          readerStore: store,
          chapterLoader: _longChapterLoader,
          localOnly: true,
          ideasLoader: (_) async {
            ideaRequests++;
            return ChapterIdeas.empty;
          },
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(ideaRequests, 0);
      final pager = tester.widget<ReaderPagedView>(
        find.byType(ReaderPagedView),
      );
      final layout = pager.layout;
      final restored = layout.displayOffsetForSource(120);
      final line = layout.textOffsetAtScroll(
        layout.scrollForTextOffset(restored),
      );
      expect(layout.pages[pager.pageIndex].start, line);
      expect(store.entry?['textOffset'], 120);
      expect(
        store.entry?['progress'],
        closeTo(120 / layout.sourceTextLength / 3, .0001),
      );
      await _openMenu(tester);
      final listenEntry = find.byType(ReaderListenButton);
      expect(listenEntry.hitTestable(), findsOneWidget);
      final button = tester.widget<ReaderListenButton>(listenEntry);
      expect(button.onTap, isNotNull);
      expect(button.loading, isFalse);
      expect(button.unavailable, isFalse);
      expect(find.byTooltip('缓存'), findsNothing);
      expect(find.byKey(const ValueKey('reader-action-listen')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader-header-more')));
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(const ValueKey('reader-refresh-chapter')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final loadState in ['pending', 'failed', 'not yet displayed']) {
    testWidgets('leaving a $loadState chapter preserves saved progress', (
      tester,
    ) async {
      final pending = Completer<String>();
      final saved = <String, dynamic>{
        'id': 'reader-test',
        'chapterId': 'chapter-2',
        'episode': 1,
        'position': 300.0,
        'maxScroll': 900.0,
        'progress': 4 / 9,
      };
      final store = _FakeReaderStore()..entry = Map.of(saved);
      await pumpReaderWidget(
        tester,
        _readerApp(readerStore: store, chapterLoader: (_) => pending.future),
      );
      await tester.pump();
      if (loadState == 'failed') {
        pending.completeError(StateError('chapter unavailable'));
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('chapter unavailable'), findsNothing);
        expect(find.text('加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('重试').hitTestable(), findsOneWidget);
      } else if (loadState == 'not yet displayed') {
        pending.complete('A chapter that has not been displayed.');
        await tester.idle();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      }

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.idle();
      expect(store.entry, saved);
      await tester.pumpWidget(const SizedBox.shrink());
      if (!pending.isCompleted) pending.complete('A chapter opened too late.');
      await pumpReaderAndSettle(tester);
      expect(store.entry, saved);
      expect(tester.takeException(), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  }

  testWidgets('a failed chapter switch preserves the last displayed position', (
    tester,
  ) async {
    final nextChapter = Completer<String>();
    final store = _FakeReaderStore();
    await pumpReaderWidget(
      tester,
      _readerApp(
        readerStore: store,
        chapterLoader: (chapter) => chapter.itemId == 'chapter-1'
            ? _longChapterLoader(chapter)
            : nextChapter.future,
      ),
    );
    await pumpReaderAndSettle(tester);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    controller.jumpTo(300);
    await tester.pump();
    await _openMenu(tester);
    await tester.tap(find.byTooltip('下一章'));
    await tester.pump();
    final saved = Map<String, dynamic>.of(store.entry!);
    expect(saved['chapterId'], 'chapter-1');
    expect(saved['position'], 300);
    await tester.pump(const Duration(seconds: 1));
    expect(store.entry, saved);

    nextChapter.completeError(StateError('next chapter unavailable'));
    await pumpReaderAndSettle(tester);
    expect(find.textContaining('next chapter unavailable'), findsNothing);
    expect(find.text('加载失败，请稍后重试'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '目录').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(store.entry, saved);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chapter-turn transition keeps the outgoing page dimmed', (
    tester,
  ) async {
    setSingleChapterPrefs({
      'reader_page_mode': 'paged',
      'reader_negative_brightness': 0.45,
    });
    final nextChapter = Completer<String>();
    await pumpReaderWidget(
      tester,
      _readerApp(
        chapterLoader: (chapter) => chapter.itemId == 'chapter-1'
            ? _longChapterLoader(chapter)
            : nextChapter.future,
      ),
    );
    await pumpReaderAndSettle(tester);
    await _openMenu(tester);
    await tester.tap(find.byTooltip('下一章'));
    await tester.pump();

    final outgoingText = find.textContaining('第 1 段');
    expect(outgoingText, findsOneWidget);
    expect(
      find.ancestor(
        of: outgoingText,
        matching: find.byKey(
          const ValueKey('reader-negative-brightness-filter'),
        ),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ImageFiltered>(
            find.byKey(const ValueKey('reader-negative-brightness-filter')),
          )
          .enabled,
      isTrue,
    );

    nextChapter.complete('这是下一章的正文。');
    await pumpReaderAndSettle(tester);
    expect(tester.takeException(), isNull);
  });

  for (final operation in ['read history', 'add history', 'update progress']) {
    testWidgets('a $operation failure keeps reading and navigation usable', (
      tester,
    ) async {
      final store = _FakeReaderStore()
        ..failHistoryRead = operation == 'read history'
        ..failHistoryWrite = operation == 'add history';
      await pumpReaderWidget(tester, _readerApp(readerStore: store));
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('这是 第一章 的正文。'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      if (operation == 'update progress') store.failHistoryWrite = true;
      await _openMenu(tester);
      await tester.tap(find.byTooltip('下一章'));
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('这是 第二章 的正文。'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('restoration finishes before history is saved', (tester) async {
    final store = _FakeReaderStore()
      ..entry = {
        'id': 'reader-test',
        'chapterId': 'chapter-1',
        'episode': 0,
        'position': 300.0,
        'maxScroll': 900.0,
        'progress': 1 / 9,
      };
    await pumpReaderWidget(
      tester,
      _readerApp(readerStore: store, chapterLoader: _longChapterLoader),
    );
    await pumpReaderAndSettle(tester);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    expect(controller.offset, greaterThan(0));
    expect(store.entry?['position'], controller.offset);
    expect(store.entry?['progress'], closeTo(1 / 9, .001));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'novel reading never interprets legacy audio seconds as scroll position',
    (tester) async {
      final store = _FakeReaderStore()
        ..entry = {
          'id': 'reader-test',
          'kind': 'audio',
          'chapterId': 'chapter-1',
          'episode': 0,
          'position': 300.0,
          'maxScroll': 900.0,
        };
      await pumpReaderWidget(
        tester,
        _readerApp(readerStore: store, chapterLoader: _longChapterLoader),
      );
      await pumpReaderAndSettle(tester);
      final controller = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      expect(controller.offset, 0);
      expect(store.entry?['kind'], 'book');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a delayed history write cannot overwrite later exit progress', (
    tester,
  ) async {
    final historyWrite = Completer<void>();
    final store = _FakeReaderStore()..historyWriteDelay = historyWrite.future;
    await pumpReaderWidget(
      tester,
      _readerApp(readerStore: store, chapterLoader: _longChapterLoader),
    );
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('reader-page-surface')), findsOneWidget);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    controller.jumpTo(300);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    historyWrite.complete();
    await pumpReaderAndSettle(tester);
    expect(store.entry?['chapterId'], 'chapter-1');
    expect(store.entry?['position'], 300);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopening waits for the departing reader to save its position', (
    tester,
  ) async {
    final store = _FakeReaderStore();
    await pumpReaderWidget(
      tester,
      _readerApp(readerStore: store, chapterLoader: _longChapterLoader),
    );
    await pumpReaderAndSettle(tester);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    final exitWrite = Completer<void>();
    store.historyWriteDelay = exitWrite.future;
    controller.jumpTo(300);
    await tester.pumpWidget(const SizedBox.shrink());
    store.historyWriteDelay = null;

    await pumpReaderWidget(
      tester,
      _readerApp(readerStore: store, chapterLoader: _longChapterLoader),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-page-surface')), findsNothing);
    exitWrite.complete();
    await pumpReaderAndSettle(tester);
    final reopened = tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(reopened.offset, greaterThan(200));
    reopened.jumpTo(700);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(store.entry?['position'], 700);
  });

  testWidgets('late prefetch cannot recreate a cache cleared after leaving', (
    tester,
  ) async {
    final cache = MemoryChapterCache();
    final pending = Completer<String>();
    await pumpReaderWidget(
      tester,
      _readerApp(
        chapterCache: cache,
        chapterLoader: (chapter) => chapter.itemId == 'chapter-1'
            ? _shortChapterLoader(chapter)
            : pending.future,
      ),
    );
    await pumpReaderAndSettle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    cache.content.clear();
    cache.catalogs.clear();
    pending.complete('A chapter fetched after the reader was closed.');
    await pumpReaderAndSettle(tester);
    expect(cache.content, isEmpty);
    expect(cache.catalogs, isEmpty);
  });

  testWidgets('zero neighboring chapter prefetch disables background loads', (
    tester,
  ) async {
    setSingleChapterPrefs({
      'reader_page_mode': 'scroll',
      'reader_neighbor_chapter_prefetch_count': 0,
    });
    final requests = <String>[];
    await pumpReaderWidget(
      tester,
      _readerApp(
        chapterLoader: (chapter) async {
          requests.add(chapter.itemId);
          return _shortChapterLoader(chapter);
        },
      ),
    );
    await pumpReaderAndSettle(tester);

    expect(requests, ['chapter-1']);
  });

  testWidgets(
    'configured neighboring chapter count loads chapters on both sides',
    (tester) async {
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'reader_neighbor_chapter_prefetch_count': 1,
      });
      final requests = <String>[];
      await pumpReaderWidget(
        tester,
        _readerApp(
          startIndex: 1,
          chapterLoader: (chapter) async {
            requests.add(chapter.itemId);
            return _shortChapterLoader(chapter);
          },
        ),
      );
      await pumpReaderAndSettle(tester);

      expect(requests.toSet(), {'chapter-1', 'chapter-2', 'chapter-3'});
    },
  );

  testWidgets('neighbor prefetch stays within the chapter-list boundaries', (
    tester,
  ) async {
    setSingleChapterPrefs({
      'reader_page_mode': 'scroll',
      'reader_neighbor_chapter_prefetch_count': 3,
    });
    final requests = <String>[];
    await pumpReaderWidget(
      tester,
      _readerApp(
        chapterLoader: (chapter) async {
          requests.add(chapter.itemId);
          return _shortChapterLoader(chapter);
        },
      ),
    );
    await pumpReaderAndSettle(tester);

    expect(requests.toSet(), {'chapter-1', 'chapter-2', 'chapter-3'});
    expect(requests, hasLength(3));
  });

  testWidgets(
    'leaving reader stops later prefetch scheduling and stale writes',
    (tester) async {
      setSingleChapterPrefs({
        'reader_page_mode': 'scroll',
        'reader_neighbor_chapter_prefetch_count': 2,
      });
      final cache = MemoryChapterCache();
      final pending = Completer<String>();
      final prefetchStarted = Completer<void>();
      final requests = <String>[];
      await pumpReaderWidget(
        tester,
        _readerApp(
          chapterCache: cache,
          chapterLoader: (chapter) async {
            requests.add(chapter.itemId);
            if (chapter.itemId == 'chapter-1') {
              return _shortChapterLoader(chapter);
            }
            if (!prefetchStarted.isCompleted) prefetchStarted.complete();
            return pending.future;
          },
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(prefetchStarted.isCompleted, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      cache.content.clear();
      cache.catalogs.clear();
      pending.complete('Late prefetch result');
      await pumpReaderAndSettle(tester);

      expect(requests, ['chapter-1', 'chapter-2']);
      expect(cache.content, isEmpty);
      expect(cache.catalogs, isEmpty);
    },
  );

  testWidgets(
    'cached chapters open offline and directory marks saved chapters',
    (tester) async {
      final cache = MemoryChapterCache();
      for (final chapter in _chapters) {
        await cache.write(
          bookId: 'reader-test',
          chapterId: chapter.itemId,
          title: chapter.title,
          text: '${chapter.title}的离线正文',
        );
      }
      final requests = <String>[];
      await pumpReaderWidget(
        tester,
        _readerApp(
          chapterCache: cache,
          chapterLoader: (chapter) async {
            requests.add(chapter.itemId);
            throw StateError('网络断开');
          },
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('第一章的离线正文'), findsOneWidget);
      expect(requests, [_chapters.first.itemId]);
      await _openMenu(tester);
      await tester.tap(find.text('目录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      for (final chapter in _chapters) {
        final row = find.byKey(
          ValueKey('reader-directory-chapter-${chapter.itemId}'),
        );
        expect(row, findsOneWidget);
        expect(
          find.descendant(of: row, matching: find.text(chapter.title)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row, matching: find.byTooltip('未缓存')),
          findsNothing,
        );
      }
      await tester.tap(
        find.byKey(const ValueKey('reader-directory-chapter-chapter-3')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('尾声的离线正文'), findsOneWidget);
      expect(requests, [_chapters.first.itemId, _chapters.last.itemId]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final offline in [false, true]) {
    testWidgets(
      'paragraphs indent only the first line and wrap naturally (offline: $offline)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        // The content title now exposes a Text widget as well as its stable
        // reader key. Keep this paragraph-layout fixture in compact mode so
        // its title lookup identifies the content heading.
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'reader_info_mode': 'compact',
        });
        const first = '“尉迟，南宫，欧阳，上官，司马，东方……”';
        const second = '黎问音站在学校门口的优秀学生公告栏那，碎碎念着这些学生的姓氏，就明白了。';
        final cache = MemoryChapterCache();
        if (offline) {
          for (final chapter in _chapters) {
            await cache.write(
              bookId: 'reader-test',
              chapterId: chapter.itemId,
              title: chapter.title,
              text: '${chapter.title}\r\n　　$first\r\n\r\n  $second',
            );
          }
        }
        final requests = <String>[];
        await pumpReaderWidget(
          tester,
          _readerApp(
            chapterCache: cache,
            textScaler: TextScaler.linear(offline ? 1.3 : 1),
            chapterLoader: (chapter) async {
              requests.add(chapter.itemId);
              if (offline) throw StateError('网络断开');
              return normalizeChapterText(
                '<h1>${chapter.title}</h1><div>　　$first</div>'
                '<div>  $second</div>',
              );
            },
          ),
        );
        await pumpReaderAndSettle(tester);

        // The chapter heading remains visible through both its text and the
        // stable reader key used for content layout.
        expect(find.text('第一章'), findsOneWidget);
        expect(_chapterTitle('第一章'), findsOneWidget);
        expect(find.textContaining(first), findsOneWidget);
        expect(find.textContaining(second), findsOneWidget);
        if (offline) expect(requests, [_chapters.first.itemId]);
        final firstParagraph = find.byKey(const ValueKey('reader-paragraph-0'));
        final secondParagraph = find.byKey(
          const ValueKey('reader-paragraph-1'),
        );
        final firstRender = _paragraphRender(tester, firstParagraph);
        final contentBoxes = firstRender.getBoxesForSelection(
          const TextSelection(baseOffset: 1, extentOffset: first.length + 1),
        );
        expect(contentBoxes.length, greaterThan(1));
        expect(
          contentBoxes.first.left,
          closeTo(
            ReaderPreferences.defaultFontSize * (offline ? 1.3 : 1) * 2,
            2,
          ),
        );
        expect(contentBoxes[1].left, closeTo(0, .01));
        expect(contentBoxes.last.right, lessThan(firstRender.size.width - 9));
        final glyph = TextPainter(
          text: const TextSpan(
            text: '国',
            style: TextStyle(fontSize: ReaderPreferences.defaultFontSize),
          ),
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.linear(offline ? 1.3 : 1),
        )..layout();
        addTearDown(glyph.dispose);
        expect(
          tester.getRect(secondParagraph).top -
              tester.getRect(firstParagraph).bottom,
          closeTo(
            glyph.height * const ReaderPreferences().paragraphSpacing / 10,
            .01,
          ),
        );

        final secondRender = _paragraphRender(tester, secondParagraph);
        const selection = TextSelection(
          baseOffset: 1,
          extentOffset: second.length + 1,
        );
        final wideBoxes = secondRender.getBoxesForSelection(selection);
        final wideLineEnd = secondRender.getPositionForOffset(
          Offset(
            secondRender.size.width,
            (wideBoxes.first.top + wideBoxes.first.bottom) / 2,
          ),
        );
        await tester.binding.setSurfaceSize(const Size(280, 900));
        await pumpReaderAndSettle(tester);
        final narrowRender = _paragraphRender(tester, secondParagraph);
        final narrowBoxes = narrowRender.getBoxesForSelection(selection);
        final narrowLineEnd = narrowRender.getPositionForOffset(
          Offset(
            narrowRender.size.width,
            (narrowBoxes.first.top + narrowBoxes.first.bottom) / 2,
          ),
        );
        expect(narrowBoxes.length, greaterThanOrEqualTo(wideBoxes.length));
        expect(narrowLineEnd.offset, lessThan(wideLineEnd.offset));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('right tap scrolls one screen before changing chapter', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = _FakeReaderStore();
    await pumpReaderWidget(
      tester,
      _readerApp(chapterLoader: _longChapterLoader, readerStore: store),
    );
    await pumpReaderAndSettle(tester);

    final listView = tester.widget<ListView>(find.byType(ListView));
    final controller = listView.controller!;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(controller.offset, 0);

    final readingSurface = find.byKey(const ValueKey('reader-page-surface'));
    final surfaceRect = tester.getRect(readingSurface);
    final rightSide = Offset(
      surfaceRect.left + surfaceRect.width * 0.9,
      surfaceRect.top + surfaceRect.height * 0.5,
    );

    await tester.tapAt(rightSide);
    await pumpReaderAndSettle(tester);

    expect(find.byKey(const ValueKey('reader-toolbar')), findsNothing);
    expect(controller.offset, greaterThan(0));
    expect(find.text('第二章'), findsNothing);
    expect(store.entry?['episode'], 0);

    for (var attempt = 0; attempt < 20; attempt++) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      if ((controller.position.maxScrollExtent - controller.offset).abs() < 1) {
        break;
      }
    }
    expect(
      controller.position.maxScrollExtent - controller.offset,
      lessThan(2),
    );
    await tester.tapAt(rightSide);
    await pumpReaderAndSettle(tester);

    expect(_chapterTitle('第二章'), findsOneWidget);
    expect(store.entry?['episode'], 1);
  });

  testWidgets('directory locates, filters, reverses and opens chapters', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = _FakeReaderStore();
    await pumpReaderWidget(tester, _readerApp(readerStore: store));
    await pumpReaderAndSettle(tester);
    await _openMenu(tester);
    await tester.tap(find.text('目录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('目录'), findsOneWidget);
    final directoryFinder = find.byType(ReaderDirectorySheet);
    final directory = tester.widget<ReaderDirectorySheet>(directoryFinder);
    expect(directory.preset, ReaderThemePreset.light);
    expect(directory.embedded, isFalse);
    expect(directory.reverseToc, isFalse);
    final search = find.byKey(const ValueKey('reader-chapter-search'));
    expect(search, findsNothing);
    await tester.tap(find.byTooltip('搜索'));
    await pumpReaderAndSettle(tester);
    expect(search, findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('关闭搜索'),
        matching: find.byIcon(Icons.close),
      ),
      findsOneWidget,
    );
    for (var index = 0; index < _chapters.length; index++) {
      final row = find.byKey(
        ValueKey('reader-directory-chapter-${_chapters[index].itemId}'),
      );
      final semantics = tester.widget<Semantics>(
        find.ancestor(
          of: row,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.selected != null,
          ),
        ),
      );
      expect(semantics.properties.selected, index == 0);
      expect(
        find.descendant(of: row, matching: find.text(_chapters[index].title)),
        findsOneWidget,
      );
    }

    await tester.enterText(search, '尾声');
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('找到 1 章'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-directory-chapter-chapter-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-directory-chapter-chapter-2')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-directory-chapter-chapter-3')),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('关闭搜索'));
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    await tester.tap(find.text('升序'));
    await tester.pump();
    expect(find.text('降序'), findsOneWidget);
    expect(
      tester.widget<ReaderDirectorySheet>(directoryFinder).reverseToc,
      isFalse,
    );

    final firstChapter = find.byKey(
      const ValueKey('reader-directory-chapter-chapter-1'),
    );
    final lastChapter = find.byKey(
      const ValueKey('reader-directory-chapter-chapter-3'),
    );
    expect(
      tester.getCenter(lastChapter).dy,
      lessThan(tester.getCenter(firstChapter).dy),
    );

    await tester.tap(lastChapter);
    await pumpReaderAndSettle(tester);
    expect(_chapterTitle('尾声'), findsOneWidget);
    expect(store.entry?['episode'], 2);
  });

  testWidgets('appearance sheet fits a narrow screen with large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(280, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await pumpReaderWidget(
      tester,
      _readerApp(textScaler: const TextScaler.linear(2)),
    );
    await pumpReaderAndSettle(tester);
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('reader-settings')));
    await pumpReaderAndSettle(tester);

    // 坞上的「外观」直接进外观分类网格。
    expect(
      find.byKey(const ValueKey('reader-settings-category-grid')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom background persists after reopening the novel reader', (
    tester,
  ) async {
    // Real filesystem futures cannot complete in testWidgets' fake async zone.
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('reader-bg-persist-'),
    ))!;
    addTearDown(() async {
      ReaderBackgroundStore.debugInstance = null;
      if (await root.exists()) await root.delete(recursive: true);
    });
    final backgrounds = ReaderBackgroundStore(
      rootDirectoryProvider: () async => root,
    );
    ReaderBackgroundStore.debugInstance = backgrounds;
    final source = File('${root.path}/picked.png');
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
    );
    final privatePath = (await tester.runAsync(() async {
      await source.writeAsBytes(bytes);
      final path = await backgrounds.importFile(source.path, 'picked.png');
      await source.delete();
      expect(await File(path).readAsBytes(), bytes);
      return path;
    }))!;

    await const ReaderPreferences(
          themePreset: ReaderThemePreset.parchment,
          customImagePath: '',
        )
        .copyWith(
          customImagePath: privatePath,
          useCustomImage: true,
          customImageOverlayMode: ReaderImageOverlayMode.black,
          customImageOverlayOpacity: .4,
          customImageLightText: true,
        )
        .save();

    await _pumpReaderWithBackground(tester, imagePath: privatePath);
    expect(
      find.byKey(ValueKey('reader-custom-background-$privatePath')),
      findsOneWidget,
    );
    expect((await ReaderPreferences.load()).useCustomImage, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpReaderAndSettle(tester);
    await _pumpReaderWithBackground(tester, imagePath: privatePath);
    expect(
      find.byKey(ValueKey('reader-custom-background-$privatePath')),
      findsOneWidget,
    );
    final reopened = await ReaderPreferences.load();
    expect(reopened.useCustomImage, isTrue);
    expect(reopened.customImagePath, privatePath);
    expect(reopened.themePreset, ReaderThemePreset.parchment);
    expect(reopened.customImageOverlayMode, ReaderImageOverlayMode.black);
    expect(reopened.customImageOverlayOpacity, .4);
    expect(reopened.customImageLightText, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom background remains visible through paged and scroll content', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('reader-bg-content-'),
    ))!;
    addTearDown(() async {
      ReaderBackgroundStore.debugInstance = null;
      if (await root.exists()) await root.delete(recursive: true);
    });
    final backgrounds = ReaderBackgroundStore(
      rootDirectoryProvider: () async => root,
    );
    ReaderBackgroundStore.debugInstance = backgrounds;
    final bytes = await tester.runAsync(
      () => File('test/fixtures/reader_custom_background.png').readAsBytes(),
    );
    final imagePath = (await tester.runAsync(
      () => backgrounds.importBytes(bytes!, 'reader_custom_background.png'),
    ))!;

    Future<List<int>> centerPixel({
      Offset? position,
      String? captureName,
    }) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('reader-custom-background-capture')),
      );
      final point = boundary.globalToLocal(
        position ?? tester.getCenter(find.byType(ReaderPage)),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          if (const bool.fromEnvironment('READER_CAPTURE_VALIDATION') &&
              captureName != null) {
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            final directory = Directory('build/validation');
            await directory.create(recursive: true);
            await File('${directory.path}/$captureName.png').writeAsBytes(
              png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            );
          }
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final x = point.dx.round().clamp(0, image.width - 1);
          final y = point.dy.round().clamp(0, image.height - 1);
          final offset = (y * image.width + x) * 4;
          return [
            data.getUint8(offset),
            data.getUint8(offset + 1),
            data.getUint8(offset + 2),
            data.getUint8(offset + 3),
          ];
        } finally {
          image.dispose();
        }
      }))!;
    }

    Future<void> pumpMode(
      ReaderPageMode mode, {
      ReaderScrollChapterMode scrollMode = ReaderScrollChapterMode.joined,
      ReaderPageTurnStyle turnStyle = ReaderPageTurnStyle.slide,
    }) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await const ReaderPreferences(
            themePreset: ReaderThemePreset.light,
            pageMode: ReaderPageMode.paged,
          )
          .copyWith(
            pageMode: mode,
            pageTurnStyle: turnStyle,
            scrollChapterMode: scrollMode,
            customImagePath: imagePath,
            useCustomImage: true,
            customImageOverlayOpacity: 0,
          )
          .save();
      await prepareReaderPortTestConfiguration(tester);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('reader-custom-background-capture'),
            child: _readerApp(chapterLoader: _longChapterLoader),
          ),
        );
        final clock = Stopwatch()..start();
        while (find.textContaining('第 1 段').evaluate().isEmpty) {
          if (clock.elapsed > const Duration(seconds: 10)) {
            throw TimeoutException(
              'Reader did not finish loading $mode content',
            );
          }
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
        }
        await _precacheReaderImage(tester, imagePath);
      });
      await tester.pump(const Duration(milliseconds: 100));

      final preferences = await ReaderPreferences.load();
      final dynamic readerState = tester.state(find.byType(ReaderPage));
      final ReaderPreferences currentPreferences = readerState.debugPreferences;
      final ReaderPreferences displayPreferences =
          readerState.debugDisplayPreferences;
      final Color effectiveBackground =
          readerState.debugEffectiveBackgroundColor;
      final pager = find.byType(ReaderPagedView);
      final receivedBackground = pager.evaluate().isEmpty
          ? null
          : tester.widget<ReaderPagedView>(pager).backgroundColor;
      final runtimeEvidence =
          'reader background runtime: mode=$mode '
          'preferences==displayPreferences=${identical(currentPreferences, displayPreferences)} '
          'preferences.useCustomImage=${currentPreferences.useCustomImage} '
          'displayPreferences.useCustomImage=${displayPreferences.useCustomImage} '
          'effectiveBackgroundColor=$effectiveBackground '
          'preferences.effectiveBackgroundColor=${preferences.effectiveBackgroundColor} '
          'ReaderPagedView.backgroundColor=$receivedBackground';
      expect(currentPreferences.useCustomImage, isTrue);
      expect(displayPreferences.useCustomImage, isTrue);
      expect(identical(currentPreferences, displayPreferences), isTrue);
      expect(effectiveBackground, Colors.transparent);
      if (mode == ReaderPageMode.paged) {
        expect(receivedBackground, Colors.transparent);
      }
      final center = tester.getCenter(find.byType(ReaderPage));
      final coloredBoxes = <String>[];
      for (final element in find.byType(ColoredBox).evaluate()) {
        final box = element.renderObject;
        if (box is! RenderBox || !box.hasSize) continue;
        final topLeft = box.localToGlobal(Offset.zero);
        if (Rect.fromLTWH(
          topLeft.dx,
          topLeft.dy,
          box.size.width,
          box.size.height,
        ).contains(center)) {
          final ancestors = <String>[];
          element.visitAncestorElements((ancestor) {
            ancestors.add(ancestor.widget.runtimeType.toString());
            return ancestors.length < 8;
          });
          coloredBoxes.add(
            '${element.widget}: ${box.size} <- ${ancestors.join(' <- ')}',
          );
        }
      }
      final pixel = await centerPixel();
      if (pixel.join(',') != '0,220,255,255') {
        debugPrint(runtimeEvidence);
        debugPrint('reader center ColoredBox chain: $coloredBoxes');
        debugPrint('reader center pixel: $pixel');
      }
      expect(pixel, [0, 220, 255, 255]);
    }

    PageView pageView() => tester.widget<PageView>(
      find.descendant(
        of: find.byType(ReaderPagedView),
        matching: find.byType(PageView),
      ),
    );

    for (final turnStyle in [
      ReaderPageTurnStyle.slide,
      ReaderPageTurnStyle.cover,
      ReaderPageTurnStyle.curl,
    ]) {
      await pumpMode(ReaderPageMode.paged, turnStyle: turnStyle);
      final pager = tester.widget<ReaderPagedView>(
        find.byType(ReaderPagedView),
      );
      expect(pager.layout.pages.length, greaterThan(1));
      final turn = tester
          .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
          .turnPage(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final progress = turnStyle == ReaderPageTurnStyle.curl
          ? tester.widget<ReaderPageCurl>(find.byType(ReaderPageCurl)).progress
          : pageView().controller!.page!;
      expect(progress, allOf(greaterThan(0), lessThan(1)));
      final midTurnPixel = await centerPixel();
      expect(
        midTurnPixel[1] - midTurnPixel[0],
        greaterThan(100),
        reason: 'image background remains visible mid-turn for $turnStyle',
      );
      expect(midTurnPixel[2] - midTurnPixel[0], greaterThan(100));
      await pumpReaderAndSettle(tester);
      await turn;
      expect(await centerPixel(), [0, 220, 255, 255]);

      pageView().controller!.jumpToPage(pager.layout.pages.length - 1);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex,
        pager.layout.pages.length - 1,
      );
      for (final direction in [1, -1]) {
        final boundaryTurn = tester
            .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
            .turnPage(direction);
        // Follow the real ReaderPage load/rebuild without advancing its new
        // chapter animation until the host has supplied both chapter pages.
        await tester.runAsync(() async {
          final clock = Stopwatch()..start();
          while (find.byType(ReaderPagedView).evaluate().isEmpty ||
              tester
                      .widget<ReaderPagedView>(find.byType(ReaderPagedView))
                      .chapterTurn ==
                  null) {
            if (clock.elapsed > const Duration(seconds: 10)) {
              throw TimeoutException('No $turnStyle chapter turn: $direction');
            }
            await Future<void>.delayed(Duration.zero);
            await tester.pump();
          }
        });
        await tester.pump(const Duration(milliseconds: 100));
        final transitioning = tester.widget<ReaderPagedView>(
          find.byType(ReaderPagedView),
        );
        expect(transitioning.chapterTurn?.direction, direction);
        expect(
          tester
              .state<ReaderPagedViewState>(find.byType(ReaderPagedView))
              .isTurning,
          isTrue,
        );
        // The bottom padding is inside the chapter surface and clear of text
        // on both pages. Cyan channels prove the PNG still paints through the
        // host's chapter transition, including curl shading.
        final surface = tester.getRect(find.byType(ReaderPagedView));
        final pixel = await centerPixel(
          position: Offset(surface.center.dx, surface.bottom - 2),
          captureName: 'reader-chapter-${turnStyle.name}-$direction-mid',
        );
        expect(pixel[1] - pixel[0], greaterThan(100));
        expect(pixel[2] - pixel[0], greaterThan(100));
        await pumpReaderAndSettle(tester);
        await boundaryTurn;
        final arrived = tester.widget<ReaderPagedView>(
          find.byType(ReaderPagedView),
        );
        expect(arrived.chapterTurn, isNull);
        expect(arrived.layout.blocks.first.text, direction > 0 ? '第二章' : '第一章');
        expect(
          arrived.pageIndex,
          direction > 0 ? 0 : arrived.layout.pages.length - 1,
        );
        expect(arrived.endPage, isNull);
        expect(
          pageView().childrenDelegate.estimatedChildCount,
          arrived.layout.pages.length,
        );
        expect(
          arrived.layout.pages.every((page) => page.fragments.isNotEmpty),
          isTrue,
        );
        final lastPage = arrived.layout.pages.last;
        final lastFragment = lastPage.fragments.last;
        expect(lastPage.end, arrived.layout.textLength);
        expect(lastPage.height, lastFragment.top + lastFragment.height);
        if (direction < 0) {
          final textPage = find.byKey(
            ValueKey('reader-text-page-${arrived.pageIndex}'),
          );
          final lastParagraph = find.descendant(
            of: textPage,
            matching: find.byKey(
              ValueKey(
                'reader-paragraph-press-${lastFragment.block.index - 1}',
              ),
            ),
          );
          expect(
            tester.getBottomLeft(lastParagraph).dy -
                tester.getTopLeft(textPage).dy,
            closeTo(arrived.layout.spec.pagePadding + lastPage.height, .01),
          );
        }
        expect(
          await centerPixel(
            position: Offset(surface.center.dx, surface.bottom - 2),
            captureName: 'reader-chapter-${turnStyle.name}-$direction-settled',
          ),
          [0, 220, 255, 255],
        );
      }
    }

    await pumpMode(ReaderPageMode.scroll);
    await pumpMode(
      ReaderPageMode.scroll,
      scrollMode: ReaderScrollChapterMode.replace,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'a missing private background returns to its saved preset safely',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('reader-bg-missing-'),
      ))!;
      addTearDown(() async {
        ReaderBackgroundStore.debugInstance = null;
        if (await root.exists()) await root.delete(recursive: true);
      });
      final backgrounds = ReaderBackgroundStore(
        rootDirectoryProvider: () async => root,
      );
      ReaderBackgroundStore.debugInstance = backgrounds;
      await const ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
        customImagePath: '/missing/private-background.png',
        useCustomImage: true,
      ).save();

      await _pumpReaderWithBackground(tester);
      expect(find.byType(ReaderCustomBackground), findsNothing);
      final restored = await ReaderPreferences.load();
      expect(restored.useCustomImage, isFalse);
      expect(restored.customImagePath, isEmpty);
      expect(restored.themePreset, ReaderThemePreset.parchment);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor,
        ReaderThemePreset.parchment.backgroundColor,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'scroll mode: dragging past the top returns to the previous chapter',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 560));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpReaderWidget(tester, _readerApp());
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('这是 第一章 的正文。'), findsOneWidget);

      // The overscroll notifications are dispatched directly: tester.drag does
      // not produce drag overscroll against this harness, and the
      // gesture-to-notification path is framework behaviour this fix does
      // not touch. What changed is the listener's handling of the
      // notification, which is exactly what is exercised here.
      final listElement = tester.element(
        find.byKey(const ValueKey('reader-paragraph-list')),
      );
      final scrollable = Scrollable.of(
        tester.element(find.textContaining('这是 第一章 的正文。')),
      );
      OverscrollNotification(
        metrics: scrollable.position,
        context: listElement,
        overscroll: 100,
        velocity: 0,
        dragDetails: DragUpdateDetails(globalPosition: Offset.zero),
      ).dispatch(listElement);
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('这是 第二章 的正文。'), findsOneWidget);

      // Dragging past the top retreats to the previous chapter, landing at
      // its end — this used to do nothing (#27).
      final listElement2 = tester.element(
        find.byKey(const ValueKey('reader-paragraph-list')),
      );
      final scrollable2 = Scrollable.of(
        tester.element(find.textContaining('这是 第二章 的正文。')),
      );
      OverscrollNotification(
        metrics: scrollable2.position,
        context: listElement2,
        overscroll: -100,
        velocity: 0,
        dragDetails: DragUpdateDetails(globalPosition: Offset.zero),
      ).dispatch(listElement2);
      await pumpReaderAndSettle(tester);
      expect(find.textContaining('这是 第一章 的正文。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(
    tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
  );
  await pumpReaderAndSettle(tester);
}

Finder _chapterTitle(String title) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == title,
  ),
  matching: find.byKey(const ValueKey('reader-chapter-title')),
);

RenderParagraph _paragraphRender(WidgetTester tester, Finder paragraph) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: paragraph, matching: find.byType(RichText)),
    );

Future<void> _precacheReaderImage(WidgetTester tester, String path) async {
  // Image.file uses cacheWidth. A bare FileImage has a different cache key
  // and can finish decoding before the resized background reaches the page.
  final image = find.byKey(ValueKey('reader-custom-background-$path')).first;
  await precacheImage(tester.widget<Image>(image).image, tester.element(image));
}

Future<void> _pumpReaderWithBackground(
  WidgetTester tester, {
  String? imagePath,
}) async {
  await prepareReaderPortTestConfiguration(tester);
  await tester.runAsync(() async {
    await tester.pumpWidget(_readerApp());
    // Yield to real file I/O, then flush fake microtasks until the reader is ready.
    final clock = Stopwatch()..start();
    while (find.textContaining('这是 第一章 的正文。').evaluate().isEmpty) {
      if (clock.elapsed > const Duration(seconds: 10)) {
        throw TimeoutException('Reader did not finish loading its background');
      }
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
    }
    if (imagePath != null) {
      await precacheImage(
        FileImage(File(imagePath)),
        tester.element(find.byType(ReaderPage)),
      );
    }
  });
  await pumpReaderAndSettle(tester);
}

Widget _readerApp({
  ThemeData? theme,
  ChapterTextLoader? chapterLoader,
  int startIndex = 0,
  ReaderStore? readerStore,
  ChapterCache? chapterCache,
  bool localOnly = false,
  ChapterIdeasLoader? ideasLoader,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  return MaterialApp(
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: child!,
    ),
    home: ReaderPage(
      bookId: 'reader-test',
      title: '测试书籍',
      chapters: _chapters,
      startIndex: startIndex,
      localOnly: localOnly,
      chapterLoader: chapterLoader ?? _shortChapterLoader,
      readerStore: readerStore ?? _FakeReaderStore(),
      chapterCache: chapterCache ?? MemoryChapterCache(),
      ideasLoader: ideasLoader,
    ),
  );
}

final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章', volumeName: '正文'),
  Chapter(itemId: 'chapter-3', title: '尾声', volumeName: '正文'),
];

Future<String> _shortChapterLoader(Chapter chapter) async =>
    '${chapter.title}\n这是 ${chapter.title} 的正文。';

Future<String> _longChapterLoader(Chapter chapter) async {
  if (chapter.itemId != 'chapter-1') return _shortChapterLoader(chapter);
  return List.generate(
    120,
    (index) => '第 ${index + 1} 段。这是一段用于验证翻页行为的测试正文。',
  ).join('\n\n');
}

class _FakeReaderStore implements ReaderStore {
  Map<String, dynamic>? entry;
  double readSeconds = 0;
  bool failHistoryRead = false;
  bool failHistoryWrite = false;
  Future<void>? historyWriteDelay;

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async {
    if (failHistoryRead) throw StateError('history read failed');
    return entry == null ? null : Map<String, dynamic>.from(entry!);
  }

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    if (failHistoryWrite) throw StateError('history write failed');
    await historyWriteDelay;
    entry = Map<String, dynamic>.from(value);
  }

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {
    if (entry == null) return;
    entry = {
      ...entry!,
      'episode': episode,
      'progress': progress,
      'chapterId': ?chapterId,
      'position': ?position,
      'maxScroll': ?maxScroll,
    };
  }

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {
    readSeconds += seconds;
  }

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async => <String>{};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {}

  @override
  Future<void> forgetWatchedEpisodes(String id) async {}
}
