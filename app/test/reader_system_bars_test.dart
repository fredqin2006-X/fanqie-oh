import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/widgets/wenku/wenku_segments.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/text_replacement_store.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/settings/reader_settings_widgets.dart';
import 'package:fqapp/widgets/system_insets_scope.dart';
import 'support/fakes.dart';
import 'support/reader_settings_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/reader');
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  List<bool> immersiveRequests() => calls
      .where((call) => call.method == 'setImmersive')
      .map((call) => call.arguments['enabled'] as bool)
      .toList();

  testWidgets(
    '自动旋转与屏幕方向共用设置，重进阅读页恢复竖屏',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final toggle = find.byKey(const ValueKey('reader-auto-rotate'));
      final navigator = GlobalKey<NavigatorState>();
      await pumpReaderWidget(
        tester,
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );

      Future<void> openSettings() async {
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => _reader()),
        );
        await pumpReaderAndSettle(tester);
        await tester.tapAt(tester.getRect(_surface).center);
        await pumpReaderAndSettle(tester);
        await tester.tap(find.byKey(const ValueKey('reader-settings')));
        await pumpReaderAndSettle(tester);
        await openReaderSettingsCategory(tester, 'page');
        expect(toggle.hitTestable(), findsOneWidget);
        expect(immersiveRequests(), [true]);
      }

      Iterable<int?> orientations() => calls
          .where((call) => call.method == 'setReaderOrientation')
          .map((call) => call.arguments['orientation'] as int?);

      await openSettings();
      expect(tester.widget<ReaderSettingsSwitchRow>(toggle).value, isTrue);
      expect(orientations(), [0]);
      await tester.tap(toggle);
      await pumpReaderAndSettle(tester);
      expect(orientations(), [0, 1]);
      expect((await ReaderMenuSettings.load()).text('screenOrientation'), '1');
      await closeReaderSettingsSheet(tester);
      expect(immersiveRequests(), [true]);
      navigator.currentState!.pop();
      await pumpReaderAndSettle(tester);
      final owner = calls.firstWhere((call) => call.method == 'setImmersive');
      for (final method in ['setReaderOrientation', 'stop']) {
        final request = calls.lastWhere((call) => call.method == method);
        expect(request.arguments['session'], owner.arguments['session']);
      }

      calls.clear();
      await openSettings();
      expect(orientations(), [1]);
      expect(tester.widget<ReaderSettingsSwitchRow>(toggle).value, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(orientations(), [1, 1]);
      await tester.tap(toggle);
      await pumpReaderAndSettle(tester);
      expect(orientations().last, 0);
      expect((await ReaderMenuSettings.load()).text('screenOrientation'), '0');
      await closeReaderSettingsSheet(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('system confirmation focus loss keeps reader bars owned', (
    tester,
  ) async {
    const events = MethodChannel('fqapp/reader/events');
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));
    var snapshots = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method != 'start') return null;
      final snapshot = snapshots++;
      return {
        'timestamp': DateTime(
          2026,
          12,
          13,
          21,
          16 + snapshot,
        ).millisecondsSinceEpoch,
        'battery': 64 - snapshot,
        'systemBrightness': 0.4 + snapshot * 0.1,
      };
    });
    SharedPreferences.setMockInitialValues({
      'reader_show_system_status_bar': false,
    });
    await pumpReaderWidget(tester, MaterialApp(home: _reader()));
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), [true]);
    expect(find.text('21:16'), findsOneWidget);
    expect(find.text('64%'), findsOneWidget);
    calls.clear();

    // Android's immersive confirmation is a focused system window. Flutter
    // reports inactive while the activity remains visible, then resumed when
    // the user acknowledges it. Releasing bars here dismisses the confirmation
    // before its button can receive a complete gesture and recreates it later.
    for (var i = 0; i < 3; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(calls.where((call) => call.method == 'suspend'), isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), isEmpty);
      expect(calls.where((call) => call.method == 'start'), hasLength(i + 1));
      expect(find.text('21:${17 + i}'), findsOneWidget);
      expect(find.text('${63 - i}%'), findsOneWidget);
    }

    // Switching away from system brightness must use the snapshot obtained
    // after the shade closes, rather than the value from before focus loss.
    await tester.tapAt(tester.getRect(_surface).center);
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-settings')));
    await pumpReaderAndSettle(tester);
    await openReaderSettingsCategory(tester, 'page');
    final followSystem = find.byKey(const ValueKey('reader-follow-system'));
    await tester.ensureVisible(followSystem);
    await tester.tap(followSystem);
    await pumpReaderAndSettle(tester);
    expect((await ReaderPreferences.load()).brightness, closeTo(0.7, 0.001));
    expect(immersiveRequests(), isEmpty);
    await closeReaderSettingsSheet(tester);

    // Actual backgrounding still releases ownership, including Android's
    // inactive -> hidden -> paused sequence, and reacquires once on return.
    calls.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(calls.where((call) => call.method == 'suspend'), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), [true]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'reader opened while inactive acquires bars without focus churn',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await pumpReaderWidget(tester, MaterialApp(home: _reader()));
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), [true]);
      calls.clear();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), isEmpty);
      expect(calls.where((call) => call.method == 'suspend'), isEmpty);
      expect(calls.where((call) => call.method == 'start'), hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('status bar switch applies and persists both choices', (
    tester,
  ) async {
    // 默认显示状态栏：先关再开。
    for (final visible in [false, true]) {
      await pumpReaderWidget(tester, MaterialApp(home: _reader()));
      await pumpReaderAndSettle(tester);
      await tester.tapAt(tester.getRect(_surface).center);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-settings')));
      await pumpReaderAndSettle(tester);
      // 状态栏/导航栏开关在「屏幕」分类里。
      await openReaderSettingsCategory(tester, 'page');
      final row = find
          .ancestor(of: find.text('系统状态栏'), matching: find.byType(Row))
          .first;
      final toggle = find.descendant(
        of: row,
        matching: find.byType(AppGlassSwitch),
      );
      await tester.ensureVisible(toggle);
      expect(tester.widget<AppGlassSwitch>(toggle).value, !visible);
      await tester.tap(toggle);
      await pumpReaderAndSettle(tester);
      expect(tester.widget<AppGlassSwitch>(toggle).value, visible);
      await closeReaderSettingsSheet(tester);
      final request = calls.lastWhere((call) => call.method == 'setImmersive');
      expect(request.arguments['enabled'], isTrue);
      expect(request.arguments['showStatusBar'], visible);
      expect((await ReaderPreferences.load()).showSystemStatusBar, visible);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpReaderAndSettle(tester);
    }
  });

  testWidgets(
    'saved system status bar stays visible after resume and navigation',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'reader_show_system_status_bar': true,
      });
      final navigator = GlobalKey<NavigatorState>();
      await pumpReaderWidget(
        tester,
        MaterialApp(navigatorKey: navigator, home: _reader()),
      );
      await pumpReaderAndSettle(tester);

      void expectStatusBarVisible() {
        final request = calls.lastWhere(
          (call) => call.method == 'setImmersive',
        );
        expect(request.arguments['enabled'], isTrue);
        expect(request.arguments['showStatusBar'], isTrue);
      }

      expectStatusBarVisible();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      expectStatusBarVisible();
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold()),
      );
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests().last, isFalse);
      navigator.currentState!.pop();
      await pumpReaderAndSettle(tester);
      expectStatusBarVisible();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('system bars follow reader route and foreground ownership', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await pumpReaderWidget(
      tester,
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => _reader()),
    );
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), [true]);
    final viewport = tester.getRect(_surface);
    final layout = tester
        .widget<ReaderPagedView>(find.byType(ReaderPagedView))
        .layout;
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(viewport.center);
      await pumpReaderAndSettle(tester);
      expect(tester.getRect(_surface), viewport);
      expect(
        tester.widget<ReaderPagedView>(find.byType(ReaderPagedView)).layout,
        same(layout),
      );
    }
    expect(immersiveRequests(), [true]);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(calls.any((call) => call.method == 'suspend'), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests().last, isTrue);

    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page')),
      ),
    );
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests().last, isFalse);
    calls.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), isNot(contains(true)));
    navigator.currentState!.pop();
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests().last, isTrue);
    navigator.currentState!.pop();
    await pumpReaderAndSettle(tester);
    expect(calls.any((call) => call.method == 'stop'), isTrue);
    final count = immersiveRequests().length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), hasLength(count));
  });

  testWidgets('theme preview does not resend an unchanged immersive request', (
    tester,
  ) async {
    await pumpReaderWidget(tester, MaterialApp(home: _reader()));
    await pumpReaderAndSettle(tester);
    expect(immersiveRequests(), [true]);
    calls.clear();

    await tester.tapAt(tester.getRect(_surface).center);
    await pumpReaderAndSettle(tester);
    await tester.tap(find.byKey(const ValueKey('reader-settings')));
    await pumpReaderAndSettle(tester);
    await openReaderSettingsCategory(tester, 'theme');
    final darkTheme = find.byKey(const ValueKey('reader-theme-dark'));
    await tester.ensureVisible(darkTheme);
    await tester.tap(darkTheme);
    await pumpReaderAndSettle(tester);
    await closeReaderSettingsSheet(tester);
    await pumpReaderAndSettle(tester);

    expect(immersiveRequests(), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final showStatusBar in [false, true]) {
    testWidgets(
      'paragraph-ideas sheet preserves status bar choice $showStatusBar (#57)',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_show_system_status_bar': showStatusBar,
        });
        final navigator = GlobalKey<NavigatorState>();
        await pumpReaderWidget(
          tester,
          MaterialApp(navigatorKey: navigator, home: const Scaffold()),
        );
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => _readerWithIdeas()),
        );
        await pumpReaderAndSettle(tester);
        expect(immersiveRequests(), isNot(contains(false)));
        expect(immersiveRequests().last, isTrue);

        // Open the ideas sheet via the paragraph bubble.
        await tester.tap(find.text('42'));
        await pumpReaderAndSettle(tester);
        expect(find.text('这段太真实了'), findsOneWidget);
        // The sheet pushes a route; immersive must NOT be released.
        expect(immersiveRequests(), isNot(contains(false)));
        expect(immersiveRequests().last, isTrue);

        // Close the sheet; immersive stays on with no transient release:
        // the close used to flash the status bar for a frame (#57).
        navigator.currentState!.pop();
        await pumpReaderAndSettle(tester);
        expect(find.text('这段太真实了'), findsNothing);
        expect(immersiveRequests(), isNot(contains(false)));
        expect(immersiveRequests().last, isTrue);
        expect(tester.takeException(), isNull);
        expect(
          calls
              .where((call) => call.method == 'setImmersive')
              .map((call) => call.arguments['showStatusBar']),
          everyElement(showStatusBar),
        );
      },
    );
  }

  testWidgets('e-ink ideas sheet uses a transparent barrier (#57)', (
    tester,
  ) async {
    einkModeNotifier.value = true;
    addTearDown(() => einkModeNotifier.value = false);
    await pumpReaderWidget(tester, MaterialApp(home: _readerWithIdeas()));
    await pumpReaderAndSettle(tester);

    // A fully transparent barrierColor makes the bottom-sheet route build
    // a plain (colorless) ModalBarrier for hit-testing; any visible dim
    // goes through an AnimatedModalBarrier whose animation ends at the
    // barrier color.
    Color? animatedBarrierColor() {
      final animated = tester.widgetList<AnimatedModalBarrier>(
        find.byType(AnimatedModalBarrier),
      );
      if (animated.isEmpty) return null;
      return animated.single.color.value;
    }

    bool hasDismissibleBarrier() {
      final barriers = tester.widgetList<ModalBarrier>(
        find.byType(ModalBarrier),
      );
      return barriers.any((barrier) => barrier.dismissible);
    }

    await tester.tap(find.text('42'));
    await pumpReaderAndSettle(tester);
    expect(find.text('这段太真实了'), findsOneWidget);
    // Transparent: no animated dim barrier, but the dismissible
    // (tap-outside-to-close) barrier is still there.
    expect(animatedBarrierColor(), isNull);
    expect(hasDismissibleBarrier(), isTrue);

    // Dismiss via the barrier, then reopen without e-ink: the dimmed
    // scrim returns.
    await tester.tapAt(const Offset(200, 100));
    await pumpReaderAndSettle(tester);
    expect(find.text('这段太真实了'), findsNothing);
    einkModeNotifier.value = false;
    await pumpReaderAndSettle(tester);
    await tester.tap(find.text('42'));
    await pumpReaderAndSettle(tester);
    expect(animatedBarrierColor(), Colors.black.withValues(alpha: 0.4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty reader does not hide system navigation', (tester) async {
    await pumpReaderWidget(tester, MaterialApp(home: _reader(empty: true)));
    await pumpReaderAndSettle(tester);
    expect(find.text('暂无可阅读章节'), findsOneWidget);
    expect(immersiveRequests(), isNot(contains(true)));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mode in ['paged', 'scroll']) {
    testWidgets(
      '$mode paints full background but keeps content below a cutout',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_mode': mode,
          'reader_show_reading_info': false,
          'reader_show_system_status_bar': true,
        });
        await tester.binding.setSurfaceSize(const Size(390, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await pumpReaderWidget(
          tester,
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                displayFeatures: const [
                  ui.DisplayFeature(
                    bounds: Rect.fromLTWH(170, 8, 50, 32),
                    type: ui.DisplayFeatureType.cutout,
                    state: ui.DisplayFeatureState.unknown,
                  ),
                ],
              ),
              child: child!,
            ),
            home: _reader(),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(
          tester.getRect(find.byType(Scaffold)),
          const Rect.fromLTWH(0, 0, 390, 800),
        );
        final viewport = tester.getRect(_surface);
        expect(viewport.top, greaterThanOrEqualTo(40));
        await tester.tapAt(viewport.center);
        await pumpReaderAndSettle(tester);
        expect(
          tester.getRect(find.byTooltip('返回书籍')).top,
          greaterThanOrEqualTo(40),
        );
        expect(tester.getRect(_surface), viewport);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final bottom in [24.0, 48.0]) {
    for (final mode in ['paged', 'scroll']) {
      testWidgets('$mode keeps content and controls above a $bottom inset', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_mode': mode,
          'reader_show_reading_info': false,
        });
        await tester.binding.setSurfaceSize(const Size(390, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final padding = EdgeInsets.only(top: 32, bottom: bottom);
        await pumpReaderWidget(
          tester,
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(padding: padding, viewPadding: padding),
              child: child!,
            ),
            home: _reader(),
          ),
        );
        await pumpReaderAndSettle(tester);
        final viewport = tester.getRect(_surface);
        expect(viewport.top, greaterThanOrEqualTo(32));
        expect(viewport.bottom, lessThanOrEqualTo(800 - bottom));
        await tester.tapAt(viewport.center);
        await pumpReaderAndSettle(tester);
        final settings = tester.getRect(
          find.byKey(const ValueKey('reader-settings')),
        );
        expect(settings.bottom, lessThanOrEqualTo(800 - bottom));
        expect(tester.getRect(_surface), viewport);
        // 新版顶栏没有收起钮：点正文区即可收起菜单。
        await tester.tapAt(viewport.center);
        await pumpReaderAndSettle(tester);
        expect(tester.getRect(_surface), viewport);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets(
    'popping reader releases system bars on frame 0 and preserves predictive back canPop',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final navigator = GlobalKey<NavigatorState>();
      await pumpReaderWidget(
        tester,
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _reader()),
      );
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), [true]);

      // Normal reading keeps PopScope.canPop == true for Android predictive back.
      final popScope = tester.widget<PopScope<Object?>>(
        find.byType(PopScope<Object?>),
      );
      expect(popScope.canPop, isTrue);

      calls.clear();
      navigator.currentState!.pop();
      // Frame 0 (before the reverse transition finishes and before dispose/stop):
      await tester.pump();
      expect(immersiveRequests(), [false]);
      expect(calls.where((call) => call.method == 'stop'), isEmpty);

      await pumpReaderAndSettle(tester);
      expect(calls.where((call) => call.method == 'stop'), hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reader inside StableSystemInsetsScope stays immersive (0 bottom) while underlying bar stays steady',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'reader_page_mode': 'paged',
        'reader_show_reading_info': false,
      });
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = SystemBottomInsetController(connectPlatform: false);
      addTearDown(controller.dispose);
      final navigator = GlobalKey<NavigatorState>();
      final rawBottom = ValueNotifier<double>(24);
      addTearDown(rawBottom.dispose);

      await pumpReaderWidget(
        tester,
        ValueListenableBuilder<double>(
          valueListenable: rawBottom,
          builder: (_, bottom, _) => MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 800),
              devicePixelRatio: 2.0,
              padding: EdgeInsets.only(top: 32, bottom: bottom),
              viewPadding: EdgeInsets.only(top: 32, bottom: bottom),
            ),
            child: StableSystemInsetsScope(
              controller: controller,
              child: MaterialApp(
                navigatorKey: navigator,
                home: Scaffold(
                  bottomNavigationBar: SafeArea(
                    key: const ValueKey('detail-bottom-bar'),
                    top: false,
                    child: const SizedBox(height: 56),
                  ),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester.getSize(find.byKey(const ValueKey('detail-bottom-bar'))).height,
        56 + 24,
      );

      // Push reader and simulate Android hiding the navigation bar (raw -> 0).
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => _reader()),
      );
      await tester.pump();
      rawBottom.value = 0;
      await pumpReaderAndSettle(tester);

      // Reader itself opts out via RawSystemInsets and keeps full bottom edge.
      final viewport = tester.getRect(_surface);
      expect(viewport.bottom, greaterThan(800 - 24));

      // Pop back while Android has NOT restored the nav bar yet (raw still 0).
      navigator.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        tester.getSize(find.byKey(const ValueKey('detail-bottom-bar'))).height,
        56 + 24,
      );
      await pumpReaderAndSettle(tester);
      // Even after Android restores nav bar (raw -> 24), height stays identical!
      rawBottom.value = 24;
      await tester.pump();
      expect(
        tester.getSize(find.byKey(const ValueKey('detail-bottom-bar'))).height,
        56 + 24,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed full-search store load does not leak _readerPanelOpen or delay system bar release',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final styleStore = AppThemeStyleStore(
        missingStyle: AppThemeStyle.classic,
      );
      final replacementStore = _FailingReplacementStore();
      final navigator = GlobalKey<NavigatorState>();
      await pumpReaderWidget(
        tester,
        AppUiScope(
          store: styleStore,
          child: MaterialApp(
            navigatorKey: navigator,
            home: _reader(replacementStore: replacementStore),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), [true]);

      // Fail the next store load triggered by full-book search.
      replacementStore.failLoad = true;
      // Tap center to show classic controls -> More -> Full search (fails in load()).
      await tester.tapAt(tester.getRect(_surface).center);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
      await pumpReaderAndSettle(tester);
      await tester.tap(
        find.byKey(const ValueKey('classic-reader-full-search')),
      );
      await pumpReaderAndSettle(tester);
      expect(find.text('替换设置暂时无法读取，请重试'), findsOneWidget);

      // Pushing a normal route now must immediately release system bars.
      calls.clear();
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold()),
      );
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), [false]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'opening book details from reader classic more restores system bars immediately',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final styleStore = AppThemeStyleStore(
        missingStyle: AppThemeStyle.classic,
      );
      final navigator = GlobalKey<NavigatorState>();
      await pumpReaderWidget(
        tester,
        AppUiScope(
          store: styleStore,
          child: MaterialApp(navigatorKey: navigator, home: _reader()),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests(), [true]);

      await tester.tapAt(tester.getRect(_surface).center);
      await pumpReaderAndSettle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-classic-more')));
      await pumpReaderAndSettle(tester);

      calls.clear();
      await tester.tap(find.byKey(const ValueKey('classic-reader-details')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(immersiveRequests(), [false]);

      // Pop detail route back to reader -> immersive turns back on cleanly.
      navigator.currentState!.pop();
      await pumpReaderAndSettle(tester);
      expect(immersiveRequests().last, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

final _surface = find.byKey(const ValueKey('reader-page-surface'));

const _ideasHtml =
    '<header><div class="tt-title">第一章</div></header><article>'
    '<p idx="0">第一段话。</p><p></p>'
    '<p idx="1">第二段话。</p>'
    '</article>';

ChapterIdeas _ideasWithBubble() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 42,
        'bubble_data': {
          '0': {'channel': 43, 'count': 0},
          '1': {'channel': 0, 'count': 42},
          '3': {'channel': 0, 'count': 42},
        },
        'infos': [],
      },
    },
  },
});

