import 'dart:convert';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_classic_chrome.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

class _StubDevice extends ReaderDevice {
  @override
  Stream<ReaderDeviceStatus> get changes => const Stream.empty();

  @override
  Future<ReaderDeviceStatus?> start({
    required bool followSystem,
    required double brightness,
  }) async => ReaderDeviceStatus(
    time: DateTime(2026, 4, 15, 20, 30),
    battery: 82,
    systemBrightness: 0.45,
  );
}

class _CountingReaderStore extends MemoryReaderStore {
  int progressWrites = 0;

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    progressWrites++;
    await super.addHistory(value);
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
    progressWrites++;
    await super.updateProgress(
      id,
      episode,
      progress,
      chapterId: chapterId,
      position: position,
      maxScroll: maxScroll,
    );
  }
}

List<Chapter> _chapters(int count) => [
  for (var i = 0; i < count; i++)
    Chapter(itemId: 'c${i + 1}', title: '第${i + 1}章', volumeName: '正文'),
];

String _longChapterText(Chapter chapter) => List.generate(
  36,
  (index) =>
      '${chapter.title} 第$index段：长风破浪会有时，直挂云帆济沧海，'
      '用于验证进度条拖动与上下章按钮跳转的正文内容。',
).join('\n\n');

Future<void> _mountReader(
  WidgetTester tester,
  AppThemeStyleStore styleStore, {
  List<Chapter>? chapters,
  int startIndex = 0,
  Size size = const Size(390, 844),
  TextScaler? textScaler,
  ReaderPreferences? readerPreferences,
  Map<String, Object> rawPreferences = const {},
  _CountingReaderStore? readerStore,
  List<String>? loads,
  ChapterTextLoader? chapterLoader,
}) async {
  SharedPreferences.setMockInitialValues(rawPreferences);
  if (readerPreferences != null) {
    await readerPreferences.save();
  }
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  Widget home = ReaderPage(
    bookId: 'reader-progress-nav-test',
    title: '进度与切章回归测试',
    chapters: chapters ?? _chapters(3),
    startIndex: startIndex,
    readerDevice: _StubDevice(),
    readerStore: readerStore ?? _CountingReaderStore(),
    chapterCache: MemoryChapterCache(),
    chapterLoader: (chapter) async {
      loads?.add(chapter.itemId);
      if (chapterLoader != null) return chapterLoader(chapter);
      return _longChapterText(chapter);
    },
  );
  if (textScaler != null) {
    final reader = home;
    home = Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: reader,
      ),
    );
  }

  await pumpReaderWidget(tester, AppUiHost(store: styleStore, home: home));
  await pumpReaderAndSettle(tester);
}

