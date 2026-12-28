import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/legado_http_tts_store.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/desktop_platform.dart' show isMediaDesktop;
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/platform_capabilities.dart';
import 'package:fqapp/widgets/reader/reader_status_bar.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/settings/reader_settings_widgets.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';
import 'support/reader_settings_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    setSingleChapterPrefs({
      'reader_page_mode': 'scroll',
      'reader_info_mode': 'detailed',
    });
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  for (final custom in [false, true]) {
    testWidgets(
      '662 ${custom ? 'custom' : 'legacy'} hidden footer fills small screen and preserves the reading anchor',
      (tester) async {
        final oldShadows = debugDisableShadows;
        addTearDown(() => debugDisableShadows = oldShadows);
        addTearDown(ListeningSession.instance.clear);
        ListeningSession.instance.clear();
        await _size(tester, const Size(360, 640));
        await _loadPreviewFont(tester);
        setSingleChapterPrefs({
          'reader_page_mode': 'paged',
          'reader_info_mode': 'hidden',
          'reader_vertical_padding': 0.0,
          'reader_font_size': 24.0,
          'reader_listening_follow': false,
          'reader_theme_preset': 'eink',
          if (custom)
            'reader_style_v1': jsonEncode({
              '_unitsV1': true,
              'tipsConfigured': true,
              'headerMode': 2,
              'footerMode': 1,
            }),
        });
        final store = MemoryReaderStore();
        await pumpReaderWidget(tester, _app(_reader(store: store)));
        await pumpReaderAndSettle(tester);
        final kind = custom ? 'custom' : 'legacy';
        ReaderPagedView pager() =>
            tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
        await _captureFooter(tester, '$kind-idle', pager());
        expect(tester.getRect(_surface).height, 640);
        expect(pager().layout.spec.pageHeight, 640);
        expect(pager().layout.spec.paddingBottom, 0);

        final idleViewport = tester.getRect(_surface);
        await tester.tapAt(Offset(330, idleViewport.center.dy));
        await pumpReaderAndSettle(tester);
        await tester.pump(const Duration(milliseconds: 600));
        await pumpReaderAndSettle(tester);
        final anchor = store.entry!['textOffset'];
        final cue =
            pager().layout.pages[pager().pageIndex].fragments.first.text;
        void publish(bool playing) => ListeningSession.instance.update(
          bookId: 'interface-test',
          chapterId: 'chapter-1',
          chapterTitle: '第一章 山间来信',
          position: Duration.zero,
          duration: const Duration(minutes: 1),
          playing: playing,
          cue: cue,
        );
        void expectAnchor() {
          expect(store.entry!['textOffset'], anchor);
          expect(pager().layout.pages[pager().pageIndex].start, anchor);
          expect(tester.getRect(_surface).top, idleViewport.top);
        }

        publish(true);
        await pumpReaderAndSettle(tester);
        final playingViewport = tester.getRect(_surface);
        void expectPlayback() {
          expectAnchor();
          expect(tester.getRect(_surface), playingViewport);
          final pill = tester.getRect(
            find.byKey(const ValueKey('reader_player_pill')),
          );
          expect(pill.top, greaterThanOrEqualTo(playingViewport.bottom));
          expect(pill.bottom, lessThanOrEqualTo(640));
        }

        expectPlayback();
        await _captureFooter(tester, '$kind-playing', pager());
        final activeLayout = pager().layout;
        await tester.pump(const Duration(seconds: 5));
        await pumpReaderAndSettle(tester);
        expectPlayback();
        expect(pager().layout, same(activeLayout));
        publish(false);
        await pumpReaderAndSettle(tester);
        expectPlayback();
        await tester.tapAt(playingViewport.center);
        // Listening installs a double-tap recognizer; a single menu tap is
        // dispatched only after its double-tap deadline.
        await tester.pump(const Duration(milliseconds: 350));
        await pumpReaderAndSettle(tester);
        expect(tester.getRect(_surface), playingViewport);
        expect(pager().layout, same(activeLayout));
        expect(find.byKey(const ValueKey('reader_player_pill')), findsNothing);
        await tester.tapAt(playingViewport.center);
        await tester.pump(const Duration(milliseconds: 350));
        await pumpReaderAndSettle(tester);
        expectPlayback();
        ListeningSession.instance.clear();
        await pumpReaderAndSettle(tester);
        expect(tester.getRect(_surface), idleViewport);
        expectAnchor();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final chapterMode in ['replace', 'joined']) {
    testWidgets(
      '662 $chapterMode scrolling keeps its pixel anchor across playback',
      (tester) async {
        ListeningSession.instance.clear();
        addTearDown(ListeningSession.instance.clear);
        await _size(tester, const Size(360, 640));
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'reader_scroll_chapter_mode': chapterMode,
          'reader_info_mode': 'hidden',
          'reader_vertical_padding': 0.0,
          'reader_listening_follow': false,
        });
        await pumpReaderWidget(tester, _app(_reader()));
        await pumpReaderAndSettle(tester);
        final controller = tester
            .widget<Scrollable>(
              find
                  .descendant(of: _surface, matching: find.byType(Scrollable))
                  .first,
            )
            .controller!;
        controller.jumpTo(510.3);
        await tester.pump(const Duration(milliseconds: 600));
        await pumpReaderAndSettle(tester);
        final offset = controller.offset;
        ListeningSession.instance.update(
          bookId: 'interface-test',
          chapterId: 'chapter-1',
          chapterTitle: '第一章 山间来信',
          position: Duration.zero,
          duration: const Duration(minutes: 1),
          playing: true,
        );
        await pumpReaderAndSettle(tester);
        expect(controller.offset, closeTo(offset, .01));
        ListeningSession.instance.markCompleted();
        await pumpReaderAndSettle(tester);
        expect(controller.offset, closeTo(offset, .01));
        ListeningSession.instance.clear();
        await pumpReaderAndSettle(tester);
        expect(controller.offset, closeTo(offset, .01));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final turnStyle in ['slide', 'curl']) {
    testWidgets('662 $turnStyle completion waits for the page turn', (
      tester,
    ) async {
      ListeningSession.instance.clear();
      addTearDown(ListeningSession.instance.clear);
      await _size(tester, const Size(360, 640));
      setSingleChapterPrefs({
        'reader_page_mode': 'paged',
        'reader_page_turn_style': turnStyle,
        'reader_info_mode': 'hidden',
        'reader_vertical_padding': 0.0,
        'reader_listening_follow': false,
        'reader_style_v1': jsonEncode({
          '_unitsV1': true,
          'tipsConfigured': false,
        }),
      });
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      ListeningSession.instance.update(
        bookId: 'interface-test',
        chapterId: 'chapter-1',
        chapterTitle: '第一章 山间来信',
        position: Duration.zero,
        duration: const Duration(minutes: 1),
        playing: true,
      );
      await pumpReaderAndSettle(tester);
      final pagerFinder = find.byType(ReaderPagedView);
      final state = tester.state<ReaderPagedViewState>(pagerFinder);
      final before = tester.widget<ReaderPagedView>(pagerFinder).layout;
      final target = before.pages[1].start;
      unawaited(state.turnPage(1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.isTurning, isTrue);
      ListeningSession.instance.markCompleted();
      await tester.pump();
      await tester.pump();
      expect(tester.widget<ReaderPagedView>(pagerFinder).layout, same(before));
      await pumpReaderAndSettle(tester);
      final after = tester.widget<ReaderPagedView>(pagerFinder);
      expect(state.isTurning, isFalse);
      expect(after.layout.spec.pageHeight, 640);
      expect(after.layout.pages[after.pageIndex].start, target);
      final nextTarget = after.layout.pages[after.pageIndex + 1].start;
      unawaited(state.turnPage(1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.isTurning, isTrue);
      ListeningSession.instance.update(
        bookId: 'interface-test',
        chapterId: 'chapter-1',
        chapterTitle: '第一章 山间来信',
        position: Duration.zero,
        duration: const Duration(minutes: 1),
        playing: true,
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<ReaderPagedView>(pagerFinder).layout,
        same(after.layout),
      );
      await pumpReaderAndSettle(tester);
      final restarted = tester.widget<ReaderPagedView>(pagerFinder);
      expect(restarted.layout.spec.pageHeight, 608);
      expect(restarted.layout.pages[restarted.pageIndex].start, nextTarget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('662 information and margin settings immediately repaginate', (
    tester,
  ) async {
    await _size(tester, const Size(360, 640));
    setSingleChapterPrefs({
      'reader_page_mode': 'paged',
      'reader_info_mode': 'compact',
      'reader_vertical_padding': 16.0,
      'reader_style_v1': jsonEncode({
        '_unitsV1': true,
        'tipsConfigured': false,
      }),
    });
    await pumpReaderWidget(tester, _app(_reader()));
    await pumpReaderAndSettle(tester);
    ReaderPagedView pager() =>
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    final initial = pager().layout;
    await _openAppearance(tester);
    await openReaderSettingsCategory(tester, 'page');
    await setReaderSliderValue(tester, 'reader-vertical-padding', 0);
    final zeroMargin = pager().layout;
    expect(zeroMargin, isNot(same(initial)));
    expect(zeroMargin.spec.pageHeight, initial.spec.pageHeight + 32);
    final hidden = find.byKey(const ValueKey('reader-info-hidden'));
    await tester.ensureVisible(hidden);
    await tester.pumpAndSettle();
    await tester.tap(hidden);
    await pumpReaderAndSettle(tester);
    expect(pager().layout, isNot(same(zeroMargin)));
    expect(pager().layout.spec.pageHeight, 640);
    expect(
      pager().layout.pages.length,
      lessThanOrEqualTo(initial.pages.length),
    );
    final compact = find.byKey(const ValueKey('reader-info-compact'));
    // Exercise the real setting callback directly after the small-screen
    // sheet has scrolled to its opposite edge (same approach as sliders).
    tester.widget<ReaderSettingsChip>(compact).onTap!();
    // The embedded behavior sheet and its parent each coalesce for 120ms.
    await tester.pump(const Duration(milliseconds: 300));
    await pumpReaderAndSettle(tester);
    expect(pager().layout.spec.pageHeight, zeroMargin.spec.pageHeight);
    await closeReaderSettingsSheet(tester);
    await pumpReaderAndSettle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'menu hides footer progress without moving the viewport or saved position',
    (tester) async {
      await _size(tester, const Size(390, 800));
      for (final mode in ['detailed', 'compact']) {
        setSingleChapterPrefs({
          'reader_page_mode': 'scroll',
          'reader_info_mode': mode,
        });
        final store = MemoryReaderStore();
        await pumpReaderWidget(tester, _app(_reader(store: store)));
        await pumpReaderAndSettle(tester);
        final controller = _controller(tester);
        controller.jumpTo(450);
        await tester.pump(const Duration(milliseconds: 600));
        await pumpReaderAndSettle(tester);
        final viewport = tester.getRect(_surface);
        final paragraph = _firstVisibleParagraph(tester);
        final paragraphRect = tester.getRect(find.byKey(paragraph));
        expect(
          tester
              .widget<ReaderStatusBar>(find.byType(ReaderStatusBar))
              .showProgress,
          isTrue,
        );
        for (var i = 0; i < 4; i++) {
          await tester.tapAt(viewport.center);
          await tester.pump(const Duration(milliseconds: 80));
          expect(tester.getRect(_surface), viewport);
          expect(controller.offset, 450);
          expect(
            tester
                .widget<ReaderStatusBar>(find.byType(ReaderStatusBar))
                .showProgress,
            i.isOdd,
          );
          await pumpReaderAndSettle(tester);
          expect(tester.getRect(find.byKey(paragraph)), paragraphRect);
          expect(store.entry?['position'], 450);
          expect(find.byKey(const ValueKey('reader-clock')), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets('back first closes the menu and then leaves the reader', (
    tester,
  ) async {
    final device = _Device();
    await pumpReaderWidget(
      tester,
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _reader(device: device),
                ),
              ),
              child: const Text('打开阅读'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开阅读'));
    await pumpReaderAndSettle(tester);
    await _openMenu(tester);
    await tester.binding.handlePopRoute();
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-controls')), findsNothing);
    await tester.binding.handlePopRoute();
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderPage), findsNothing);
    expect(device.calls.last, 'close');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('clock and battery update while the menu is hidden', (
    tester,
  ) async {
    final device = _Device();
    await pumpReaderWidget(tester, _app(_reader(device: device)));
    await pumpReaderAndSettle(tester);
    expect(find.text('21:16'), findsOneWidget);
    expect(find.text('64%'), findsOneWidget);
    device.events.add(
      ReaderDeviceStatus(time: DateTime(2026, 9, 10, 21, 17), battery: 63),
    );
    await tester.pump();
    expect(find.text('21:17'), findsOneWidget);
    expect(find.text('63%'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-controls')), findsNothing);
    final oldProgress = tester
        .widget<Text>(find.byKey(const ValueKey('reader-progress')))
        .data;
    _controller(tester).jumpTo(350);
    await pumpReaderAndSettle(tester);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('reader-progress'))).data,
      isNot(oldProgress),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('brightness follows the user choice and reader lifecycle', (
    tester,
  ) async {
    final device = _Device();
    await pumpReaderWidget(tester, _app(_reader(device: device)));
    await pumpReaderAndSettle(tester);
    expect(device.calls, contains('start:true:0.5'));
    await _openMenu(tester);
    await _openSettings(tester);
    // 亮度在「屏幕」分类里。
    await openReaderSettingsCategory(tester, 'page');
    await setReaderSliderValue(tester, 'reader-brightness', 0.3);
    expect(device.calls, contains('brightness:false:0.3'));
    expect((await ReaderPreferences.load()).followSystemBrightness, isFalse);
    await setReaderSliderValue(tester, 'reader-negative-brightness', 0.45);
    expect(
      tester
          .widget<ImageFiltered>(
            find.byKey(const ValueKey('reader-negative-brightness-filter')),
          )
          .enabled,
      isTrue,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(device.calls.last, 'suspend');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpReaderAndSettle(tester);
    expect(device.calls.last, 'start:false:0.3');
    await tester.ensureVisible(
      find.byKey(const ValueKey('reader-follow-system')),
    );
    await tester.tap(find.byKey(const ValueKey('reader-follow-system')));
    await pumpReaderAndSettle(tester);
    expect(device.calls.last, 'brightness:true:0.3');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(device.calls.last, 'close');
    expect((await ReaderPreferences.load()).followSystemBrightness, isTrue);
    expect((await ReaderPreferences.load()).negativeBrightness, 0.45);
  });

  testWidgets(
    'appearance edits keep the current paragraph and persist new settings',
    (tester) async {
      await _size(tester, const Size(390, 800));
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      _controller(tester).jumpTo(510);
      await pumpReaderAndSettle(tester);
      final anchor = _firstVisibleParagraph(tester);
      await _openAppearance(tester);
      // 字号与字距、标题对齐都在「字体」分类。
      await openReaderSettingsCategory(tester, 'font');
      // 字号滑条拖的是官方档位表下标：第 4 格 = 19pt。
      await setReaderSliderValue(
        tester,
        'reader-font-size',
        ReaderPreferences.fontSizeIndex(19).toDouble(),
      );
      expect(_firstVisibleParagraph(tester), anchor);
      await setReaderSliderValue(tester, 'reader-letter-spacing', 0.1);
      await tester.ensureVisible(find.text('居中'));
      await tester.tap(find.text('居中'));
      await pumpReaderAndSettle(tester);
      // 上下边距在「屏幕」分类里；默认 16。
      await backToReaderSettingsCategories(tester);
      await openReaderSettingsCategory(tester, 'page');
      await setReaderSliderValue(tester, 'reader-vertical-padding', 28);
      await closeReaderSettingsSheet(tester);
      final preferences = await ReaderPreferences.load();
      expect(preferences.fontSize, 19);
      expect(preferences.letterSpacing, closeTo(0.1, 0.001));
      expect(preferences.titleAlignment, ReaderTitleAlignment.center);
      expect(preferences.verticalPadding, 28);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'night directory uses the reader palette instead of the app day theme',
    (tester) async {
      setSingleChapterPrefs({
        'reader_theme_preset': 'dark',
        'reader_page_mode': 'scroll',
      });
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      await _openMenu(tester);
      await tester.tap(find.text('目录'));
      await pumpReaderAndSettle(tester);
      final directory = find.text('目录');
      expect(
        Theme.of(tester.element(directory)).colorScheme.brightness,
        Brightness.dark,
      );
      await tester.tap(
        find.byKey(const ValueKey('reader-directory-chapter-chapter-2')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.byKey(const ValueKey('reader-controls')), findsNothing);
      expect(find.text('第二章 远山'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final local in [false, true]) {
    testWidgets(
      '未配置 HTTP 规则时保留系统朗读偏好 (localOnly=$local)',
      (tester) async {
        await _size(tester, const Size(390, 800));
        final prefs = AudioPreferences.instance;
        final original = prefs.listenEngine.value;
        final rules = LegadoHttpTtsStore.instance;
        addTearDown(() async {
          rules.resetForTest();
          await prefs.setListenEngine(original);
        });
        await prefs.setListenEngine(ListenEngine.system);
        rules.resetForTest();
        await rules.load();
        expect(rules.selectedRule, isNull);
        await pumpReaderWidget(tester, _app(_reader(localOnly: local)));
        await pumpReaderAndSettle(tester);
        await _openListeningSettings(tester);
        await tester.tap(find.text('HTTP 朗读'));
        await pumpReaderAndSettle(tester);
        expect(find.textContaining('请先在 设置'), findsOneWidget);
        await prefs.reload();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(prefs.listenEngine.value, ListenEngine.system);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets(
    'Android can reselect smart audio after choosing system TTS',
    (tester) async {
      await _size(tester, const Size(390, 800));
      final preferences = AudioPreferences.instance;
      final original = preferences.listenEngine.value;
      addTearDown(() => preferences.listenEngine.value = original);
      await preferences.setListenEngine(ListenEngine.smart);
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      await _openListeningSettings(tester);
      await tester.tap(find.text('系统朗读'));
      await pumpReaderAndSettle(tester);
      expect(preferences.listenEngine.value, ListenEngine.system);

      // Reopening the book must not turn the settings entry into a play button.
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      await _openListeningSettings(tester);
      expect(find.text('智能朗读'), findsOneWidget);
      await tester.tap(find.text('智能朗读'));
      await tester.pump();
      expect(preferences.listenEngine.value, ListenEngine.smart);
      await tester.pumpWidget(const SizedBox.shrink());
      // 选中后会立即取音源；走完请求的超时计时器。
      await tester.pump(const Duration(seconds: 31));
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android can dismiss the source picker with HTTP selected',
    (tester) async {
      await _size(tester, const Size(390, 800));
      final preferences = AudioPreferences.instance;
      final original = preferences.listenEngine.value;
      addTearDown(() => preferences.listenEngine.value = original);
      await preferences.setListenEngine(ListenEngine.http);
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      await _openListeningSettings(tester);
      expect(find.text('智能朗读'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await pumpReaderAndSettle(tester);
      expect(preferences.listenEngine.value, ListenEngine.http);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Android local books only offer system and HTTP narration',
    (tester) async {
      await _size(tester, const Size(390, 800));
      await pumpReaderWidget(tester, _app(_reader(localOnly: true)));
      await pumpReaderAndSettle(tester);
      await _openListeningSettings(tester);
      expect(find.text('系统朗读'), findsOneWidget);
      expect(find.text('HTTP 朗读'), findsOneWidget);
      expect(find.text('智能朗读'), findsNothing);
      expect(find.text('从本页播放'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await pumpReaderAndSettle(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'the listening source sheet follows the reader preset',
    (tester) async {
      await _size(tester, const Size(390, 800));
      await pumpReaderWidget(tester, _app(_reader()));
      await pumpReaderAndSettle(tester);
      await _openMenu(tester);
      if (isMediaDesktop) {
        await tester.tap(
          find.byKey(const ValueKey('desktop-reader-listen-more')),
        );
        await pumpReaderAndSettle(tester);
        await tester.tap(find.text('继续上次听书'));
      } else {
        await tester.tap(find.byKey(const ValueKey('reader-settings')));
        await pumpReaderAndSettle(tester);
        await openReaderSettingsCategory(tester, 'listening');
        await tester.ensureVisible(find.text('听书方式'));
        await tester.tap(find.text('听书方式'));
      }
      // The entry's busy indicator runs until the source sheet closes.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final frame = tester.widget<ReaderSettingsSheetFrame>(
        find.byType(ReaderSettingsSheetFrame),
      );
      expect(frame.preset, ReaderThemePreset.light);
      expect(find.text('听书方式'), findsOneWidget);
      final sheet = find.byType(ReaderSettingsSheetFrame);
      for (final icon in [
        LucideIcons.headphones,
        LucideIcons.locate_fixed,
        if (supportsSystemTts) LucideIcons.mic,
      ]) {
        expect(
          find.descendant(of: sheet, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }
      expect(
        find.text('系统朗读'),
        supportsSystemTts ? findsOneWidget : findsNothing,
      );

      await tester.tap(find.byTooltip('关闭'));
      await pumpReaderAndSettle(tester);
      expect(find.byType(ReaderSettingsSheetFrame), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('a cancelled font import keeps the existing appearance', (
    tester,
  ) async {
    await pumpReaderWidget(tester, _app(_reader()));
    await pumpReaderAndSettle(tester);
    await _openAppearance(tester);
    await openReaderSettingsCategory(tester, 'font');
    await tester.ensureVisible(
      find.byKey(const ValueKey('reader-font-picker')),
    );
    await tester.tap(find.byKey(const ValueKey('reader-font-picker')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.text('导入字体'));
    await pumpReaderAndSettle(tester);
    expect(find.text('系统字体'), findsOneWidget);
    expect(find.textContaining('无法载入字体'), findsNothing);
    await tester.tap(find.byTooltip('关闭字体设置'));
    await pumpReaderAndSettle(tester);
    await closeReaderSettingsSheet(tester);
    expect((await ReaderPreferences.load()).fontPath, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Windows 悬停打开听书菜单后可取消和选择，底栏恢复自动隐藏',
    (tester) async {
      await _size(tester, const Size(390, 800));
      await pumpReaderWidget(tester, _app(_reader(localOnly: true)));
      await pumpReaderAndSettle(tester);
      final button = find.byKey(const ValueKey('desktop-reader-listen-more'));
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(180, 600));
      addTearDown(mouse.removePointer);
      for (final cancel in [true, false]) {
        expect(button, findsNothing);
        await mouse.moveTo(const Offset(180, 790));
        await pumpReaderAndSettle(tester);
        final anchor = tester.getRect(button);
        await mouse.moveTo(anchor.center);
        await mouse.down(anchor.center);
        await mouse.up();
        await pumpReaderAndSettle(tester);
        final action = find.descendant(
          of: find.byType(PopupMenuItem<String>),
          matching: find.text('听书方式'),
        );
        expect(tester.getBottomLeft(action).dy, lessThan(anchor.top));
        final target = cancel
            ? const Offset(40, 250)
            : tester.getCenter(action);
        await mouse.moveTo(target);
        await pumpReaderAndSettle(tester);
        expect(button, findsOneWidget);
        await mouse.down(target);
        await mouse.up();
        await pumpReaderAndSettle(tester);
        expect(action, findsNothing);
        expect(
          find.text('使用自定义在线朗读规则'),
          cancel ? findsNothing : findsOneWidget,
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'Windows local books hide system-only listening entries',
    (tester) async {
      await _size(tester, const Size(390, 800));
      await pumpReaderWidget(tester, _app(_reader(localOnly: true)));
      await pumpReaderAndSettle(tester);
      await _openMenu(tester);
      expect(
        find.byKey(const ValueKey('desktop-reader-listen')),
        findsOneWidget,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('desktop-reader-listen')))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
      );
      await tester.tap(
        find.byKey(const ValueKey('desktop-reader-listen-more')),
      );
      await pumpReaderAndSettle(tester);
      await tester.tap(find.text('听书方式'));
      await pumpReaderAndSettle(tester);
      expect(find.text('使用自定义在线朗读规则'), findsOneWidget);
      expect(find.text('使用作品自带音频'), findsNothing);
      expect(find.text('系统朗读'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  for (final layout in [
    (name: 'portrait', size: const Size(390, 844), scale: 1.0),
    (name: 'narrow large text', size: const Size(280, 600), scale: 2.0),
    (name: 'landscape', size: const Size(780, 360), scale: 1.4),
  ]) {
    testWidgets('reader panels fit ${layout.name}', (tester) async {
      final previousShadows = debugDisableShadows;
      try {
        await _size(tester, layout.size);
        if (layout.name == 'portrait') await _loadPreviewFont(tester);
        await pumpReaderWidget(tester, _app(_reader(), scale: layout.scale));
        await pumpReaderAndSettle(tester);
        expect(tester.takeException(), isNull);
        if (layout.name == 'portrait') await _capture(tester, 'reading');
        await _openMenu(tester);
        expect(tester.takeException(), isNull);
        if (layout.name == 'portrait') await _capture(tester, 'menu');
        await _openSettings(tester);
        expect(
          find.byKey(const ValueKey('reader-settings-category-grid')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        if (layout.name == 'portrait') await _capture(tester, 'appearance');
        // 主题 chips 在「主题」分类里。
        await openReaderSettingsCategory(tester, 'theme');
        await tester.ensureVisible(
          find.byKey(const ValueKey('reader-theme-dark')),
        );
        await tester.tap(find.byKey(const ValueKey('reader-theme-dark')));
        await pumpReaderAndSettle(tester);
        await closeReaderSettingsSheet(tester);
        await pumpReaderAndSettle(tester);
        expect(tester.takeException(), isNull);
        if (layout.name == 'portrait') await _capture(tester, 'night');
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDisableShadows = previousShadows;
      }
    });
  }
}

final _surface = find.byKey(const ValueKey('reader-page-surface'));
final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章 山间来信', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章 远山', volumeName: '正文'),
];

ReaderPage _reader({
  MemoryReaderStore? store,
  _Device? device,
  bool localOnly = false,
}) => ReaderPage(
  bookId: 'interface-test',
  title: '山川来信',
  chapters: _chapters,
  startIndex: 0,
  localOnly: localOnly,
  readerDevice: device ?? _Device(),
  readerStore: store ?? MemoryReaderStore(),
  chapterCache: MemoryChapterCache(),
  chapterLoader: (_) async => List.generate(
    60,
    (index) => _paragraphs[index % _paragraphs.length],
  ).join('\n\n'),
);

const _paragraphs = [
  '清晨的风从窗边吹来，带着山间草木的清香。林舟推开木窗，看见远处的云正慢慢越过山脊。',
  '桌上放着一封尚未拆开的信，纸张微微泛黄，封口处印着一个熟悉的名字。他在窗前坐下，将信小心地展开。',
  '“如果有一天，你再次走到这条路的尽头，请记得停下来，听一听风的声音。”',
  '窗外传来鸟鸣，清亮又遥远。那些被时光掩藏的往事，仿佛随着这句话，重新有了颜色。',
  '他把信收进口袋，带上那本翻过许多遍的旧书。山路就在门外，阳光落在石阶上，一直延伸向远方。',
];

Widget _app(Widget child, {double scale = 1}) => MaterialApp(
  builder: (context, child) => RepaintBoundary(
    key: const ValueKey('reader-preview-boundary'),
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
  ),
  home: child,
);

Future<void> _size(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

ScrollController _controller(WidgetTester tester) => tester
    .widget<ListView>(find.byKey(const ValueKey('reader-paragraph-list')))
    .controller!;

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(tester.getRect(_surface).center);
  await pumpReaderAndSettle(tester);
}

Future<void> _openListeningSettings(WidgetTester tester) async {
  await _openAppearance(tester);
  await openReaderSettingsCategory(tester, 'listening');
  await tester.ensureVisible(find.text('听书方式'));
  await tester.tap(find.text('听书方式'));
  // The entry stays busy until the chooser closes.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _openAppearance(WidgetTester tester) async {
  await _openMenu(tester);
  await _openSettings(tester);
}

ValueKey<String> _firstVisibleParagraph(WidgetTester tester) {
  final top = tester.getRect(_surface).top;
  for (var i = 0; i < 60; i++) {
    final key = ValueKey('reader-paragraph-$i');
    final finder = find.byKey(key);
    if (finder.evaluate().isEmpty) continue;
    if (tester.getRect(finder).bottom > top) return key;
  }
  throw StateError('No visible paragraph');
}

class _Device extends ReaderDevice {
  final events = StreamController<ReaderDeviceStatus>.broadcast(sync: true);
  final calls = <String>[];
  final status = ReaderDeviceStatus(
    time: DateTime(2026, 9, 10, 21, 16),
    battery: 64,
    systemBrightness: 0.45,
  );

  _Device() {
    addTearDown(events.close);
  }
  @override
  Stream<ReaderDeviceStatus> get changes => events.stream;
  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async {
    calls.add('start:$followSystem:$brightness');
    return status;
  }

  @override
  Future<bool> setBrightness({
    required bool followSystem,
    required double brightness,
  }) async {
    calls.add('brightness:$followSystem:$brightness');
    return true;
  }

  @override
  Future<void> suspend() async {
    calls.add('suspend');
  }

  @override
  Future<void> close() async {
    calls.add('close');
  }

  @override
  Future<ReaderFont?> pickFont() async => null;
}

const _previewFont = String.fromEnvironment('READER_PREVIEW_FONT');
const _footerCapture = String.fromEnvironment('READER_FOOTER_CAPTURE');

Future<void> _captureFooter(
  WidgetTester tester,
  String name,
  ReaderPagedView pager,
) async {
  if (_footerCapture.isEmpty || _previewFont.isEmpty) return;
  final viewport = tester.getRect(_surface);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('reader-preview-boundary')),
  );
  await tester.runAsync(() async {
    final directory = Directory('build/validation/reader-footer-662');
    await directory.create(recursive: true);
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${directory.path}/$_footerCapture-$name.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      await File('${directory.path}/$_footerCapture-$name.json').writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'viewport': {'width': viewport.width, 'height': viewport.height},
          'pageHeight': pager.layout.spec.pageHeight,
          'pages': pager.layout.pages.length,
          'pageIndex': pager.pageIndex,
          'pageStart': pager.layout.pages[pager.pageIndex].start,
          'paddingBottom': pager.layout.spec.paddingBottom,
          'font': 'Microsoft YaHei (injected test font)',
          'capture':
              'Flutter widget-engine render on Windows; not an eink device',
        }),
      );
    } finally {
      image.dispose();
    }
  });
}

Future<void> _loadPreviewFont(WidgetTester tester) async {
  if (_previewFont.isEmpty) return;
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final bytes = await File(_previewFont).readAsBytes();
    final loader = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_previewFont.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('reader-preview-boundary')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('build/validation/reader-interface-20260910/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

/// 从阅读菜单的「外观」直接打开阅读设置面板。
Future<void> _openSettings(WidgetTester tester) async {
  if (find
      .byKey(const ValueKey('reader-settings-category-grid'))
      .evaluate()
      .isNotEmpty) {
    return;
  }
  await tester.tap(find.byKey(const ValueKey('reader-settings')));
  await pumpReaderAndSettle(tester);
}