ReaderPage _readerWithIdeas() => ReaderPage(
  bookId: 'system-bars-ideas',
  title: '段评测试',
  chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
  startIndex: 0,
  readerStore: MemoryReaderStore(),
  chapterCache: MemoryChapterCache(),
  chapterLoader: (_) async => parseChapterContent(_ideasHtml).toCacheText(),
  ideasLoader: (_) async => _ideasWithBubble(),
  commentResolver: (_, paragraph, _) async => const BookCommentPage(
    comments: [BookComment(id: 'x', text: '这段太真实了')],
  ),
);

ReaderPage _reader({
  bool empty = false,
  TextReplacementStore? replacementStore,
}) => ReaderPage(
  bookId: 'system-bars-test',
  title: '安全区测试',
  chapters: empty ? [] : [Chapter(itemId: 'c1', title: '第一章', volumeName: '')],
  startIndex: 0,
  readerStore: MemoryReaderStore(),
  chapterCache: MemoryChapterCache(),
  replacementStore: replacementStore,
  chapterLoader: (_) async =>
      List.generate(45, (index) => '第 $index 段阅读正文。').join('\n\n'),
);

class _FailingReplacementStore extends TextReplacementStore {
  bool failLoad = false;

  @override
  Future<void> load() async {
    if (failLoad) throw StateError('load failed');
  }
}