Future<void> _toggleMenu(WidgetTester tester) async {
  final center = tester
      .getRect(find.byKey(const ValueKey('reader-page-surface')))
      .center;
  await tester.tapAt(center);
  await pumpReaderAndSettle(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(disposeReaderPortTestConfiguration);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  for (final dispose in [true, false]) {
    testWidgets('idle reader retains synced chapter on dispose=$dispose', (
      tester,
    ) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final store = _CountingReaderStore();
      await _mountReader(
        tester,
        styleStore,
        readerStore: store,
        chapters: _chapters(10),
        startIndex: 4,
      );
      expect(store.entry?['chapterId'], 'c5');
      // Sync updates storage while the visible page stays at chapter 5.
      store.entry = {
        ...store.entry!,
        'chapterId': 'c9',
        'episode': 8,
        'time': 900,
      };
      final writes = store.progressWrites;
      if (dispose) {
        await pumpReaderWidget(tester, const SizedBox.shrink());
      } else {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      }
      await tester.pump();
      expect(store.entry?['chapterId'], 'c9');
      expect(store.progressWrites, writes);
    });
  }

  testWidgets('an actual page turn still saves over a remote chapter', (
    tester,
  ) async {
    final styleStore = AppThemeStyleStore();
    addTearDown(styleStore.dispose);
    await styleStore.select(AppThemeStyle.classic);
    final store = _CountingReaderStore();
    await _mountReader(
      tester,
      styleStore,
      readerStore: store,
      chapters: _chapters(10),
      startIndex: 4,
    );
    store.entry = {
      ...store.entry!,
      'chapterId': 'c9',
      'episode': 8,
      'time': 900,
    };
    final rect = tester.getRect(
      find.byKey(const ValueKey('reader-page-surface')),
    );
    await tester.tapAt(rect.centerRight - const Offset(25, 0));
    await pumpReaderAndSettle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(store.entry?['chapterId'], 'c5');
    expect(store.entry?['textOffset'], greaterThan(0));
  });

  group('阅读菜单进度条两侧上一章/下一章按钮', () {
    testWidgets('经典模式默认页码进度条两侧有上一章/下一章，首章末章禁用且走现有阅读位置逻辑', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();
      final loads = <String>[];

      await _mountReader(
        tester,
        styleStore,
        readerStore: readerStore,
        loads: loads,
      );
      await _toggleMenu(tester);

      final prevFinder = find.byKey(
        const ValueKey('reader-classic-previous-chapter'),
      );
      final nextFinder = find.byKey(
        const ValueKey('reader-classic-next-chapter'),
      );
      expect(prevFinder, findsOneWidget);
      expect(nextFinder, findsOneWidget);
      expect(tester.widget<IconButton>(prevFinder).tooltip, '上一章');
      expect(tester.widget<IconButton>(nextFinder).tooltip, '下一章');
      expect(
        find.descendant(
          of: prevFinder,
          matching: find.byIcon(LucideIcons.chevron_first),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: nextFinder,
          matching: find.byIcon(LucideIcons.chevron_last),
        ),
        findsOneWidget,
      );

      // 第一章：上一章禁用，下一章可用。
      expect(tester.widget<IconButton>(prevFinder).onPressed, isNull);
      expect(tester.widget<IconButton>(nextFinder).onPressed, isNotNull);

      // 点下一章进入第二章章首并写入阅读位置。
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        1,
      );
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex,
        0,
      );
      expect(readerStore.entry?['chapterId'], 'c2');
      expect(tester.widget<IconButton>(prevFinder).onPressed, isNotNull);
      expect(tester.widget<IconButton>(nextFinder).onPressed, isNotNull);

      // 再点下一章进入最后一章：下一章禁用，上一章可用。
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        2,
      );
      expect(readerStore.entry?['chapterId'], 'c3');
      expect(tester.widget<IconButton>(prevFinder).onPressed, isNotNull);
      expect(tester.widget<IconButton>(nextFinder).onPressed, isNull);

      // 点上一章回到第二章章首并更新阅读位置。
      await tester.tap(prevFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        1,
      );
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex,
        0,
      );
      expect(readerStore.entry?['chapterId'], 'c2');
      expect(loads, containsAllInOrder(['c1', 'c2', 'c3']));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('经典模式选章进度条两侧也有上一章/下一章，且预览气泡展开时点击不崩', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();

      await _mountReader(
        tester,
        styleStore,
        readerStore: readerStore,
        rawPreferences: {
          ReaderMenuSettings.preferenceKey: jsonEncode({
            'progressBarBehavior': 'chapter',
          }),
        },
      );
      await _toggleMenu(tester);

      final prevFinder = find.byKey(
        const ValueKey('reader-classic-previous-chapter'),
      );
      final nextFinder = find.byKey(
        const ValueKey('reader-classic-next-chapter'),
      );
      final seekFinder = find.byKey(const ValueKey('reader-chapter-seek'));
      expect(prevFinder, findsOneWidget);
      expect(nextFinder, findsOneWidget);
      expect(seekFinder, findsOneWidget);
      expect(tester.widget<IconButton>(prevFinder).onPressed, isNull);
      expect(tester.widget<IconButton>(nextFinder).onPressed, isNotNull);

      // 按住选章滑块拉出预览气泡后，直接点下一章按钮应安全收起气泡并切章不报错。
      final seekRect = tester.getRect(seekFinder);
      final hold = await tester.startGesture(
        seekRect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await hold.moveTo(seekRect.center);
      await tester.pump();
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      await hold.up();
      await pumpReaderAndSettle(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        1,
      );
      expect(readerStore.entry?['chapterId'], 'c2');

      // 再点下一章到末章禁用，再点上一章回到第二章。
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      expect(tester.widget<IconButton>(nextFinder).onPressed, isNull);
      expect(tester.widget<IconButton>(prevFinder).onPressed, isNotNull);
      await tester.tap(prevFinder);
      await pumpReaderAndSettle(tester);
      expect(readerStore.entry?['chapterId'], 'c2');

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('非经典（档案）模式进度条两侧有上一章/下一章，首章末章禁用且走现有阅读位置逻辑', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.archive);
      final readerStore = _CountingReaderStore();

      await _mountReader(tester, styleStore, readerStore: readerStore);
      await _toggleMenu(tester);

      final prevFinder = find.byKey(const ValueKey('reader-previous-chapter'));
      final nextFinder = find.byKey(const ValueKey('reader-next-chapter'));
      expect(prevFinder, findsOneWidget);
      expect(nextFinder, findsOneWidget);

      // 第一章：上一章禁用，下一章可用。
      expect(tester.widget<GlassIconButton>(prevFinder).onPressed, isNull);
      expect(tester.widget<GlassIconButton>(nextFinder).onPressed, isNotNull);

      // 点下一章进入第二章。
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderControls>(find.byType(ReaderControls)).chapterIndex,
        1,
      );
      expect(readerStore.entry?['chapterId'], 'c2');
      expect(tester.widget<GlassIconButton>(prevFinder).onPressed, isNotNull);
      expect(tester.widget<GlassIconButton>(nextFinder).onPressed, isNotNull);

      // 再点下一章进入最后一章：下一章禁用。
      await tester.tap(nextFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderControls>(find.byType(ReaderControls)).chapterIndex,
        2,
      );
      expect(readerStore.entry?['chapterId'], 'c3');
      expect(tester.widget<GlassIconButton>(prevFinder).onPressed, isNotNull);
      expect(tester.widget<GlassIconButton>(nextFinder).onPressed, isNull);

      // 点上一章回到第二章。
      await tester.tap(prevFinder);
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderControls>(find.byType(ReaderControls)).chapterIndex,
        1,
      );
      expect(readerStore.entry?['chapterId'], 'c2');

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('单章书籍在经典与非经典模式下上一章/下一章均禁用', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);

      await _mountReader(tester, styleStore, chapters: _chapters(1));
      await _toggleMenu(tester);

      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('reader-classic-previous-chapter')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('reader-classic-next-chapter')),
            )
            .onPressed,
        isNull,
      );

      await styleStore.select(AppThemeStyle.archive);
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<GlassIconButton>(
              find.byKey(const ValueKey('reader-previous-chapter')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<GlassIconButton>(
              find.byKey(const ValueKey('reader-next-chapter')),
            )
            .onPressed,
        isNull,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('极简与书斋风格同样展示进度条两侧上一章/下一章按钮，窄屏大字号不溢出', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.minimal);

      await _mountReader(
        tester,
        styleStore,
        size: const Size(320, 640),
        textScaler: const TextScaler.linear(2.0),
      );
      await _toggleMenu(tester);

      for (final style in [AppThemeStyle.minimal, AppThemeStyle.study]) {
        await styleStore.select(style);
        await pumpReaderAndSettle(tester);
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('reader-classic-previous-chapter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-classic-next-chapter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-page-progress-slider')),
          findsOneWidget,
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('进度条拖动正文同步跳转', () {
    testWidgets('单页章节禁用经典页码进度条并展示 1/1', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);

      await _mountReader(
        tester,
        styleStore,
        chapterLoader: (chapter) async => '${chapter.title} 短章。',
      );
      await _toggleMenu(tester);

      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('reader-page-progress-slider')),
      );
      expect(slider.onChangeStart, isNull);
      expect(slider.onChanged, isNull);
      expect(slider.onChangeEnd, isNull);
      expect(find.text('1/1'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('经典模式分页下拖动与点按页码进度条：页码与正文同步跳转、松手写盘、关菜单后翻页续接、切风格不卡住预览', (
      tester,
    ) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();

      await _mountReader(tester, styleStore, readerStore: readerStore);
      await _toggleMenu(tester);

      final pagerFinder = find.byType(ReaderPagedView);
      final pagerState = tester.state<ReaderPagedViewState>(pagerFinder);
      final pageCount = tester
          .widget<ReaderPagedView>(pagerFinder)
          .layout
          .pages
          .length;
      expect(pageCount, greaterThan(2));
      expect(pagerState.currentPage, 0);

      final sliderFinder = find.byKey(
        const ValueKey('reader-page-progress-slider'),
      );
      final rect = tester.getRect(sliderFinder);
      final writesBefore = readerStore.progressWrites;

      // 拖动进度条到右侧末页附近。
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.centerRight - const Offset(12, 0));
      await tester.pump();

      final midPage = tester.widget<ReaderPagedView>(pagerFinder).pageIndex;
      expect(midPage, greaterThan(0));
      // 关键断言：PageView 实际展示页必须同步跳转，而不是只改了页码标签！
      expect(pagerState.currentPage, midPage);
      expect(find.text('${midPage + 1}/$pageCount'), findsOneWidget);
      // 拖动过程中不反复写盘。
      expect(readerStore.progressWrites, writesBefore);

      // 松手提交后写入阅读进度。
      await gesture.up();
      await pumpReaderAndSettle(tester);
      expect(pagerState.currentPage, midPage);
      expect(readerStore.progressWrites, greaterThan(writesBefore));
      expect((readerStore.entry?['progress'] as num?) ?? 0, greaterThan(0));

      // 关菜单后点左侧上一页热区，应从 midPage 退一页而非弹回第 0 页。
      await _toggleMenu(tester);
      final surface = tester.getRect(
        find.byKey(const ValueKey('reader-page-surface')),
      );
      await tester.tapAt(Offset(surface.left + 28, surface.center.dy));
      await pumpReaderAndSettle(tester);
      expect(
        tester.widget<ReaderPagedView>(pagerFinder).pageIndex,
        midPage - 1,
      );
      expect(pagerState.currentPage, midPage - 1);

      // 重新打开菜单，直接点按进度条轨道（非拖动）应立即跳页并写盘。
      await _toggleMenu(tester);
      final writesBeforeTap = readerStore.progressWrites;
      final tapSliderRect = tester.getRect(sliderFinder);
      await tester.tapAt(tapSliderRect.centerLeft + const Offset(12, 0));
      await pumpReaderAndSettle(tester);
      expect(tester.widget<ReaderPagedView>(pagerFinder).pageIndex, 0);
      expect(pagerState.currentPage, 0);
      expect(readerStore.progressWrites, greaterThan(writesBeforeTap));

      // 拖动中切换风格：不抛异常，持久化已跳页且不泄漏预览状态把档案坞藏死。
      final writesBeforeSwitch = readerStore.progressWrites;
      final dragSwitch = await tester.startGesture(
        tapSliderRect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await dragSwitch.moveTo(tapSliderRect.centerRight - const Offset(12, 0));
      await tester.pump();
      final switchedPage = tester
          .widget<ReaderPagedView>(pagerFinder)
          .pageIndex;
      expect(switchedPage, greaterThan(0));
      await styleStore.select(AppThemeStyle.archive);
      await pumpReaderAndSettle(tester);
      await dragSwitch.up();
      await pumpReaderAndSettle(tester);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('reader-liquid-dock')).hitTestable(),
        findsOneWidget,
      );
      expect(pagerState.currentPage, switchedPage);
      expect(readerStore.progressWrites, greaterThan(writesBeforeSwitch));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('拖动页码进度条中途切章：松手不把上一章页码写回新章', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();

      await _mountReader(tester, styleStore, readerStore: readerStore);
      await _toggleMenu(tester);

      final pagerFinder = find.byType(ReaderPagedView);
      final rect = tester.getRect(
        find.byKey(const ValueKey('reader-page-progress-slider')),
      );
      final drag = await tester.startGesture(
        rect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await drag.moveTo(rect.centerRight - const Offset(12, 0));
      await tester.pump();
      expect(
        tester.widget<ReaderPagedView>(pagerFinder).pageIndex,
        greaterThan(0),
      );

      // 拖动尚未松手时切到下一章，随后松手。
      await tester.tap(
        find.byKey(const ValueKey('reader-classic-next-chapter')),
      );
      await pumpReaderAndSettle(tester);
      await drag.up();
      await pumpReaderAndSettle(tester);

      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        1,
      );
      expect(tester.widget<ReaderPagedView>(pagerFinder).pageIndex, 0);
      expect(tester.state<ReaderPagedViewState>(pagerFinder).currentPage, 0);
      expect(readerStore.entry?['chapterId'], 'c2');
      expect((readerStore.entry?['textOffset'] as num?) ?? 0, 0);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('经典模式单章横向滚动下拖动页码进度条：拖动中实时跳转且松手才写盘', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();

      await _mountReader(
        tester,
        styleStore,
        readerStore: readerStore,
        readerPreferences: const ReaderPreferences(
          pageMode: ReaderPageMode.scroll,
          scrollChapterMode: ReaderScrollChapterMode.replace,
        ),
      );
      await _toggleMenu(tester);

      final listFinder = find.byKey(const ValueKey('reader-paragraph-list'));
      final controller = tester.widget<ListView>(listFinder).controller!;
      expect(controller.offset, 0);

      final sliderFinder = find.byKey(
        const ValueKey('reader-page-progress-slider'),
      );
      final rect = tester.getRect(sliderFinder);
      final writesBefore = readerStore.progressWrites;
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.centerRight - const Offset(12, 0));
      await tester.pump();
      expect(controller.offset, greaterThan(0));
      expect(readerStore.progressWrites, writesBefore);

      await gesture.up();
      await pumpReaderAndSettle(tester);

      expect(controller.offset, greaterThan(0));
      expect(readerStore.progressWrites, greaterThan(writesBefore));
      expect((readerStore.entry?['position'] as num?) ?? 0, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('经典模式拼接滚动下拖动页码进度条：拖动中实时跳转且停在本章', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);
      final readerStore = _CountingReaderStore();

      await _mountReader(
        tester,
        styleStore,
        readerStore: readerStore,
        readerPreferences: const ReaderPreferences(
          pageMode: ReaderPageMode.scroll,
          scrollChapterMode: ReaderScrollChapterMode.joined,
        ),
      );
      await _toggleMenu(tester);

      final joinedListFinder = find.byKey(
        const ValueKey('reader-joined-paragraph-list'),
      );
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: joinedListFinder,
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.pixels, 0);

      final sliderFinder = find.byKey(
        const ValueKey('reader-page-progress-slider'),
      );
      final rect = tester.getRect(sliderFinder);
      final writesBefore = readerStore.progressWrites;
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.centerRight - const Offset(12, 0));
      await tester.pump();
      expect(scrollable.position.pixels, greaterThan(0));
      expect(readerStore.progressWrites, writesBefore);

      await gesture.up();
      await pumpReaderAndSettle(tester);

      expect(scrollable.position.pixels, greaterThan(0));
      expect(readerStore.progressWrites, greaterThan(writesBefore));
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        0,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('经典与非经典模式竖排滚动下拖动进度条：正文视口正向跳转不被负偏移钳回 0', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.classic);

      await _mountReader(
        tester,
        styleStore,
        readerPreferences: const ReaderPreferences(
          pageMode: ReaderPageMode.scroll,
          textLayoutMode: ReaderTextLayoutMode.vertical,
          scrollChapterMode: ReaderScrollChapterMode.replace,
        ),
      );
      await _toggleMenu(tester);

      final listFinder = find.byKey(const ValueKey('reader-paragraph-list'));
      final controller = tester.widget<ListView>(listFinder).controller!;
      expect(controller.offset, 0);

      // 经典模式拖动页码进度条。
      final classicSlider = tester.getRect(
        find.byKey(const ValueKey('reader-page-progress-slider')),
      );
      final classicGesture = await tester.startGesture(
        classicSlider.centerLeft + const Offset(12, 0),
      );
      await tester.pump();
      await classicGesture.moveTo(
        classicSlider.centerRight - const Offset(12, 0),
      );
      await tester.pump();
      expect(controller.offset, greaterThan(0));
      await classicGesture.up();
      await pumpReaderAndSettle(tester);
      expect(controller.offset, greaterThan(0));

      // 切到非经典模式并拖回起点再拖到末尾，确认非经典进度条同样有效。
      await styleStore.select(AppThemeStyle.archive);
      await pumpReaderAndSettle(tester);
      final archiveSlider = tester.getRect(
        find.byKey(const ValueKey('reader-chrome-progress-slider')),
      );
      final toStart = await tester.startGesture(
        archiveSlider.centerRight - const Offset(10, 0),
      );
      await tester.pump();
      await toStart.moveTo(archiveSlider.centerLeft + const Offset(10, 0));
      await tester.pump();
      await toStart.up();
      await pumpReaderAndSettle(tester);
      expect(controller.offset, lessThan(40));

      final toEnd = await tester.startGesture(
        archiveSlider.centerLeft + const Offset(10, 0),
      );
      await tester.pump();
      await toEnd.moveTo(archiveSlider.centerRight - const Offset(10, 0));
      await tester.pump();
      await tester.pump();
      expect(controller.offset, greaterThan(0));
      await toEnd.up();
      await pumpReaderAndSettle(tester);
      expect(controller.offset, greaterThan(0));

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('非经典模式分页下拖动进度条：拖动中实时跳转、松手写盘、关菜单后翻页续接', (tester) async {
      final styleStore = AppThemeStyleStore();
      addTearDown(styleStore.dispose);
      await styleStore.select(AppThemeStyle.archive);
      final readerStore = _CountingReaderStore();

      await _mountReader(tester, styleStore, readerStore: readerStore);
      await _toggleMenu(tester);

      final pagerFinder = find.byType(ReaderPagedView);
      final pagerState = tester.state<ReaderPagedViewState>(pagerFinder);
      expect(pagerState.currentPage, 0);

      final rect = tester.getRect(
        find.byKey(const ValueKey('reader-chrome-progress-slider')),
      );
      final writesBefore = readerStore.progressWrites;
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(10, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.centerRight - const Offset(10, 0));
      await tester.pump();
      await tester.pump();

      final midPage = tester.widget<ReaderPagedView>(pagerFinder).pageIndex;
      expect(midPage, greaterThan(0));
      expect(pagerState.currentPage, midPage);
      expect(readerStore.progressWrites, writesBefore);

      await gesture.up();
      await pumpReaderAndSettle(tester);

      final landed = tester.widget<ReaderPagedView>(pagerFinder).pageIndex;
      expect(landed, greaterThan(0));
      expect(pagerState.currentPage, landed);
      expect(readerStore.progressWrites, greaterThan(writesBefore));

      // 关菜单后向后翻一页，确认从 landed 续接而非回到第 0 页。
      await _toggleMenu(tester);
      final surface = tester.getRect(
        find.byKey(const ValueKey('reader-page-surface')),
      );
      await tester.tapAt(Offset(surface.left + 28, surface.center.dy));
      await pumpReaderAndSettle(tester);
      expect(tester.widget<ReaderPagedView>(pagerFinder).pageIndex, landed - 1);
      expect(pagerState.currentPage, landed - 1);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
