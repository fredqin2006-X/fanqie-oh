import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/ai_reading/ai_settings.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/playlet_share.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/reader/reader_chapter_progress.dart';
import 'package:fqapp/widgets/reader/reader_chrome.dart';
import 'package:fqapp/widgets/reader/reader_classic_chrome.dart';
import 'package:fqapp/widgets/reader/reader_classic_more_sheet.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_floating_rail.dart';
import 'package:fqapp/widgets/reader/reader_listen_button.dart';
import 'package:fqapp/widgets/reader/reader_bubble.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/widgets/reader/reader_toast.dart';
import 'package:fqapp/widgets/reader/reader_video_button.dart';

import 'support/app_ui_host.dart';
import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';
import 'support/series_detail_fixtures.dart' show gappedVideoDirectory;

/// Classic reader chrome (PR #292 task C) against the one live ReaderPage.
///
/// Classic scrubbing previews in a transient overlay and commits on release.
/// Archive chapter-local progress and source anchors survive style switches.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const ttsChannel = MethodChannel('fqapp/system_tts');
  const ttsEvents = MethodChannel('fqapp/system_tts_events');
  const playerChannel = MethodChannel('fqapp/native_player');
  final apiPaths = <String>[];
  var playableVideo = false;
  late List<MethodCall> nativeCalls;
  late Directory hiveDirectory;

  setUpAll(() {
    // `ApiClient.instance` must be built inside the mocked HTTP zone: its
    // rust-fallback transport captures the ambient `http.Client` when built.
    http.runWithClient(
      () => ApiClient.instance,
      () => MockClient((request) {
        apiPaths.add(request.url.path);
        return _apiHandler(request, playableVideo: playableVideo);
      }),
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    resetAppUiTestDiagnostics();
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    AudioPreferences.instance.resetForTest();
    ListeningSession.instance.clear();
    apiPaths.clear();
    playableVideo = false;
    nativeCalls = [];
    messenger.setMockMethodCallHandler(ttsEvents, (_) async => null);
    messenger.setMockMethodCallHandler(playerChannel, (_) async => null);
    messenger.setMockMethodCallHandler(ttsChannel, (call) async {
      nativeCalls.add(call);
      return call.method == 'initialize' ? 4000 : null;
    });
    // The shelf entry needs a real (isolated) box; every test gets its own.
    hiveDirectory = await Directory.systemTemp.createTemp('fqapp-classic-');
    Hive.init(hiveDirectory.path);
    await ShelfStore.instance.init();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(ttsChannel, null);
    messenger.setMockMethodCallHandler(ttsEvents, null);
    messenger.setMockMethodCallHandler(playerChannel, null);
    ListeningSession.instance.clear();
    debugDefaultTargetPlatformOverride = null;
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await hiveDirectory.delete(recursive: true);
    } catch (_) {
      // Temp dir cleanup is best effort.
    }
  });

  test('侧栏旧默认迁移隐藏且保留工具配置，显式启用可持久化', () async {
    SharedPreferences.setMockInitialValues({
      ReaderMenuSettings.preferenceKey: jsonEncode({
        'showBrightnessView': true,
        'readFloatingToolOrder': ['replace', 'search', 'brightness'],
        'readFloatingToolDisabled': ['theme'],
        'readFloatingGlobalColorStyle.v1': 'rainbow',
        'readBottomToolbarOrder': [
          'more',
          'catalog',
          'interface',
          'read_aloud',
        ],
      }),
    });
    final legacy = await ReaderMenuSettings.load();
    expect(legacy.floatingRailVisible, isFalse);
    expect(legacy.floatingOrder.first, ReaderFloatingTool.replace);
    expect(legacy.floatingTools, isNot(contains(ReaderFloatingTool.theme)));
    expect(legacy.text('readFloatingGlobalColorStyle.v1'), 'rainbow');
    expect(legacy.bottomTools.first, ReaderBottomTool.more);
    await legacy.update({
      'showBrightnessView': true,
      'readFloatingRailOptIn.v2': true,
    }).save();
    final enabled = await ReaderMenuSettings.load();
    expect(enabled.floatingRailVisible, isTrue);
    expect(enabled.floatingOrder, legacy.floatingOrder);
    expect(enabled.bottomTools, legacy.bottomTools);
  });

  for (final style in AppThemeStyle.values) {
    testWidgets('$style 默认完整八工具四列两行且正文无侧栏', (tester) async {
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(style);
      await _mountReader(tester, store);
      final viewport = tester.getRect(
        find.byKey(const ValueKey('reader-page-surface')),
      );
      await _openControls(tester);
      const first = [
        'reader-full-search-entry',
        'reader-classic-auto-entry',
        'reader-replace-entry',
        'reader-ai',
      ];
      final second = [
        'reader-catalogue-entry',
        style != AppThemeStyle.archive
            ? 'reader-classic-listen-entry'
            : 'reader-dock-listen-entry',
        'reader-settings',
        'reader-more-settings-entry',
      ];
      final rows = [first, second];
      for (final row in rows) {
        final cells = [
          for (final key in row) tester.getRect(find.byKey(ValueKey(key))),
        ];
        for (var column = 0; column < cells.length; column++) {
          expect(cells[column].top, closeTo(cells.first.top, .1));
          expect(cells[column].width, closeTo(cells.first.width, .1));
          expect(
            cells[column].left,
            closeTo(cells.first.left + cells.first.width * column, .1),
          );
          expect(
            find.byKey(ValueKey(row[column])).hitTestable(),
            findsOneWidget,
          );
        }
      }
      expect(
        tester.getRect(find.byKey(ValueKey(second.first))).top,
        greaterThan(tester.getRect(find.byKey(ValueKey(first.first))).top),
      );
      expect(find.byType(ReaderFloatingRail), findsNothing);
      expect(
        tester.getRect(find.byKey(const ValueKey('reader-page-surface'))),
        viewport,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final size in [const Size(390, 844), const Size(844, 390)]) {
    testWidgets('$size 显式侧栏保留完整按钮，空间不足自动隐藏', (tester) async {
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      await _mountReader(
        tester,
        store,
        size: size,
        preferences: {
          ReaderMenuSettings.preferenceKey: jsonEncode({
            'showBrightnessView': true,
            'readFloatingRailOptIn.v2': true,
            'readFloatingToolOptIn': [
              'read_aloud',
              'auto_scroll',
              'page_anim',
              'chinese',
            ],
          }),
        },
      );
      await _openControls(tester);
      final railFinder = find.byKey(const ValueKey('reader-floating-rail'));
      if (size.height < 400) {
        expect(tester.getSize(find.byType(ReaderFloatingRail)).height, 0);
        expect(railFinder, findsNothing);
        expect(
          find.byKey(const ValueKey('reader-floating-side')),
          findsNothing,
        );
        for (final key in [
          'reader-full-search-entry',
          'reader-classic-auto-entry',
          'reader-replace-entry',
          'reader-ai',
          'reader-catalogue-entry',
          'reader-classic-listen-entry',
          'reader-settings',
          'reader-more-settings-entry',
        ]) {
          expect(find.byKey(ValueKey(key)).hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      expect(railFinder, findsOneWidget);
      final rail = tester.getRect(railFinder);
      final panel = tester.getRect(
        find.byKey(const ValueKey('reader-classic-controls-panel')),
      );
      expect(rail.width, 48);
      expect(rail.height % 48, 0);
      expect(rail.top, greaterThanOrEqualTo(76));
      expect(rail.bottom, lessThanOrEqualTo(panel.top - 8));
      expect(rail.right, lessThanOrEqualTo(size.width - 8));
      for (final key in [
        for (final tool in ReaderFloatingTool.values)
          'reader-floating-${tool.key}',
        'reader-floating-side',
      ]) {
        final entry = find.byKey(ValueKey(key));
        await tester.ensureVisible(entry);
        await pumpReaderAndSettle(tester);
        final target = tester.getRect(entry);
        final icon = tester.getRect(
          find.descendant(of: entry, matching: find.byType(Icon)),
        );
        expect(entry.hitTestable(), findsOneWidget);
        expect(target.size, const Size.square(48));
        expect(icon.left, greaterThanOrEqualTo(rail.left));
        expect(icon.right, lessThanOrEqualTo(rail.right));
        expect(icon.top, greaterThanOrEqualTo(rail.top));
        expect(icon.bottom, lessThanOrEqualTo(rail.bottom));
      }
      final side = find.byKey(const ValueKey('reader-floating-side'));
      await tester.tap(side);
      await pumpReaderAndSettle(tester);
      expect(tester.getRect(railFinder).left, 8);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (platform, style, modifier) in [
    (
      TargetPlatform.windows,
      AppThemeStyle.archive,
      LogicalKeyboardKey.controlLeft,
    ),
    (TargetPlatform.macOS, AppThemeStyle.classic, LogicalKeyboardKey.metaLeft),
  ]) {
    testWidgets(
      '章内查找快捷键在 ${platform.name} 聚焦、取消和跳转',
      (tester) async {
        final theme = AppThemeStyleStore();
        addTearDown(theme.dispose);
        await theme.select(style);
        final history = MemoryReaderStore();
        await _mountReader(
          tester,
          theme,
          size: const Size(960, 600),
          readerStore: history,
          preferences: const {'reader_scroll_chapter_mode': 'replace'},
          disableAnimations: true,
        );
        final field = find.byKey(const ValueKey('reader-find-field'));
        final editor = find.descendant(
          of: field,
          matching: find.byType(EditableText),
        );
        final before = history.entry?['textOffset'];

        Future<void> shortcut() async {
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
          await tester.sendKeyUpEvent(modifier);
          await pumpReaderAndSettle(tester);
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await pumpReaderAndSettle(tester);
        expect(field, findsNothing);

        await shortcut();
        expect(field, findsOneWidget);
        expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
        await shortcut();
        expect(field, findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await pumpReaderAndSettle(tester);
        expect(field, findsNothing);
        expect(history.entry?['textOffset'], before);

        await shortcut();
        expect(field, findsOneWidget);
        await tester.enterText(field, '第 29 段');
        await tester.pump(const Duration(milliseconds: 200));
        await pumpReaderAndSettle(tester);
        await tester.tap(find.byKey(const ValueKey('reader-find-result-0')));
        await pumpReaderAndSettle(tester);
        expect(field, findsNothing);
        expect(history.entry?['chapterId'], 'c1');
        expect(history.entry?['textOffset'], greaterThan(0));
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('经典紧凑菜单默认本章页码、四格工具与独立快捷区，底部仅留安全区', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.padding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetPadding);
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      await _mountReader(tester, store);
      await _openControls(tester);

      // 顶部显示入架状态，标题和章号不再常驻。
      expect(
        find.byKey(const ValueKey('reader-classic-toolbar')),
        findsOneWidget,
      );
      expect(_isSolidTopBar(tester), isTrue);
      for (final key in [
        'reader-back-entry',
        'reader-cache',
        'reader-shelf-button',
        'reader-share',
        'reader-classic-more',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget);
      }
      expect(find.text('加入书架'), findsOneWidget);
      for (final key in [
        'reader-header-book-title',
        'reader-classic-chapter-label',
        'reader-classic-chapter-progress',
        'reader-classic-seek-title',
        'reader-classic-seek-position',
        'reader-classic-seek-preview',
        'reader-find-entry',
        'reader-bookmarks-entry',
        'reader-operations-entry',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
      }
      expect(
        find.byKey(const ValueKey('reader-classic-controls')),
        findsOneWidget,
      );
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('本章'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-chapter-seek')), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-classic-chapter-seek-semantics')),
        findsNothing,
      );
      final pager = tester.widget<ReaderPagedView>(
        find.byType(ReaderPagedView),
      );
      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.value, pager.pageIndex.toDouble());
      expect(slider.max, (pager.layout.pages.length - 1).toDouble());
      expect(slider.divisions, pager.layout.pages.length - 1);
      expect(slider.onChanged, isNotNull);
      expect(
        find.text('${pager.pageIndex + 1}/${pager.layout.pages.length}'),
        findsOneWidget,
      );
      expect(find.text('本章进度'), findsNothing);
      expect(find.text('上一章'), findsNothing);
      expect(find.text('下一章'), findsNothing);
      for (final (key, icon, label) in [
        ('reader-classic-previous-chapter', LucideIcons.chevron_first, '上一章'),
        ('reader-classic-next-chapter', LucideIcons.chevron_last, '下一章'),
      ]) {
        final entry = find.byKey(ValueKey(key));
        expect(entry, findsOneWidget, reason: key);
        expect(tester.widget<IconButton>(entry).tooltip, label);
        expect(
          find.descendant(of: entry, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }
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
        isNotNull,
      );
      _expectClassicActionGrid(tester);
      for (final key in [
        'reader-full-search-entry',
        'reader-classic-auto-entry',
        'reader-replace-entry',
        'reader-ai',
        'reader-catalogue-entry',
        'reader-classic-listen-entry',
        'reader-settings',
        'reader-more-settings-entry',
      ]) {
        expect(_actionEnabled(tester, key), isTrue);
      }
      for (final key in [
        'reader-page-turning-entry',
        'reader-content-entry',
        'reader-floating-entry',
        'reader-characters-entry',
        'reader-auto-turn-entry',
        'reader-ai-settings-entry',
        'reader-classic-action-row-secondary',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
      }
      final panel = find.byKey(const ValueKey('reader-classic-controls-panel'));
      final actions = find.byKey(const ValueKey('reader-classic-actions'));
      expect(
        tester.getBottomLeft(panel).dy - tester.getBottomLeft(actions).dy,
        24,
      );
      expect(tester.getSize(panel).height, lessThan(250));
      expect(
        tester
            .getSize(find.byKey(const ValueKey('reader-classic-action-row')))
            .height,
        lessThanOrEqualTo(60),
      );
      for (final (key, icon) in [
        ('reader-replace-entry', LucideIcons.replace),
        ('reader-settings', LucideIcons.a_large_small),
        ('reader-ai', LucideIcons.sparkles),
      ]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byIcon(icon),
          ),
          findsOneWidget,
        );
      }
      expect(
        find.byKey(const ValueKey('reader-classic-playback-layer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('reader-classic-speed-layer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('reader-classic-action-row')),
        findsOneWidget,
      );
      expect(find.text('目录'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('AI 校对'), findsOneWidget);
      expect(find.text('夜间'), findsNothing);
      expect(find.text('查找'), findsNothing);

      expect(find.byKey(const ValueKey('reader-listen-entry')), findsOneWidget);
      // 经典分支不画玻璃坞与边缘模糊。
      expect(find.byKey(const ValueKey('reader-liquid-dock')), findsNothing);
      expect(find.byType(ReaderEdgeBlur), findsNothing);
      expect(find.byType(ReaderControls), findsNothing);
      // 生产 scope 全程在场，本次没有任何主题回退读取。
      expect(AppUiScope.debugFallbackReads, 0);

      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('经典磨砂底板在各阅读预设下沿用表面色和前景色', (tester) async {
    for (final preset in ReaderThemePreset.values) {
      await tester.pumpWidget(
        _chromeHarness(const Size(390, 844), [], preset: preset),
      );
      await pumpReaderAndSettle(tester);
      final panel = find.byKey(const ValueKey('reader-classic-controls-panel'));
      final color = tester.widget<Material>(panel).color!;
      expect(color.a, inExclusiveRange(0, 1));
      expect(color.withValues(alpha: 1), preset.panelColor);
      expect(
        find.ancestor(of: panel, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      final clip = tester.widget<ClipRRect>(
        find.ancestor(of: panel, matching: find.byType(ClipRRect)).first,
      );
      expect(
        clip.borderRadius,
        const BorderRadius.vertical(top: Radius.circular(16)),
      );
      final scheme = Theme.of(
        tester.element(find.byKey(const ValueKey('reader-ai'))),
      ).colorScheme;
      expect(scheme.onSurface, preset.textColor);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典更多底部面板显示书籍信息和五个动作，关闭后保留控件', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
    await pumpReaderAndSettle(tester);
    final sheet = find.byKey(const ValueKey('reader-classic-more-sheet'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('经典外壳测试')),
      findsOneWidget,
    );
    for (final entry in const {
      'classic-reader-details': '书籍详情',
      'classic-reader-add-bookmark': '添加书签',
      'classic-reader-bookmarks': '书签管理',
      'classic-reader-full-search': '全文搜索',
      'classic-reader-refresh-chapter': '刷新本章',
    }.entries) {
      final button = find.byKey(ValueKey(entry.key));
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.widget<TextButton>(button).onPressed, isNotNull);
      expect(
        find.descendant(of: sheet, matching: find.text(entry.value)),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(of: sheet, matching: find.byType(TextButton)),
      findsNWidgets(5),
    );
    for (final label in ['评分', '加入书架', '缓存', '本章评论']) {
      expect(
        find.descendant(of: sheet, matching: find.text(label)),
        findsNothing,
      );
    }
    expect(tester.getRect(sheet).bottom, greaterThan(700));
    await tester.tapAt(const Offset(24, 160));
    await pumpReaderAndSettle(tester);
    expect(sheet, findsNothing);
    expect(
      find.byKey(const ValueKey('reader-classic-toolbar')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-classic-controls-panel')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('更多面板保留封面与作者，动作返回值和禁用状态正确', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    String? result;
    var ready = true;
    await tester.pumpWidget(
      AppUiHost(
        store: store,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<String>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ReaderClassicMoreSheet(
                    title: '封面和作者测试',
                    author: '测试作者',
                    cover: '',
                    preset: ReaderThemePreset.light,
                    canBookmark: ready,
                    canSearch: ready,
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    for (final entry in const {
      'classic-reader-details': 'details',
      'classic-reader-add-bookmark': 'bookmark',
      'classic-reader-bookmarks': 'bookmarks',
      'classic-reader-full-search': 'search',
    }.entries) {
      await tester.tap(find.text('open'));
      await pumpReaderAndSettle(tester);
      expect(find.text('封面和作者测试'), findsOneWidget);
      expect(find.text('测试作者'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ReaderClassicMoreSheet),
          matching: find.byType(ClipRRect),
        ),
        findsOneWidget,
        reason: '无封面时仍保留封面占位',
      );
      expect(find.textContaining('评分'), findsNothing);
      await tester.tap(find.byKey(ValueKey(entry.key)));
      await pumpReaderAndSettle(tester);
      expect(result, entry.value);
    }
    ready = false;
    await tester.tap(find.text('open'));
    await pumpReaderAndSettle(tester);
    for (final key in [
      'classic-reader-add-bookmark',
      'classic-reader-full-search',
    ]) {
      expect(
        tester.widget<TextButton>(find.byKey(ValueKey(key))).onPressed,
        isNull,
      );
    }
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('classic-reader-details')),
          )
          .onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典全文搜索选择结果才跨章并高亮精确原文位置', (tester) async {
    const query = '唯一跨章命中';
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    final history = _CountingStore();
    final cache = MemoryChapterCache();
    final loads = <String>[];
    await _mountReader(
      tester,
      store,
      bookId: 'classic-full-search-navigation',
      readerStore: history,
      chapterCache: cache,
      loads: loads,
      preferences: const {'reader_page_mode': 'paged'},
      chapterLoader: (chapter) async => List.generate(
        40,
        (index) => chapter.itemId == 'c3' && index == 27
            ? '山路转弯，$query，故事仍在继续。'
            : '${chapter.itemId} 第 $index 段，山风吹过窗台，书页在阳光下缓缓翻开。',
      ).join('\n\n'),
    );
    await _openControls(tester);
    final initialPager = tester.widget<ReaderPagedView>(
      find.byType(ReaderPagedView),
    );
    final initialLayout = initialPager.layout;
    final initialPage = initialPager.pageIndex;
    final state = tester.state(find.byType(ReaderPage));
    final writesBefore = history.writes;
    final historyBefore = history.entry == null
        ? null
        : Map<String, dynamic>.of(history.entry!);
    final loadsBefore = List<String>.of(loads);

    await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('classic-reader-full-search')));
    await pumpReaderAndSettle(tester);
    final field = find.byKey(const ValueKey('reader-full-search-field'));
    expect(field, findsOneWidget);
    expect(loads, loadsBefore, reason: '仅打开搜索不读取其他章节');
    expect(history.writes, writesBefore);
    expect(history.entry, historyBefore);

    await tester.enterText(field, query);
    await tester.pump(const Duration(milliseconds: 200));
    expect(loads, loadsBefore, reason: '输入防抖期间不启动章节读取');
    expect(history.writes, writesBefore);
    await tester.pump(const Duration(milliseconds: 200));
    await pumpReaderAndSettle(tester);
    // Search also awaits the configuration Future created in the real zone.
    // Finish all four chapters, including the final network pacing slot.
    for (
      var i = 0;
      i < 12 && find.text('全书 4 章 · 1 处匹配').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 300));
    }
    final result = find.byKey(const ValueKey('reader-full-search-result-2-0'));
    expect(result, findsOneWidget);
    expect(loads.toSet(), containsAll(['c1', 'c2', 'c3', 'c4']));
    expect(
      cache.content['classic-full-search-navigation']?.keys,
      containsAll(['c1', 'c2', 'c3', 'c4']),
    );
    final unchanged = tester.widget<ReaderPagedView>(
      find.byType(ReaderPagedView),
    );
    expect(unchanged.layout, same(initialLayout));
    expect(unchanged.pageIndex, initialPage);
    expect(unchanged.selection, isNull);
    expect(tester.state(find.byType(ReaderPage)), same(state));
    expect(history.writes, writesBefore, reason: '搜索缓存不写阅读历史');
    expect(history.entry, historyBefore);
    final cachedLoads = List<String>.of(loads);

    await tester.ensureVisible(result);
    await tester.tap(result);
    await pumpReaderAndSettle(tester);
    expect(field, findsNothing);
    final landed = tester.widget<ReaderPagedView>(find.byType(ReaderPagedView));
    final block = landed.layout.blocks.singleWhere(
      (block) => !block.isTitle && !block.isImage && block.text.contains(query),
    );
    final start = block.start + block.text.indexOf(query);
    final expectedPage = landed.layout.pageForOffset(start);
    expect(expectedPage, greaterThan(0), reason: '结果位于目标章正文深处');
    expect(landed.pageIndex, expectedPage);
    expect(landed.selection?.start, start);
    expect(landed.selection?.end, start + query.length);
    expect(history.entry?['chapterId'], 'c3');
    expect(history.writes, greaterThan(writesBefore));
    expect(loads, cachedLoads, reason: '选择已缓存结果无需重复读正文');
    await _openControls(tester);
    expect(
      tester
          .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
          .chapterIndex,
      2,
    );
    expect(tester.state(find.byType(ReaderPage)), same(state));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典分享把书名和链接交给系统分享桥，并提示无法启动', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    final shares = <({String title, String text})>[];
    SharePlusLite.handler = ({required title, required text}) async {
      shares.add((title: title, text: text));
      return true;
    };
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    expect(shares, [
      (
        title: '经典外壳测试',
        text: '经典外壳测试\nhttps://fanqienovel.com/page/reader-classic-chrome',
      ),
    ]);
    expect(find.text('暂时无法打开系统分享面板'), findsNothing);
    SharePlusLite.handler = ({required title, required text}) async => false;
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    expect(find.text('暂时无法打开系统分享面板'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典短提示为屏幕顶部居中的紧凑灰底白字胶囊', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    SharePlusLite.handler = ({required title, required text}) async => false;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    _expectClassicToast(tester, '暂时无法打开系统分享面板');
    expect(find.byType(SnackBar), findsNothing);
    await _closeControls(tester);
    expect(find.byKey(const ValueKey('reader-toast')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典提示收起菜单时消失', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    SharePlusLite.handler = ({required title, required text}) async => false;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    await _closeControls(tester);
    expect(find.text('暂时无法打开系统分享面板'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典入架提示替换旧提示并使用相同的顶部居中胶囊', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    SharePlusLite.handler = ({required title, required text}) async => false;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    _expectClassicToast(tester, '暂时无法打开系统分享面板');
    await tester.tap(find.byKey(const ValueKey('reader-shelf-button')));
    await _settleShelfWrite(tester, '已加入书架');
    expect(find.text('暂时无法打开系统分享面板'), findsNothing);
    _expectClassicToast(tester, '已加入书架');
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首页边界提示在下次有效翻页开始时立即消失', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    final pager = tester.state<ReaderPagedViewState>(
      find.byType(ReaderPagedView),
    );
    await pager.turnPage(-1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(find.text('已是第一页'), findsOneWidget);
    final turn = pager.turnPage(1);
    await tester.pump();
    expect(find.text('已是第一页'), findsNothing);
    await pumpReaderAndSettle(tester);
    await turn;
    expect(pager.currentPage, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('重复短提示重置自动消失时间且不排队', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    SharePlusLite.handler = ({required title, required text}) async => false;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    await tester.pump(const Duration(milliseconds: 1100));
    _expectClassicToast(tester, '暂时无法打开系统分享面板');
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    await tester.pump(const Duration(milliseconds: 1100));
    _expectClassicToast(tester, '暂时无法打开系统分享面板');
    await tester.pump(const Duration(seconds: 1));
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('reader-toast')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('暂时无法打开系统分享面板'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('顶部胶囊在窄屏与两倍字号下换行且保持居中', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const message = '书签删除失败，请重试';
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: Stack(children: [ReaderToast(message: message)]),
          ),
        ),
      ),
    );
    final toast = tester.getRect(find.byKey(const ValueKey('reader-toast')));
    final text = tester.getRect(find.text(message));
    expect(toast.top, closeTo(568 * .15, .5));
    expect(toast.center.dx, closeTo(160, .5));
    expect(toast.left, greaterThanOrEqualTo(24));
    expect(toast.right, lessThanOrEqualTo(296));
    expect(text.height, greaterThan(40), reason: '两倍字号的长提示需要换行');
    expect(toast.contains(text.topLeft), isTrue);
    expect(toast.contains(text.bottomRight), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in ['弹层', '风格', '窗口尺寸']) {
    testWidgets('经典短提示在$change变化后消失', (tester) async {
      final previous = SharePlusLite.handler;
      addTearDown(() => SharePlusLite.handler = previous);
      SharePlusLite.handler = ({required title, required text}) async => false;
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      await _mountReader(tester, store);
      await _openControls(tester);
      await tester.tap(find.byKey(const ValueKey('reader-share')));
      await pumpReaderAndSettle(tester);
      expect(find.text('暂时无法打开系统分享面板'), findsOneWidget);
      switch (change) {
        case '弹层':
          await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
        case '风格':
          await store.select(AppThemeStyle.archive);
        case '窗口尺寸':
          tester.view.physicalSize = const Size(844, 390);
      }
      await pumpReaderAndSettle(tester);
      expect(find.text('暂时无法打开系统分享面板'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('新书签提示仍在顶部，短提示及菜单收起不影响长驻操作提示', (tester) async {
    final previous = SharePlusLite.handler;
    addTearDown(() => SharePlusLite.handler = previous);
    SharePlusLite.handler = ({required title, required text}) async => false;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    final bookmarks = _Bookmarks();
    await _mountReader(tester, store, bookmarkStore: bookmarks);
    await _openControls(tester);
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(ReaderPage)),
    );
    messenger.showSnackBar(
      SnackBar(
        content: const Text('长驻操作提示'),
        duration: const Duration(days: 1),
        action: SnackBarAction(label: '操作', onPressed: () {}),
      ),
    );
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-share')));
    await pumpReaderAndSettle(tester);
    _expectClassicToast(tester, '暂时无法打开系统分享面板');
    expect(find.text('长驻操作提示'), findsOneWidget);
    await _closeControls(tester);
    expect(find.byKey(const ValueKey('reader-toast')), findsNothing);
    expect(find.text('长驻操作提示'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('reader-page-surface')),
      const Offset(0, 200),
    );
    await pumpReaderAndSettle(tester);
    expect(find.text('已添加书签'), findsOneWidget);
    _expectClassicToast(tester, '已添加书签');
    expect(find.text('长驻操作提示'), findsOneWidget);
    messenger.removeCurrentSnackBar();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('档案主题保持 Wenku8 顶栏与玻璃坞', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await _mountReader(tester, store);
    await _openControls(tester);

    expect(find.byKey(const ValueKey('reader-toolbar')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-liquid-dock')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-controls')), findsOneWidget);
    expect(find.byType(ReaderChapterProgress), findsOneWidget);
    expect(find.byType(ReaderEdgeBlur), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-classic-toolbar')), findsNothing);
    expect(find.byKey(const ValueKey('reader-classic-controls')), findsNothing);
    expect(find.byKey(const ValueKey('reader-chapter-seek')), findsNothing);
    expect(find.byType(ReaderClassicToolbar), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('切换 style 保留 State、正文 pager/layout 与章内原文位置', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final loads = <String>[];
    await _mountReader(tester, store, loads: loads);
    await _openControls(tester);

    // 先在档案主题里把章内进度推到中段，得到一个能证明 offset 的百分比。
    final archiveSlider = find.byKey(
      const ValueKey('reader-chrome-progress-slider'),
    );
    final rect = tester.getRect(archiveSlider);
    final gesture = await tester.startGesture(
      rect.centerLeft + const Offset(10, 0),
    );
    await tester.pump();
    await gesture.moveTo(rect.centerRight - const Offset(10, 0));
    await tester.pump();
    await gesture.up();
    await pumpReaderAndSettle(tester);

    final stateBefore = tester.state(find.byType(ReaderPage));
    final pagerBefore = tester.state(find.byType(ReaderPagedView));
    final layoutBefore = tester
        .widget<ReaderPagedView>(find.byType(ReaderPagedView))
        .layout;
    final progressBefore = _textOf(tester, 'reader-progress');
    final viewportBefore = tester.getSize(
      find.byKey(const ValueKey('reader-page-surface')),
    );
    final loadsBefore = List<String>.of(loads);
    expect(_percentOf(progressBefore), greaterThan(0));

    await store.select(AppThemeStyle.classic);
    await pumpReaderAndSettle(tester);

    // 同一个 ReaderPage State、同一个 pager State、同一份排版；正文位置与
    // 菜单状态都不变，也没有因为换壳重读章节。
    expect(tester.state(find.byType(ReaderPage)), same(stateBefore));
    expect(tester.state(find.byType(ReaderPagedView)), same(pagerBefore));
    expect(
      tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).layout,
      same(layoutBefore),
    );
    expect(loads, loadsBefore);
    expect(_textOf(tester, 'reader-progress'), progressBefore);
    expect(
      tester.getSize(find.byKey(const ValueKey('reader-page-surface'))),
      viewportBefore,
    );
    expect(
      tester
          .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
          .chapterIndex,
      0,
    );
    expect(
      find.byKey(const ValueKey('reader-classic-controls')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('reader-liquid-dock')), findsNothing);

    // 切回档案主题同样不重开页面、不丢位置。
    await store.select(AppThemeStyle.archive);
    await pumpReaderAndSettle(tester);
    expect(tester.state(find.byType(ReaderPage)), same(stateBefore));
    expect(tester.state(find.byType(ReaderPagedView)), same(pagerBefore));
    expect(loads, loadsBefore);
    expect(_textOf(tester, 'reader-progress'), progressBefore);
    expect(find.byKey(const ValueKey('reader-liquid-dock')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-classic-controls')), findsNothing);

    // 收起状态跨主题也保持收起。
    await _closeControls(tester);
    await store.select(AppThemeStyle.classic);
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('reader-classic-controls')), findsNothing);
    expect(find.byKey(const ValueKey('reader-classic-toolbar')), findsNothing);
    expect(tester.state(find.byType(ReaderPage)), same(stateBefore));

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('整书选章气泡只在拖动时显示，松手才跳章和写盘', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      final loads = <String>[];
      final history = _CountingStore();
      await _mountReader(
        tester,
        store,
        loads: loads,
        readerStore: history,
        preferences: const {
          ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
        },
      );
      await _openControls(tester);
      final writesBefore = history.writes;
      final progressBefore = _textOf(tester, 'reader-progress');
      final loadsBefore = List<String>.of(loads);
      final bubble = find.byKey(const ValueKey('reader-classic-seek-preview'));
      expect(bubble, findsNothing);
      final rect = tester.getRect(
        find.byKey(const ValueKey('reader-chapter-seek')),
      );
      final gesture = await tester.startGesture(
        rect.centerLeft + const Offset(10, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.center);
      await tester.pump();
      expect(bubble, findsOneWidget);
      await gesture.moveTo(rect.centerRight - const Offset(6, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.descendant(of: bubble, matching: find.text('100%\n第四章')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        0,
      );
      expect(loads, loadsBefore);
      expect(history.writes, writesBefore, reason: '拖动中不写进度');
      expect(_textOf(tester, 'reader-progress'), progressBefore);
      expect(
        tester
            .getSemantics(
              find.byKey(
                const ValueKey('reader-classic-chapter-seek-semantics'),
              ),
            )
            .value,
        '第 4 章 / 共 4 章',
      );
      await gesture.up();
      await pumpReaderAndSettle(tester);
      expect(bubble, findsNothing);
      expect(loads.where((id) => id == 'c4'), hasLength(1));
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        3,
      );
      expect(history.writes, greaterThan(writesBefore));
      expect(history.entry?['chapterId'], 'c4');
      for (final key in [
        'reader-classic-seek-position',
        'reader-classic-seek-title',
        'reader-classic-chapter-label',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('整书选章的无障碍增减直接跳章，首章禁用上一章', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      final loads = <String>[];
      await _mountReader(
        tester,
        store,
        loads: loads,
        preferences: const {
          ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
        },
      );
      await _openControls(tester);
      for (final (key, icon, label) in [
        ('reader-classic-previous-chapter', LucideIcons.chevron_first, '上一章'),
        ('reader-classic-next-chapter', LucideIcons.chevron_last, '下一章'),
      ]) {
        final entry = find.byKey(ValueKey(key));
        expect(tester.widget<IconButton>(entry).tooltip, label);
        expect(
          find.descendant(of: entry, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }
      final seek = find.byKey(
        const ValueKey('reader-classic-chapter-seek-semantics'),
      );
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('reader-classic-previous-chapter')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester.getSemantics(seek),
        matchesSemantics(
          label: '整书选章',
          value: '第 1 章 / 共 4 章',
          increasedValue: '第 2 章 / 共 4 章',
          decreasedValue: '第 1 章 / 共 4 章',
          isSlider: true,
          hasEnabledState: true,
          isEnabled: true,
          hasIncreaseAction: true,
        ),
      );
      tester.widget<Semantics>(seek).properties.onIncrease!();
      await pumpReaderAndSettle(tester);
      expect(loads.where((id) => id == 'c2'), hasLength(1));
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        1,
      );
      expect(tester.getSemantics(seek).value, '第 2 章 / 共 4 章');
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('reader-classic-previous-chapter')),
            )
            .onPressed,
        isNotNull,
      );
      tester.widget<Semantics>(seek).properties.onDecrease!();
      await pumpReaderAndSettle(tester);
      expect(
        tester
            .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
            .chapterIndex,
        0,
      );
      expect(
        find.byKey(const ValueKey('reader-classic-seek-preview')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('整书选章拖动中切风格：移除气泡且不提交目标章', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    final loads = <String>[];
    await _mountReader(
      tester,
      store,
      loads: loads,
      preferences: const {
        ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
      },
    );
    await _openControls(tester);

    final rect = tester.getRect(
      find.byKey(const ValueKey('reader-chapter-seek')),
    );
    final gesture = await tester.startGesture(
      rect.centerLeft + const Offset(16, 0),
    );
    await tester.pump();
    await gesture.moveTo(rect.centerRight - const Offset(16, 0));
    await tester.pump();

    await store.select(AppThemeStyle.archive);
    await pumpReaderAndSettle(tester);
    await gesture.up();
    await pumpReaderAndSettle(tester);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('reader-toolbar')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-liquid-dock')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-classic-controls')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-classic-seek-preview')),
      findsNothing,
    );
    // 停在同一章：档案坞拿到的章节号仍是 0，也没有加载更远的章节。
    expect(
      tester.widget<ReaderControls>(find.byType(ReaderControls)).chapterIndex,
      0,
    );
    expect(loads.where((id) => id == 'c3' || id == 'c4'), isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典底板随 _chrome 收起，终态隐藏且正文 viewport 不变', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(tester, store);
    await _openControls(tester);

    final panel = find.byKey(const ValueKey('reader-classic-controls-panel'));
    final toolbar = find.byKey(const ValueKey('reader-classic-toolbar'));
    final viewport = find.byKey(const ValueKey('reader-page-surface'));
    final viewportSize = tester.getSize(viewport);
    final panelTop = tester.getTopLeft(panel).dy;
    final panelHeight = tester.getSize(panel).height;
    final toolbarTop = tester.getTopLeft(toolbar).dy;

    // 顶栏已不再放独立的“收起”按钮：点正文中央仍走同一条 _toggleControls。
    await tester.tapAt(
      tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 中间帧：底栏向下位移、顶栏向上位移，底板自身尺寸不变。
    expect(
      tester.getTopLeft(panel).dy,
      greaterThan(panelTop),
      reason: '经典底板必须跟着 _chrome 下滑，不能停在原位',
    );
    expect(tester.getSize(panel).height, panelHeight);
    expect(
      tester.getTopLeft(toolbar).dy,
      lessThan(toolbarTop),
      reason: '顶栏与底板应共用同一条收起动画',
    );
    expect(tester.getSize(viewport), viewportSize);

    await pumpReaderAndSettle(tester);
    expect(panel, findsNothing);
    expect(toolbar, findsNothing);
    expect(tester.getSize(viewport), viewportSize);

    // 再次展开也走同一条动画，最后回到展开时的位置。
    await _openControls(tester);
    expect(tester.getTopLeft(panel).dy, panelTop);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final config in ['减少动态', '墨水屏']) {
    testWidgets('$config 时经典底板直接到终态', (tester) async {
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      await _mountReader(
        tester,
        store,
        preferences: config == '墨水屏'
            ? const {'reader_theme_preset': 'eink'}
            : const {},
        disableAnimations: config == '减少动态',
      );
      await _openControls(tester);

      final panel = find.byKey(const ValueKey('reader-classic-controls-panel'));
      final panelTop = tester.getTopLeft(panel).dy;

      await tester.tapAt(
        tester
            .getRect(find.byKey(const ValueKey('reader-page-surface')))
            .center,
      );
      await tester.pump();
      // 一帧就消失，没有中间位移。
      expect(panel, findsNothing);
      expect(
        find.byKey(const ValueKey('reader-classic-toolbar')),
        findsNothing,
      );

      await _openControls(tester);
      expect(
        find.byKey(const ValueKey('reader-classic-controls')),
        findsOneWidget,
      );
      expect(tester.getTopLeft(panel).dy, panelTop);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('真实入口：缓存/章评/书签/设置/AI/入架', (tester) async {
    const bookId = 'reader-classic-entries';
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    final bookmarks = _Bookmarks();
    await completeReaderIo(
      tester,
      () => AiSettingsStore.instance.setBookOverride(bookId, 'enabled', true),
    );
    addTearDown(
      () => completeReaderIo(
        tester,
        () => AiSettingsStore.instance.clearBookOverride(bookId, 'enabled'),
      ),
    );
    await _mountReader(
      tester,
      store,
      bookId: bookId,
      bookmarkStore: bookmarks,
      ideasLoader: (_) async => _ideas(),
      commentResolver: (_, _, _) async => const BookCommentPage(
        comments: [BookComment(id: 'c1', text: '第一段评论')],
      ),
    );
    await _openControls(tester);
    expect(find.byKey(const ValueKey('reader-ai')), findsOneWidget);

    Future<void> openAction(String key) async {
      await _openControls(tester);
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await pumpReaderAndSettle(tester);
      await tester.tap(finder);
      await pumpReaderAndSettle(tester);
    }

    Future<void> closePanel(String key) async {
      Navigator.of(tester.element(find.byKey(ValueKey(key)))).pop();
      await pumpReaderAndSettle(tester);
    }

    await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
    await pumpReaderAndSettle(tester);
    final refreshEntry = find.byKey(
      const ValueKey('classic-reader-refresh-chapter'),
    );
    expect(refreshEntry, findsOneWidget);
    await tester.tap(refreshEntry);
    await pumpReaderAndSettle(tester);
    expect(find.text('本章已刷新'), findsOneWidget);

    // 缓存：真实缓存面板。
    await openAction('reader-cache');
    expect(find.byKey(const ValueKey('chapter-cache-scroll')), findsOneWidget);
    await closePanel('chapter-cache-scroll');

    // 段评开关：顶栏图标切换段评，关闭后再点恢复（不再从顶栏直接弹面板）。
    expect((await ReaderPreferences.load()).showParagraphBubbles, isTrue);
    await openAction('reader-toolbar-chapter-comments');
    expect((await ReaderPreferences.load()).showParagraphBubbles, isFalse);
    expect(find.byKey(const Key('reader-ideas-title')), findsNothing);
    await openAction('reader-toolbar-chapter-comments');
    expect((await ReaderPreferences.load()).showParagraphBubbles, isTrue);

    // 界面：夜间通过外观预设切换；操作项仍从更多设置里的“操作”分类进入。
    await openAction('reader-settings');
    expect(
      find.byKey(const ValueKey('reader-appearance-scroll')),
      findsOneWidget,
    );
    expect(find.text('阅读设置'), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-settings-marks')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-settings-category-grid')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('reader-theme-dark')));
    await pumpReaderAndSettle(tester);
    // Extra turn styles can make this compact panel scroll on a phone.
    // Exercise the actual scroll-to-entry path before opening more settings.
    final moreAppearance = find.byKey(const ValueKey('reader-more-appearance'));
    await tester.ensureVisible(moreAppearance);
    await pumpReaderAndSettle(tester);
    expect(moreAppearance.hitTestable(), findsOneWidget);
    await tester.tap(moreAppearance);
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('reader-more-settings-scroll')),
      findsOneWidget,
    );
    expect(find.text('点击区域'), findsOneWidget);
    expect(find.text('音量键翻页'), findsOneWidget);
    Navigator.of(tester.element(find.text('点击区域'))).pop();
    await pumpReaderAndSettle(tester);
    await closePanel('reader-appearance-scroll');
    expect(
      tester
          .widget<ReaderClassicControls>(
            find.byType(ReaderClassicControls, skipOffstage: false),
          )
          .preset,
      ReaderThemePreset.dark,
    );
    expect(
      (await SharedPreferences.getInstance()).getString('reader_theme_preset'),
      'dark',
    );

    // 更多 → 添加书签直接写入当前章，不打开管理面板。
    await openAction('reader-classic-more');
    await tester.tap(find.byKey(const ValueKey('classic-reader-add-bookmark')));
    await pumpReaderAndSettle(tester);
    expect(bookmarks.entries, hasLength(1));
    expect(bookmarks.entries.single.chapterId, 'c1');
    expect(bookmarks.entries.single.text, isNotEmpty);
    expect(find.byKey(const ValueKey('reader-bookmarks-scroll')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-classic-more-sheet')),
      findsNothing,
    );
    expect(find.text('已添加书签'), findsOneWidget);

    // 更多中的书签管理入口进入共享管理面板。
    await openAction('reader-classic-more');
    final marksEntry = find.byKey(const ValueKey('classic-reader-bookmarks'));
    await tester.ensureVisible(marksEntry);
    await pumpReaderAndSettle(tester);
    await tester.tap(marksEntry);
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('reader-bookmarks-scroll')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('reader-bookmark-${bookmarks.entries.single.key}')),
      findsOneWidget,
    );
    await closePanel('reader-bookmarks-scroll');

    // AI：真实面板（本章已启用 AI）。
    await openAction('reader-ai');
    expect(find.widgetWithText(SwitchListTile, '本次看原文'), findsOneWidget);
    Navigator.of(
      tester.element(find.widgetWithText(SwitchListTile, '本次看原文')),
    ).pop();
    await pumpReaderAndSettle(tester);

    // 入架：真实书架写入 + 提示 + 顶栏状态。
    await openAction('reader-shelf-button');
    await _settleShelfWrite(tester, '已加入书架');
    expect(ShelfStore.instance.contains('book', bookId), isTrue);
    expect(find.text('已加入书架'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-shelf-button')),
        matching: find.text('已加书架'),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Linux 在线阅读菜单及设置预览不请求改编剧，仍可听书', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    // 非本地书 + 系统朗读偏好：入口走当前 TTS 起播。
    await _mountReader(
      tester,
      store,
      audioScope: true,
      preferences: const {
        'audio_listen_engine': 'system',
        'reader_show_video_button': true,
        'reader_font_size': 24.0,
        ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
      },
    );
    AudioPreferences.instance.listenEngine.value = ListenEngine.system;
    await pumpReaderAndSettle(tester);
    await _openControls(tester);
    expect(find.byType(ReaderVideoButton), findsNothing);

    final settings = find.byKey(const ValueKey('desktop-reader-style'));
    await tester.tap(settings);
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byTooltip('增大字号'));
    await pumpReaderAndSettle(tester);
    // 官方档位表下一档：默认 24 → 25（不是 ±1 之外的跳变）。
    expect(find.text('25'), findsOneWidget);
    await tester.tapAt(const Offset(12, 70));
    await pumpReaderAndSettle(tester);
    expect(find.byType(ReaderVideoButton), findsNothing);

    final listen = find.byKey(const ValueKey('desktop-reader-listen'));
    expect(listen, findsOneWidget);
    await tester.tap(listen);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      nativeCalls.map((call) => call.method),
      contains('speak'),
      reason: '听书入口必须把真实 TTS 起播接上',
    );
    expect(ListeningSession.instance.playing, isTrue);
    expect(apiPaths.where((path) => path.endsWith('/video-match')), isEmpty);
    expect(find.byKey(const ValueKey('reader-chapter-seek')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-classic-playback-layer')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-classic-speed-layer')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('reader-menu-open')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-menu-more')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-menu-toggle')));
    await pumpReaderAndSettle(tester);
    expect(ListeningSession.instance.playing, isFalse);
    await tester.tap(find.byKey(const ValueKey('reader-menu-toggle')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(ListeningSession.instance.playing, isTrue);
    await tester.tap(find.byKey(const ValueKey('reader-menu-close')));
    await pumpReaderAndSettle(tester);
    expect(ListeningSession.instance.bookId, isNull);
    expect(find.byKey(const ValueKey('reader-chapter-seek')), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop-reader-listen')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典音频面板接句跳转、seek、语速持久化和已有睡眠定时', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(
      tester,
      store,
      audioScope: true,
      preferences: const {
        ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
      },
    );
    await _openControls(tester);
    expect(find.byKey(const ValueKey('reader-listen-entry')), findsOneWidget);
    final idleHeight = tester
        .getSize(find.byKey(const ValueKey('reader-classic-controls-panel')))
        .height;
    final player = ControlledNativePlayer();
    final history = MemoryReaderStore();
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(
      await ReaderAudioBridge.startListeningInBackground(
        tester.element(find.byType(ReaderPage)),
        AudioPage(
          bookId: reader.bookId,
          title: reader.title,
          chapters: reader.chapters,
          historyStore: history,
          sourceLoader: (id, {toneId}) async => AudioSource(
            itemId: id,
            url: 'https://example.invalid/a.mp3',
            toneId: '1',
          ),
          voicesLoader: () async => const [],
          subtitleLoader: (id, toneId) async => const SubtitleTrack([
            SubtitleCue(startMs: 0, text: '第一句。'),
            SubtitleCue(startMs: 10000, text: '第二句。'),
            SubtitleCue(startMs: 20000, text: '第三句。'),
          ]),
          playerFactory: () => player,
        ),
      ),
      isTrue,
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    player.emitDuration(const Duration(seconds: 60));
    player.emitPosition(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('reader-listen-entry')), findsNothing);
    final panel = find.byKey(const ValueKey('reader-classic-controls-panel'));
    expect(tester.getSize(panel).height, closeTo(idleHeight, 0.5));
    expect(find.byKey(const ValueKey('reader-chapter-seek')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-classic-playback-layer')),
      findsNothing,
    );
    final capsule = find.byKey(const ValueKey('reader-menu-open'));
    expect(capsule, findsOneWidget);
    // 收起菜单时左下角胶囊仍然可见且不被遮挡。
    await tester.tapAt(const Offset(195, 220));
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsule, findsOneWidget);
    // 播放/暂停与关闭走胶囊原生按钮。
    await tester.tap(find.byKey(const ValueKey('reader-menu-toggle')));
    await pumpReaderAndSettle(tester);
    expect(player.playing, isFalse);
    await tester.tap(find.byKey(const ValueKey('reader-menu-close')));
    await pumpReaderAndSettle(tester);
    await _openControls(tester);
    expect(find.byKey(const ValueKey('reader-chapter-seek')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-classic-playback-layer')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('reader-listen-entry')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('经典自动翻页通过浮层激活与停止并保留阅读位置', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    await _mountReader(
      tester,
      store,
      preferences: const {
        ReaderMenuSettings.preferenceKey:
            '{"readBottomToolbarHidden":["page_turning","content","floating","characters","ai"]}',
      },
    );
    await _openControls(tester);
    int page() =>
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).pageIndex;
    final initialPage = page();
    final entry = find.byKey(const ValueKey('reader-auto-turn-entry'));
    await tester.tap(entry);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('reader-page-surface')));
    await pumpReaderAndSettle(tester);
    expect(
      find.byKey(const ValueKey('reader-auto-read-sheet')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ReaderPagedView>(find.byType(ReaderPagedView))
          .autoReadProgress,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-stop')));
    await pumpReaderAndSettle(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-sheet')), findsNothing);
    await _openControls(tester);
    expect(
      tester
          .widget<ReaderClassicControls>(find.byType(ReaderClassicControls))
          .autoTurnActive,
      isFalse,
    );
    expect(page(), initialPage);
    await tester.pumpWidget(const SizedBox.shrink());
    // Flutter 3.44 checks this before tear-downs run.
    debugDefaultTargetPlatformOverride = null;
  });

  for (final canPlay in [false, true]) {
    testWidgets('Android 在线阅读菜单匹配改编剧（目录可用：$canPlay）', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      playableVideo = canPlay;
      final playerCalls = <String>[];
      if (canPlay) {
        messenger.setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player/events'),
          (_) async => null,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            const MethodChannel('fqapp/native_player/events'),
            null,
          ),
        );
        messenger.setMockMethodCallHandler(playerChannel, (call) async {
          playerCalls.add(call.method);
          if (call.method != 'create') return null;
          await messenger.handlePlatformMessage(
            'fqapp/native_player/events',
            const StandardMethodCodec().encodeSuccessEnvelope({
              'playerId': 71,
              'type': 'created',
              'value': 9,
            }),
            (_) {},
          );
          return {'playerId': 71};
        });
      }
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await store.select(AppThemeStyle.classic);
      await _mountReader(tester, store);
      await _openControls(tester);
      expect(
        apiPaths,
        contains('/api/v1/books/reader-classic-chrome/video-match'),
      );
      final video = find.byType(ReaderVideoButton);
      expect(video, findsOneWidget);
      final listen = find.byType(ReaderListenButton);
      expect(listen, findsOneWidget);
      final videoRect = tester.getRect(video);
      final listenRect = tester.getRect(listen);
      expect(listenRect.right, closeTo(videoRect.right, 0.5));
      expect(listenRect.top - videoRect.bottom, closeTo(11, 0.5));
      await tester.tap(video);

      if (canPlay) {
        // Directory parsing and series detail use real isolates.
        for (var i = 0; i < 100 && !playerCalls.contains('play'); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(apiPaths, contains('/api/v1/videos/1098'));
        expect(
          apiPaths.where((path) => path == '/api/v1/books/9001/directory'),
          hasLength(1),
        );
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.startIndex, 98);
        expect(page.eps[98].itemId, '1098');
        expect(page.eps[98].title, '第99集');
        expect(page.eps[16].title, '第17集');
        expect(playerCalls, containsAllInOrder(['create', 'play']));
      } else {
        await pumpReaderAndSettle(tester);
        expect(find.byType(ReaderPage), findsOneWidget);
        expect(find.text('改编剧暂时无法打开，请稍后重试'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      if (canPlay) {
        // Drain stream cancellations and the native player's retired-ID timer.
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(const Duration(seconds: 31));
      }
      // Flutter 3.44 checks this before tear-downs run.
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final size in [
    const Size(320, 560),
    const Size(280, 640),
    const Size(640, 280),
    const Size(560, 320),
  ]) {
    testWidgets('$size 大字号下逐个滚动并点击经典入口', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fired = <String>[];
      await tester.pumpWidget(_chromeHarness(size, fired));
      await pumpReaderAndSettle(tester);
      expect(tester.takeException(), isNull);

      const entries = {
        'reader-back-entry': 'back',
        'reader-cache': 'cache',
        'reader-toolbar-chapter-comments': 'comments',
        'reader-shelf-button': 'shelf',
        'reader-share': 'share',
        'reader-classic-more': 'more',
        'reader-classic-previous-chapter': 'previous',
        'reader-classic-next-chapter': 'next',
        'reader-catalogue-entry': 'directory',
        'reader-ai': 'ai',
        'reader-settings': 'appearance',
        'reader-full-search-entry': 'search',
        'reader-classic-auto-entry': 'auto',
        'reader-auto-turn-entry': 'auto',
        'reader-replace-entry': 'replace',
        'reader-classic-listen-entry': 'listen',
        'reader-more-settings-entry': 'settings',
        'reader-page-turning-entry': 'appearance',
        'reader-content-entry': 'replace',
        'reader-ai-settings-entry': 'ai',
      };
      for (final entry in entries.entries) {
        final finder = find.byKey(ValueKey(entry.key));
        expect(finder, findsOneWidget, reason: '${entry.key} 缺失');
        // 窄屏/横屏大字号：先滚到入口再点，证明横滑/纵向滚动后仍能命中。
        await tester.ensureVisible(finder);
        await pumpReaderAndSettle(tester);
        fired.clear();
        await tester.tap(finder);
        await tester.pump();
        expect(fired, [
          entry.value,
        ], reason: '${entry.key} 在 $size 滚动后没有命中正确回调');
        expect(tester.takeException(), isNull);
      }

      _expectClassicActionGrid(tester, expanded: true);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader-ai')),
          matching: find.text('AI 已校对'),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('段评开关关闭后跳过段评加载与预取，再开启恢复', (tester) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.select(AppThemeStyle.classic);
    final calls = <String>[];
    await _mountReader(
      tester,
      store,
      preferences: const {
        ReaderMenuSettings.preferenceKey: '{"progressBarBehavior":"chapter"}',
      },
      ideasLoader: (itemId) async {
        calls.add(itemId);
        return _ideas();
      },
      chapterLoader: (chapter) async => parseChapterContent(
        List.generate(30, (i) => '<p idx="$i">第 $i 段用于经典外壳测试。</p>').join(),
      ).toCacheText(),
    );
    // 当前章 c1 加载 + 邻居 c2 预取。
    expect(calls, ['c2', 'c1']);
    await _openControls(tester);
    expect(find.byType(ReaderParagraphBubble), findsOneWidget);

    // 关闭段评：图标切到 off，段评数据被丢弃、气泡不再绘制。
    await tester.tap(
      find.byKey(const ValueKey('reader-toolbar-chapter-comments')),
    );
    await pumpReaderAndSettle(tester);
    expect((await ReaderPreferences.load()).showParagraphBubbles, isFalse);
    expect(find.byType(ReaderParagraphBubble), findsNothing);

    // 关闭后切到下一章：不再请求当前章或邻居的段评。
    calls.clear();
    await tester.tap(find.byKey(const ValueKey('reader-classic-next-chapter')));
    await pumpReaderAndSettle(tester);
    expect(calls, isEmpty);

    // 再开启：当前章的段评重新加载并恢复气泡。
    await tester.tap(
      find.byKey(const ValueKey('reader-toolbar-chapter-comments')),
    );
    await pumpReaderAndSettle(tester);
    expect((await ReaderPreferences.load()).showParagraphBubbles, isTrue);
    expect(calls, contains('c2'));
    expect(find.byType(ReaderParagraphBubble), findsOneWidget);
  });
}

// ── fixtures ────────────────────────────────────────────────────────────────

Future<http.Response> _apiHandler(
  http.Request request, {
  required bool playableVideo,
}) async {
  final path = request.url.path;
  if ((!playableVideo && path.endsWith('/directory')) ||
      path.contains('/detail')) {
    return http.Response(
      jsonEncode({'code': 500, 'message': 'boom'}),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }
  Object data = const <String, Object>{};
  if (path == '/api/v1/books/9001/directory') {
    final entries = (gappedVideoDirectory()['data'] as Map)['episodes'] as List;
    data = {
      'episodes': [
        for (final (index, entry) in entries.indexed)
          {...entry as Map, 'video_id': '${1000 + index}'},
      ],
    };
  } else if (path.startsWith('/api/v1/videos/')) {
    final id = request.url.pathSegments.last;
    data = {'video_url': 'https://example.invalid/$id.mp4'};
  } else if (path.endsWith('/video-match')) {
    data = const {
      'match_video_id': '9001',
      'novel_match_max_item_id': 'c1',
      'NovelToVideoMap': {
        'c1': [
          {'series_id': '9001', 'video_id': '1098'},
        ],
      },
    };
  }
  return http.Response(
    jsonEncode({'code': 0, 'data': data}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 3,
        'infos': [
          {'comment_id': 'c1'},
        ],
      },
    },
  },
});

Future<void> _mountReader(
  WidgetTester tester,
  AppThemeStyleStore store, {
  Size size = const Size(390, 844),
  String bookId = 'reader-classic-chrome',
  List<String>? loads,
  MemoryReaderStore? readerStore,
  MemoryChapterCache? chapterCache,
  ChapterTextLoader? chapterLoader,
  ReaderBookmarkStore? bookmarkStore,
  ChapterIdeasLoader? ideasLoader,
  ParagraphCommentResolver? commentResolver,
  Map<String, Object> preferences = const {},
  bool disableAnimations = false,
  bool audioScope = false,
}) async {
  SharedPreferences.setMockInitialValues(preferences);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final navigatorKey = GlobalKey<NavigatorState>();
  Widget page = ReaderPage(
    bookId: bookId,
    title: '经典外壳测试',
    chapters: [
      Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
      Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
      Chapter(itemId: 'c3', title: '第三章', volumeName: '正文'),
      Chapter(itemId: 'c4', title: '第四章', volumeName: '正文'),
    ],
    startIndex: 0,
    readerDevice: _Device(),
    readerStore: readerStore ?? MemoryReaderStore(),
    chapterCache: chapterCache ?? MemoryChapterCache(),
    bookmarkStore: bookmarkStore,
    ideasLoader: ideasLoader,
    commentResolver: commentResolver,
    chapterLoader: (chapter) async {
      loads?.add(chapter.itemId);
      if (chapterLoader != null) return chapterLoader(chapter);
      return List.generate(30, (index) => '第 $index 段用于经典外壳测试。').join('\n\n');
    },
  );
  if (audioScope) {
    page = AudioPlaybackScope(navigatorKey: navigatorKey, child: page);
  }
  if (disableAnimations) {
    final reader = page;
    page = Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: reader,
      ),
    );
  }
  await pumpReaderWidget(
    tester,
    AppUiHost(
      store: store,
      navigatorKey: audioScope ? navigatorKey : null,
      home: page,
    ),
  );
  await pumpReaderAndSettle(tester);
}

Widget _chromeHarness(
  Size size,
  List<String> fired, {
  ReaderThemePreset preset = ReaderThemePreset.light,
}) => MaterialApp(
  theme: AppTheme.createTheme(Brightness.light, style: AppThemeStyle.classic),
  home: MediaQuery(
    data: MediaQueryData(size: size, textScaler: const TextScaler.linear(2)),
    child: Scaffold(
      body: Column(
        children: [
          ReaderClassicToolbar(
            preset: preset,
            showCache: true,
            showComments: true,
            commentsEnabled: true,
            inShelf: true,
            onBack: () => fired.add('back'),
            onCache: () => fired.add('cache'),
            onToggleComments: () => fired.add('comments'),
            onShelf: () => fired.add('shelf'),
            onShare: () => fired.add('share'),
            onMore: () => fired.add('more'),
          ),
          const Spacer(),
          ReaderClassicControls(
            preset: preset,
            menuSettings: ReaderMenuSettings().update({
              'readBottomToolbarHidden': ['floating', 'characters'],
              'readBottomToolbarAiEnabled': true,
            }),
            chapterIndex: 11,
            chapterCount: 345,
            chapterTitleAt: (index) => '第 ${index + 1} 章 · 很长的章节名',
            onPrevious: () => fired.add('previous'),
            onNext: () => fired.add('next'),
            onSeekEnd: (_) => fired.add('seek'),
            onDirectory: () => fired.add('directory'),
            onAppearance: () => fired.add('appearance'),
            onSearch: () => fired.add('search'),
            onAutoTurn: () => fired.add('auto'),
            onReplace: () => fired.add('replace'),
            onListen: () => fired.add('listen'),
            onSettings: () => fired.add('settings'),
            onAi: () => fired.add('ai'),
            aiLabel: 'AI 已校对',
          ),
        ],
      ),
    ),
  ),
);

// ── helpers ─────────────────────────────────────────────────────────────────

void _expectClassicActionGrid(WidgetTester tester, {bool expanded = false}) {
  final rows = [
    [
      'reader-catalogue-entry',
      'reader-classic-listen-entry',
      'reader-settings',
      'reader-more-settings-entry',
    ],
    if (expanded)
      [
        'reader-page-turning-entry',
        'reader-content-entry',
        'reader-auto-turn-entry',
        'reader-ai-settings-entry',
      ],
  ];
  final actionsFinder = find.byKey(const ValueKey('reader-classic-actions'));
  final actions = tester.getRect(actionsFinder);
  expect(
    find.descendant(of: actionsFinder, matching: find.byType(TextButton)),
    findsNWidgets(expanded ? 12 : 8),
  );
  final divider = find.descendant(
    of: actionsFinder,
    matching: find.byType(Divider),
  );
  expect(divider, findsOneWidget);
  final shortcutsFinder = find.byKey(
    const ValueKey('reader-classic-shortcuts'),
  );
  final shortcuts = tester.getRect(shortcutsFinder);
  expect(
    find.descendant(of: shortcutsFinder, matching: find.byType(TextButton)),
    findsNWidgets(4),
  );
  expect(shortcuts.top, actions.top);
  expect(shortcuts.width, actions.width);
  final dividerRect = tester.getRect(divider);
  expect(dividerRect.top, closeTo(shortcuts.bottom, .01));
  expect(dividerRect.height, 1);
  expect(dividerRect.width, actions.width);
  const shortcutKeys = [
    'reader-full-search-entry',
    'reader-classic-auto-entry',
    'reader-replace-entry',
    'reader-ai',
  ];
  for (final (column, key) in shortcutKeys.indexed) {
    final entry = find.descendant(
      of: shortcutsFinder,
      matching: find.byKey(ValueKey(key)),
    );
    expect(entry, findsOneWidget);
    final cell = tester.getRect(entry);
    expect(cell.top, shortcuts.top);
    expect(cell.height, shortcuts.height);
    expect(cell.width, closeTo(actions.width / 4, .01));
    expect(cell.left, closeTo(actions.left + actions.width / 4 * column, .01));
  }
  expect(find.byKey(const ValueKey('reader-night-entry')), findsNothing);
  double? previousBottom;
  for (final row in rows) {
    final cells = [
      for (final key in row) tester.getRect(find.byKey(ValueKey(key))),
    ];
    if (previousBottom != null) {
      expect(cells.first.top, closeTo(previousBottom, .01));
    } else {
      expect(cells.first.top, closeTo(dividerRect.bottom, .01));
    }
    for (var column = 0; column < cells.length; column++) {
      expect(cells[column].top, cells.first.top);
      expect(cells[column].height, cells.first.height);
      expect(cells[column].width, closeTo(actions.width / 4, .01));
      expect(
        cells[column].left,
        closeTo(actions.left + actions.width / 4 * column, .01),
      );
    }
    previousBottom = cells.first.bottom;
  }
  expect(previousBottom, closeTo(actions.bottom, .01));
  for (final key in ['reader-ai', if (expanded) 'reader-ai-settings-entry']) {
    final ai = find.byKey(ValueKey(key));
    final icon = tester.getRect(
      find.descendant(of: ai, matching: find.byIcon(LucideIcons.sparkles)),
    );
    final label = tester.getRect(
      find.descendant(of: ai, matching: find.byType(Text)),
    );
    expect(icon.center.dx, closeTo(label.center.dx, .01));
    expect(label.top, closeTo(icon.bottom + 3, .01));
  }
  if (expanded) {
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-auto-turn-entry')),
        matching: find.byIcon(LucideIcons.circle_play),
      ),
      findsOneWidget,
    );
  }
}

void _expectClassicToast(WidgetTester tester, String message) {
  final toast = find.byKey(const ValueKey('reader-toast'));
  expect(toast, findsOneWidget);
  final text = find.descendant(of: toast, matching: find.text(message));
  expect(text, findsOneWidget);
  final viewport = tester.getRect(find.byType(ReaderPage));
  final rect = tester.getRect(toast);
  expect(rect.top, closeTo(viewport.top + viewport.height * .15, 1));
  expect(rect.center.dx, closeTo(viewport.center.dx, .5));
  expect(rect.width, closeTo(tester.getSize(text).width + 40, 1));
  expect(rect.height, lessThan(64));
  final material = tester.widget<Material>(toast);
  expect(material.color, const Color(0xFF424242));
  expect(material.borderRadius, BorderRadius.circular(48));
  expect(tester.widget<Text>(text).style?.color, Colors.white);
}

bool _controlsOpen() =>
    find
        .byKey(const ValueKey('reader-classic-toolbar'))
        .evaluate()
        .isNotEmpty ||
    find.byKey(const ValueKey('reader-toolbar')).evaluate().isNotEmpty;

Future<void> _openControls(WidgetTester tester) async {
  if (_controlsOpen()) return;
  await tester.tapAt(
    tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
  );
  await pumpReaderAndSettle(tester);
}

/// Waits for Hive's real (non fake-async) shelf write before asserting.
Future<void> _settleShelfWrite(WidgetTester tester, String expectedText) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (find.text(expectedText).evaluate().isNotEmpty) break;
    await tester.pump(const Duration(milliseconds: 400));
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _closeControls(WidgetTester tester) async {
  if (!_controlsOpen()) return;
  await tester.tapAt(
    tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
  );
  await pumpReaderAndSettle(tester);
}

String _textOf(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data ?? '';

bool _actionEnabled(WidgetTester tester, String key) =>
    tester
        .widget<TextButton>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(TextButton),
          ),
        )
        .onPressed !=
    null;

double _percentOf(String text) =>
    double.parse(RegExp(r'([\d.]+)%').firstMatch(text)!.group(1)!);

bool _isSolidTopBar(WidgetTester tester) =>
    tester
        .widget<Material>(find.byKey(const ValueKey('reader-classic-toolbar')))
        .color ==
    ReaderThemePreset.light.panelColor;

class _CountingStore extends MemoryReaderStore {
  int writes = 0;

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    writes++;
    await super.addHistory(value);
  }
}

class _Bookmarks extends ReaderBookmarkStore {
  final entries = <ReaderBookmark>[];

  @override
  Future<List<ReaderBookmark>> loadBook(String bookId) async =>
      entries.where((mark) => mark.bookId == bookId).toList();

  @override
  Future<void> add(ReaderBookmark mark, {bool preserveExisting = false}) async {
    if (preserveExisting && entries.any((entry) => entry.key == mark.key)) {
      return;
    }
    entries.removeWhere((entry) => entry.key == mark.key);
    entries.add(mark);
    changes.value++;
  }

  @override
  Future<void> remove(String key) async {
    entries.removeWhere((entry) => entry.key == key);
    changes.value++;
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
    time: DateTime(2026, 10, 30, 9),
    battery: 80,
    systemBrightness: 0.45,
  );

  @override
  Future<bool> setBrightness({
    required bool followSystem,
    required double brightness,
  }) async => true;

  @override
  Future<void> suspend() async {}

  @override
  Future<void> close() async {}

  @override
  Future<ReaderFont?> pickFont() async => null;
}
