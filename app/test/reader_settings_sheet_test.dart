import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/eink_refresh.dart';
import 'package:fqapp/services/reader_device.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/reader/reader_appearance_sheet.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_custom_background.dart';
import 'package:fqapp/widgets/reader/reader_page_ripple.dart';
import 'package:fqapp/widgets/reader/settings/reader_settings_widgets.dart';
import 'package:fqapp/widgets/reader/settings/reader_turn_preview.dart';
import 'package:fqapp/widgets/wenku/src/performance_preferences.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';
import 'support/reader_settings_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // The theme-package preview can start a cached shader load before a later
    // runAsync preload. Start asset I/O outside disposable widget-test fake
    // zones so that later tests never inherit an unfinished cached Future.
    for (final style in ReaderPageTurnStyle.shaderStyles) {
      await ReaderPageRipple.preload(style);
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final style in AppThemeStyle.values) {
    testWidgets('Linux ${style.name} 操作设置隐藏音量键且保留已有偏好', (tester) async {
      final store = AppThemeStyleStore()..value = style;
      addTearDown(store.dispose);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final changes = await _openSheet(
          tester,
          initial: const ReaderPreferences(
            volumeKeyTurn: true,
            showVideoButton: true,
            videoChapterSync: true,
          ),
          store: store,
          section: style != AppThemeStyle.archive
              ? ReaderSettingsSection.operations
              : ReaderSettingsSection.all,
        );
        if (style == AppThemeStyle.archive) {
          await tester.ensureVisible(
            find.byKey(const ValueKey('reader-settings-category-operations')),
          );
          expect(find.text('点击区域 · 正文替换'), findsOneWidget);
          expect(find.text('点击区域 · 音量键 · 正文替换'), findsNothing);
          await openReaderSettingsCategory(tester, 'operations');
        }
        expect(find.text('音量键翻页'), findsNothing);
        expect(find.text('改编剧'), findsNothing);
        expect(find.text('阅读器展示「看」悬浮球'), findsNothing);
        expect(find.text('按阅读章节播放改编剧'), findsNothing);
        expect(find.text('点击区域'), findsOneWidget);
        final row = find.byWidgetPredicate(
          (widget) =>
              widget is ReaderSettingsSwitchRow && widget.label == '连续阅读',
        );
        tester.widget<ReaderSettingsSwitchRow>(row).onChanged(false);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        expect(changes, isNotEmpty);
        expect(changes.last.volumeKeyTurn, isTrue);
        expect(changes.last.showVideoButton, isTrue);
        expect(changes.last.videoChapterSync, isTrue);
        if (style != AppThemeStyle.archive) {
          await tester.tap(find.byTooltip('关闭排版设置'));
          await tester.pumpAndSettle();
        } else {
          await closeReaderSettingsSheet(tester);
        }
        expect(changes.last.volumeKeyTurn, isTrue);
        expect(changes.last.showVideoButton, isTrue);
        expect(changes.last.videoChapterSync, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('Android 操作设置保留音量键翻页控制', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final changes = await _openSheet(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-settings-category-operations')),
      );
      expect(find.text('点击区域 · 音量键 · 正文替换'), findsOneWidget);
      await openReaderSettingsCategory(tester, 'operations');
      expect(find.text('改编剧'), findsOneWidget);
      expect(find.text('阅读器展示「看」悬浮球'), findsOneWidget);
      expect(find.text('按阅读章节播放改编剧'), findsOneWidget);
      final row = find.byWidgetPredicate(
        (widget) =>
            widget is ReaderSettingsSwitchRow && widget.label == '音量键翻页',
      );
      tester.widget<ReaderSettingsSwitchRow>(row).onChanged(true);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changes.last.volumeKeyTurn, isTrue);
      await closeReaderSettingsSheet(tester);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('opening from the reading menu', () {
    testWidgets('设置 opens the reading settings sheet directly', (tester) async {
      await _mountReader(tester);
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('reader-settings')));
      await tester.pumpAndSettle();

      // 工具栏的「设置」直接进阅读设置分类网格，亮度在「屏幕」分类里。
      expect(
        find.byKey(const ValueKey('reader-settings-category-grid')),
        findsOneWidget,
      );
      expect(find.byTooltip('关闭阅读设置'), findsOneWidget);
      await openReaderSettingsCategory(tester, 'page');
      expect(find.byKey(const ValueKey('reader-brightness')), findsOneWidget);
      expect(find.text('排版'), findsNothing);
    });

    testWidgets('the reading menu is visible again after closing the sheet', (
      tester,
    ) async {
      await _mountReader(tester);
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('reader-settings')));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderControls), findsOneWidget);

      await closeReaderSettingsSheet(tester);

      expect(
        find.byKey(const ValueKey('reader-settings-category-grid')),
        findsNothing,
      );
      expect(find.byType(ReaderControls), findsOneWidget);
      expect(find.byKey(const ValueKey('reader-controls')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('翻页 chips', () {
    testWidgets('滚动 sets scroll mode and a paged chip restores paging', (
      tester,
    ) async {
      final changes = await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'turn');

      await tester.tap(find.byKey(const ValueKey('reader-mode-scroll')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changes.last.pageMode, ReaderPageMode.scroll);

      await tester.tap(find.byKey(const ValueKey('reader-mode-paged')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changes.last.pageMode, ReaderPageMode.paged);
      expect(changes.last.pageTurnStyle, ReaderPageTurnStyle.cover);
    });

    for (final style in ReaderPageTurnStyle.shaderStyles) {
      testWidgets('${style.name} chip selects its own persisted style', (
        tester,
      ) async {
        final changes = await _openSheet(
          tester,
          initial: const ReaderPreferences(
            pageMode: ReaderPageMode.scroll,
            instantSwipeTurn: true,
          ),
        );
        await openReaderSettingsCategory(tester, 'turn');
        final chip = find.byKey(ValueKey('reader-turn-${style.name}'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        expect(changes.last.pageMode, ReaderPageMode.paged);
        expect(changes.last.pageTurnStyle, style);
        expect(changes.last.instantSwipeTurn, isFalse);
      });
    }

    testWidgets('无动画 chip is the only one selected with no-animation paging', (
      tester,
    ) async {
      await _openSheet(
        tester,
        initial: const ReaderPreferences(
          pageTurnStyle: ReaderPageTurnStyle.none,
          instantSwipeTurn: true,
        ),
      );
      await openReaderSettingsCategory(tester, 'turn');

      // 「无动画翻页」开关开着时零动画已生效，这一项要跟着亮，
      // 否则用户看不出当前处于哪种翻页方式。
      expect(
        tester
            .widget<ReaderSettingsChip>(
              find.byKey(const ValueKey('reader-turn-none')),
            )
            .selected,
        isTrue,
      );
      for (final key in const [
        'reader-turn-curl',
        'reader-mode-paged',
        'reader-turn-slide',
      ]) {
        final chip = tester.widget<ReaderSettingsChip>(
          find.byKey(ValueKey(key)),
        );
        expect(chip.selected, isFalse, reason: key);
      }
      final scroll = tester.widget<ReaderSettingsChip>(
        find.byKey(const ValueKey('reader-mode-scroll')),
      );
      expect(scroll.selected, isFalse);
    });

    testWidgets('无动画 chip clears the animation and keeps paged mode', (
      tester,
    ) async {
      final changes = await _openSheet(
        tester,
        initial: const ReaderPreferences(
          pageTurnStyle: ReaderPageTurnStyle.curl,
          instantSwipeTurn: true,
        ),
      );
      await openReaderSettingsCategory(tester, 'turn');

      final chip = find.byKey(const ValueKey('reader-turn-none'));
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));

      expect(changes.last.pageMode, ReaderPageMode.paged);
      expect(changes.last.pageTurnStyle, ReaderPageTurnStyle.none);
      expect(changes.last.instantSwipeTurn, isFalse);
      // 选完立刻要能看到选中态，否则等于没给入口。
      expect(tester.widget<ReaderSettingsChip>(chip).selected, isTrue);
      for (final key in const [
        'reader-turn-curl',
        'reader-mode-paged',
        'reader-turn-slide',
      ]) {
        expect(
          tester.widget<ReaderSettingsChip>(find.byKey(ValueKey(key))).selected,
          isFalse,
          reason: key,
        );
      }
    });
  });

  group('手动翻页预览', () {
    testWidgets(
      'bundled texture preview resolves asset and ignores saved image veil',
      (tester) async {
        await _mountTurnPreview(
          tester,
          value: const ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.none,
            useCustomImage: false,
            customImageOverlayOpacity: .8,
            style: ReaderConfigValues({
              'bgType': 1,
              'bgStr': '暖色渐变.png',
              'bgAlpha': 35,
            }),
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-turn-preview-open')),
        );
        await tester.pumpAndSettle();
        final background = tester.widget<ReaderCustomBackground>(
          find.byType(ReaderCustomBackground),
        );
        expect(background.isAsset, isTrue);
        expect(background.path, 'assets/reader/backgrounds/暖色渐变.webp');
        expect(background.overlayOpacity, 0);
        final opacity = tester.widget<Opacity>(
          find
              .ancestor(
                of: find.byType(ReaderCustomBackground),
                matching: find.byType(Opacity),
              )
              .first,
        );
        expect(opacity.opacity, .35);
        expect(tester.takeException(), isNull);
      },
    );

    for (final preset in [ReaderThemePreset.light, ReaderThemePreset.eink]) {
      testWidgets(
        'theme package overrides ${preset.name} sample and local image',
        (tester) async {
          const colors = ThemeColors(
            accent: Color(0xff365f99),
            background: Color(0xffedf2f8),
            card: Color(0xfffafdff),
            text: Color(0xff20324b),
            muted: Color(0xff526782),
          );
          final oldEink = einkModeNotifier.value;
          addTearDown(() => einkModeNotifier.value = oldEink);
          einkModeNotifier.value = false;
          await _mountTurnPreview(
            tester,
            value: ReaderPreferences(
              themePreset: preset,
              pageTurnStyle: ReaderPageTurnStyle.ink,
              customImagePath: '/private/reader-local-only.png',
              useCustomImage: true,
            ),
            colors: colors,
          );
          await tester.tap(
            find.byKey(const ValueKey('reader-turn-preview-open')),
          );
          await tester.pump();
          if (preset == ReaderThemePreset.light) {
            final ripple = tester.widget<ReaderPageRipple>(
              find.byType(ReaderPageRipple),
            );
            expect(ripple.backgroundColor, colors.background);
          } else {
            expect(find.byType(ReaderPageRipple), findsNothing);
            expect(find.text('当前已关闭翻页动效'), findsOneWidget);
          }
          final paper = find.byKey(const ValueKey('reader-turn-preview-paper'));
          expect(
            find.descendant(
              of: paper,
              matching: find.byType(ReaderCustomBackground),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: paper,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is ColoredBox && widget.color == colors.background,
              ),
            ),
            findsWidgets,
          );
          expect(
            find.descendant(
              of: paper,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is DefaultTextStyle &&
                    widget.style.color == colors.text,
              ),
            ),
            findsWidgets,
          );
          einkModeNotifier.value = true;
          await tester.pump();
          expect(find.byType(ReaderPageRipple), findsNothing);
          expect(
            find.descendant(
              of: paper,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is ColoredBox && widget.color == Colors.white,
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: paper,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is DefaultTextStyle &&
                    widget.style.color == Colors.black,
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: paper,
              matching: find.byType(ReaderCustomBackground),
            ),
            findsNothing,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'manual replay uses production renderer and writes no preferences',
      (tester) async {
        await tester.runAsync(
          () => ReaderPageRipple.preload(ReaderPageTurnStyle.ink),
        );
        final changes = await _openSheet(
          tester,
          initial: const ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.ink,
          ),
        );
        await openReaderSettingsCategory(tester, 'turn');
        expect(find.text('细碎墨边随翻页方向消散，文字从纸面逐渐显现。'), findsOneWidget);
        expect(find.byType(ReaderPageRipple), findsNothing);

        final open = find.byKey(const ValueKey('reader-turn-preview-open'));
        await tester.ensureVisible(open);
        await tester.tap(open);
        await tester.pump();
        final first = tester.state(find.byType(ReaderPageRipple));
        expect(
          tester.widget<ReaderPageRipple>(find.byType(ReaderPageRipple)).style,
          ReaderPageTurnStyle.ink,
        );
        expect(changes, isEmpty);

        await _finishTurnPreview(tester);
        expect(first.mounted, isFalse);
        expect(find.text('第二页 · 风从纸页间来'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('reader-turn-preview-paper')),
          findsOneWidget,
        );
        expect(tester.hasRunningAnimations, isFalse);
        final replay = find.byKey(const ValueKey('reader-turn-preview-replay'));
        await tester.ensureVisible(replay);
        await tester.tap(replay);
        await tester.pump();
        expect(
          identical(tester.state(find.byType(ReaderPageRipple)), first),
          isFalse,
        );
        await _finishTurnPreview(tester);
        expect(changes, isEmpty);
        final saved = await SharedPreferences.getInstance();
        expect(
          saved.getKeys().where((key) => key.startsWith('reader_')),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('completion releases captured images before replay', (
      tester,
    ) async {
      await tester.runAsync(
        () => ReaderPageRipple.preload(ReaderPageTurnStyle.softWipe),
      );
      final images = <ui.Image>{};
      final disposed = <ui.Image>{};
      final previousCreate = ui.Image.onCreate;
      final previousDispose = ui.Image.onDispose;
      ui.Image.onCreate = (image) {
        images.add(image);
        previousCreate?.call(image);
      };
      ui.Image.onDispose = (image) {
        disposed.add(image);
        previousDispose?.call(image);
      };
      addTearDown(() {
        ui.Image.onCreate = previousCreate;
        ui.Image.onDispose = previousDispose;
      });
      await _mountTurnPreview(
        tester,
        value: const ReaderPreferences(
          pageTurnStyle: ReaderPageTurnStyle.softWipe,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('reader-turn-preview-open')));
      await tester.pump();
      await _finishTurnPreview(tester);
      expect(images.length, greaterThanOrEqualTo(2));
      expect(disposed, containsAll(images));
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    });

    for (final reason in [
      'close preview',
      'style change',
      'close sheet',
      'inactive',
    ]) {
      testWidgets('$reason releases an in-flight preview', (tester) async {
        await tester.runAsync(
          () => ReaderPageRipple.preload(ReaderPageTurnStyle.cloud),
        );
        await _openSheet(
          tester,
          initial: const ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.cloud,
          ),
        );
        await openReaderSettingsCategory(tester, 'turn');
        final open = find.byKey(const ValueKey('reader-turn-preview-open'));
        await tester.ensureVisible(open);
        await tester.tap(open);
        await tester.pump();
        final renderer = tester.state(find.byType(ReaderPageRipple));
        switch (reason) {
          case 'close preview':
            final close = find.byKey(
              const ValueKey('reader-turn-preview-close'),
            );
            await tester.ensureVisible(close);
            await tester.tap(close);
          case 'style change':
            final chip = find.byKey(const ValueKey('reader-turn-ink'));
            await tester.ensureVisible(chip);
            await tester.tap(chip);
          case 'close sheet':
            await closeReaderSettingsSheet(tester);
          case 'inactive':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
        }
        await tester.pump();
        expect(renderer.mounted, isFalse);
        expect(find.byType(ReaderPageRipple), findsNothing);
        expect(
          find.byKey(const ValueKey('reader-turn-preview-paper')),
          findsNothing,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(seconds: 6));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(find.byType(ReaderPageRipple), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    const systemMotionModes = {
      'system reduced motion',
      'accessibility',
      'lightweight',
      'explicit reduced motion',
    };
    for (final mode in [
      'none',
      'instant swipe',
      'saved e-ink',
      'global e-ink',
      'system reduced motion',
      'accessibility',
      'lightweight',
      'explicit reduced motion',
    ]) {
      final systemMotion = systemMotionModes.contains(mode);
      testWidgets(
        systemMotion
            ? '$mode keeps the explicit turn preview animated without preference rewrite'
            : '$mode shows static sample without shader or preference rewrite',
        (tester) async {
          const saved = ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.cloud,
          );
          final value = switch (mode) {
            'none' => saved.copyWith(pageTurnStyle: ReaderPageTurnStyle.none),
            'instant swipe' => saved.copyWith(instantSwipeTurn: true),
            'saved e-ink' => saved.copyWith(
              themePreset: ReaderThemePreset.eink,
            ),
            _ => saved,
          };
          final oldEink = einkModeNotifier.value;
          addTearDown(() => einkModeNotifier.value = oldEink);
          einkModeNotifier.value = mode == 'global e-ink';
          await _mountTurnPreview(
            tester,
            value: value,
            disableAnimations: mode == 'system reduced motion',
            accessibleNavigation: mode == 'accessibility',
            lightweight: mode == 'lightweight',
            explicitReduceMotion: mode == 'explicit reduced motion',
          );
          expect(
            find.text('当前已关闭翻页动效'),
            systemMotion ? findsNothing : findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('reader-turn-preview-open')),
          );
          await tester.pump();
          if (systemMotion) {
            expect(find.byType(ReaderPageRipple), findsOneWidget);
            await _finishTurnPreview(tester);
          } else {
            expect(find.byType(ReaderPageRipple), findsNothing);
            expect(find.text('第一页 · 风从纸页间来'), findsOneWidget);
          }
          expect(tester.hasRunningAnimations, isFalse);
          expect(
            value.pageTurnStyle,
            mode == 'none'
                ? ReaderPageTurnStyle.none
                : ReaderPageTurnStyle.cloud,
          );
          expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'live global e-ink cancels playback and restores saved effect manually',
      (tester) async {
        await tester.runAsync(
          () => ReaderPageRipple.preload(ReaderPageTurnStyle.ink),
        );
        final oldEink = einkModeNotifier.value;
        addTearDown(() => einkModeNotifier.value = oldEink);
        einkModeNotifier.value = false;
        await _mountTurnPreview(
          tester,
          value: const ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.ink,
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-turn-preview-open')),
        );
        await tester.pump();
        final renderer = tester.state(find.byType(ReaderPageRipple));
        einkModeNotifier.value = true;
        await tester.pump();
        expect(renderer.mounted, isFalse);
        expect(find.text('当前已关闭翻页动效'), findsOneWidget);
        einkModeNotifier.value = false;
        await tester.pump();
        expect(find.text('当前已关闭翻页动效'), findsNothing);
        expect(find.byType(ReaderPageRipple), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('reader-turn-preview-replay')),
        );
        await tester.pump();
        expect(
          tester.widget<ReaderPageRipple>(find.byType(ReaderPageRipple)).style,
          ReaderPageTurnStyle.ink,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'narrow large text keeps expanded sample and controls scrollable',
      (tester) async {
        await _openSheet(
          tester,
          initial: const ReaderPreferences(
            pageTurnStyle: ReaderPageTurnStyle.cloud,
          ),
          size: const Size(280, 600),
          scale: 2,
          einkOverride: true,
        );
        await openReaderSettingsCategory(tester, 'turn');
        final open = find.byKey(const ValueKey('reader-turn-preview-open'));
        await tester.ensureVisible(open);
        await tester.tap(open);
        await tester.pumpAndSettle();
        final close = find.byKey(const ValueKey('reader-turn-preview-close'));
        await tester.ensureVisible(close);
        await tester.pumpAndSettle();
        expect(close.hitTestable(), findsOneWidget);
        final paper = find.byKey(const ValueKey('reader-turn-preview-paper'));
        expect(tester.getSize(paper).width, lessThanOrEqualTo(280));
        expect(tester.getSize(paper).height, lessThanOrEqualTo(240));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('间距 presets', () {
    testWidgets(
      '紧凑 / 标准 / 宽松 presets strictly increase spacing and rendered metrics',
      (tester) async {
        final changes = await _openSheet(tester);
        await openReaderSettingsCategory(tester, 'paragraph');

        await tester.tap(find.byKey(const ValueKey('reader-spacing-compact')));
        await tester.pumpAndSettle();
        // 面板按 120ms 尾随合并写入阅读页，等合并窗口过去再取终值。
        await tester.pump(const Duration(milliseconds: 150));
        final compact = changes.last;
        expect(compact.lineHeight, 1.0);
        expect(compact.paragraphSpacing, 1.0);
        expect(compact.horizontalPadding, 12);
        expect(compact.verticalPadding, 8);
        expect(compact.paddingLeft, 12);
        expect(compact.paddingRight, 12);
        expect(compact.paddingTop, 8);
        expect(compact.paddingBottom, 8);

        await tester.tap(find.byKey(const ValueKey('reader-spacing-standard')));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        final standard = changes.last;
        expect(standard.lineHeight, 1.2);
        expect(standard.paragraphSpacing, 2.0);
        expect(standard.horizontalPadding, 20);
        expect(standard.verticalPadding, 16);
        expect(standard.paddingLeft, 20);
        expect(standard.paddingRight, 20);
        expect(standard.paddingTop, 16);
        expect(standard.paddingBottom, 16);

        await tester.tap(find.byKey(const ValueKey('reader-spacing-loose')));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        final loose = changes.last;
        expect(loose.lineHeight, 1.6);
        expect(loose.paragraphSpacing, 4.0);
        expect(loose.horizontalPadding, 32);
        expect(loose.verticalPadding, 28);
        expect(loose.paddingLeft, 32);
        expect(loose.paddingRight, 32);
        expect(loose.paddingTop, 28);
        expect(loose.paddingBottom, 28);

        expect(compact.lineHeight, lessThan(standard.lineHeight));
        expect(standard.lineHeight, lessThan(loose.lineHeight));
        expect(compact.paragraphSpacing, lessThan(standard.paragraphSpacing));
        expect(standard.paragraphSpacing, lessThan(loose.paragraphSpacing));
        expect(compact.horizontalPadding, lessThan(standard.horizontalPadding));
        expect(standard.horizontalPadding, lessThan(loose.horizontalPadding));
        expect(compact.verticalPadding, lessThan(standard.verticalPadding));
        expect(standard.verticalPadding, lessThan(loose.verticalPadding));

        ReaderChapterLayout buildLayout(
          ReaderPreferences prefs,
        ) => ReaderChapterLayout(
          title: '第一章',
          content: ChapterContent(
            blocks: [
              ChapterParagraph(List.filled(6, '清晨的风从窗边吹来，带着山间草木的清香。').join()),
              ChapterParagraph(List.filled(6, '窗外的光落在书页上，字句之间疏密分明。').join()),
            ],
          ),
          spec: ReaderLayoutSpec(
            viewport: const Size(390, 844),
            textScaler: TextScaler.noScaling,
            preferences: prefs,
            fontFamily: null,
          ),
        );

        final compactLayout = buildLayout(compact);
        final standardLayout = buildLayout(standard);
        final looseLayout = buildLayout(loose);

        double lineStep(ReaderChapterLayout layout) {
          final para = layout.blocks.firstWhere((b) => !b.isTitle);
          expect(para.lines.length, greaterThanOrEqualTo(2));
          return para.lines[1].top - para.lines[0].top;
        }

        double paragraphGap(ReaderChapterLayout layout) {
          final paras = layout.blocks.where((b) => !b.isTitle).toList();
          return paras[1].top - (paras[0].top + paras[0].height);
        }

        expect(lineStep(compactLayout), lessThan(lineStep(standardLayout)));
        expect(lineStep(standardLayout), lessThan(lineStep(looseLayout)));
        expect(
          paragraphGap(compactLayout),
          lessThan(paragraphGap(standardLayout)),
        );
        expect(
          paragraphGap(standardLayout),
          lessThan(paragraphGap(looseLayout)),
        );
      },
    );

    testWidgets('标准 is selected only for the default values', (tester) async {
      await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'paragraph');
      final compact = tester.widget<ReaderSettingsChip>(
        find.byKey(const ValueKey('reader-spacing-compact')),
      );
      final standard = tester.widget<ReaderSettingsChip>(
        find.byKey(const ValueKey('reader-spacing-standard')),
      );
      final loose = tester.widget<ReaderSettingsChip>(
        find.byKey(const ValueKey('reader-spacing-loose')),
      );
      expect(compact.selected, isFalse);
      expect(standard.selected, isTrue);
      expect(loose.selected, isFalse);
    });

    testWidgets('custom spacing selects none of the presets', (tester) async {
      await _openSheet(
        tester,
        initial: const ReaderPreferences(
          lineHeight: 1.9,
          paragraphSpacing: 14,
          horizontalPadding: 22,
          verticalPadding: 20,
        ),
      );
      await openReaderSettingsCategory(tester, 'paragraph');
      for (final key in const [
        'reader-spacing-compact',
        'reader-spacing-standard',
        'reader-spacing-loose',
      ]) {
        final chip = tester.widget<ReaderSettingsChip>(
          find.byKey(ValueKey(key)),
        );
        expect(chip.selected, isFalse, reason: key);
      }
    });

    testWidgets('per-edge style padding override deselects 标准', (tester) async {
      await _openSheet(
        tester,
        initial: const ReaderPreferences(
          style: ReaderConfigValues({'_unitsV1': true, 'paddingLeft': 36}),
        ),
      );
      await openReaderSettingsCategory(tester, 'paragraph');
      for (final key in const [
        'reader-spacing-compact',
        'reader-spacing-standard',
        'reader-spacing-loose',
      ]) {
        final chip = tester.widget<ReaderSettingsChip>(
          find.byKey(ValueKey(key)),
        );
        expect(chip.selected, isFalse, reason: key);
      }
    });

    testWidgets(
      'previously saved numeric spacing values keep their meaning and stay unselected when custom',
      (tester) async {
        const legacySaved = ReaderPreferences(
          lineHeight: 1.5,
          paragraphSpacing: 6.0,
          horizontalPadding: 12.0,
          verticalPadding: 8.0,
          style: ReaderConfigValues({
            '_unitsV1': true,
            'paddingLeft': 12.0,
            'paddingRight': 12.0,
            'paddingTop': 8.0,
            'paddingBottom': 8.0,
          }),
        );
        await legacySaved.save();
        final reloaded = await ReaderPreferences.load();
        expect(reloaded.lineHeight, 1.5);
        expect(reloaded.paragraphSpacing, 6.0);
        expect(reloaded.paddingLeft, 12.0);
        expect(reloaded.paddingTop, 8.0);

        await _openSheet(tester, initial: reloaded);
        await openReaderSettingsCategory(tester, 'paragraph');
        for (final key in const [
          'reader-spacing-compact',
          'reader-spacing-standard',
          'reader-spacing-loose',
        ]) {
          final chip = tester.widget<ReaderSettingsChip>(
            find.byKey(ValueKey(key)),
          );
          expect(chip.selected, isFalse, reason: key);
        }
      },
    );
  });

  group('更多设置', () {
    testWidgets(
      'restoring defaults under the e-ink lock keeps the saved preset',
      (tester) async {
        final changes = await _openSheet(
          tester,
          initial: const ReaderPreferences(
            themePreset: ReaderThemePreset.dark,
            brightness: 0.7,
            followSystemBrightness: false,
          ),
          einkOverride: true,
        );

        // 恢复默认排版按钮在「字体」分类的末尾。
        await openReaderSettingsCategory(tester, 'font');
        await tester.ensureVisible(
          find.byKey(const ValueKey('reader-restore-defaults')),
        );
        await tester.tap(find.byKey(const ValueKey('reader-restore-defaults')));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();

        expect(changes, isNotEmpty);
        expect(changes.last.themePreset, ReaderThemePreset.dark);
        expect(changes.last.brightness, 0.7);
        expect(changes.last.followSystemBrightness, isFalse);
      },
    );

    testWidgets('整屏刷新 shows for the e-ink preset and hides otherwise', (
      tester,
    ) async {
      await _openSheet(
        tester,
        initial: const ReaderPreferences(themePreset: ReaderThemePreset.eink),
      );
      // 整屏刷新只挂在「主题」分类里。
      await openReaderSettingsCategory(tester, 'theme');
      expect(find.text('整屏刷新'), findsOneWidget);
      expect(find.byKey(const ValueKey('einkRefreshInterval')), findsOneWidget);
    });

    testWidgets('整屏刷新 stays hidden outside e-ink', (tester) async {
      await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'theme');
      expect(find.text('整屏刷新'), findsNothing);
    });

    testWidgets('无厂商 EPD 服务时刷新模式选项隐藏', (tester) async {
      EinkRefreshService.instance.setCapabilitiesForTest(
        EinkCapabilities.unsupported,
      );
      addTearDown(EinkRefreshService.instance.resetForTest);

      await _openSheet(
        tester,
        initial: const ReaderPreferences(themePreset: ReaderThemePreset.eink),
      );
      await openReaderSettingsCategory(tester, 'theme');
      expect(find.text('刷新模式'), findsNothing);
      expect(find.byKey(const ValueKey('einkRefreshMode')), findsNothing);
      expect(find.text('整屏刷新'), findsOneWidget);
    });

    testWidgets('仅支持硬件全刷时只显示跟随系统与全刷清残影并可切换', (tester) async {
      EinkRefreshService.instance.setCapabilitiesForTest(
        const EinkCapabilities(
          driver: 'hisense',
          canFullRefresh: true,
          canFastMode: false,
        ),
      );
      addTearDown(EinkRefreshService.instance.resetForTest);

      final changed = await _openSheet(
        tester,
        initial: const ReaderPreferences(themePreset: ReaderThemePreset.eink),
      );
      await openReaderSettingsCategory(tester, 'theme');
      expect(find.text('刷新模式'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('einkRefreshMode-system')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('einkRefreshMode-full')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('einkRefreshMode-fast')), findsNothing);

      final fullChip = find.byKey(const ValueKey('einkRefreshMode-full'));
      await tester.ensureVisible(fullChip);
      await tester.tap(fullChip);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(changed.last.einkRefreshMode, EinkRefreshMode.full);
    });

    testWidgets('支持全刷与快刷时显示三项，非墨水屏下仍隐藏', (tester) async {
      EinkRefreshService.instance.setCapabilitiesForTest(
        const EinkCapabilities(
          driver: 'onyx',
          canFullRefresh: true,
          canFastMode: true,
        ),
      );
      addTearDown(EinkRefreshService.instance.resetForTest);

      await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'theme');
      expect(find.text('刷新模式'), findsNothing);
      Navigator.of(tester.element(find.byType(ReaderAppearanceSheet))).pop();
      await tester.pumpAndSettle();

      final changed = await _openSheet(
        tester,
        initial: const ReaderPreferences(themePreset: ReaderThemePreset.eink),
      );
      await openReaderSettingsCategory(tester, 'theme');
      expect(
        find.byKey(const ValueKey('einkRefreshMode-system')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('einkRefreshMode-full')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('einkRefreshMode-fast')),
        findsOneWidget,
      );

      final fastChip = find.byKey(const ValueKey('einkRefreshMode-fast'));
      await tester.ensureVisible(fastChip);
      await tester.tap(fastChip);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(changed.last.einkRefreshMode, EinkRefreshMode.fast);
    });
  });

  group('EPD 阅读页调度', () {
    const channel = MethodChannel('fqapp/eink-refresh');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];

    setUp(() {
      calls.clear();
      EinkRefreshService.instance.resetForTest();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(
          call.method == 'setMode' ? call.arguments as String : call.method,
        );
        if (call.method == 'getCapabilities') {
          return {
            'driver': 'onyx',
            'canFullRefresh': true,
            'canFastMode': true,
          };
        }
        return true;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      EinkRefreshService.instance.resetForTest();
      einkModeNotifier.value = false;
    });

    Future<void> nextPage(WidgetTester tester) async {
      final rect = tester.getRect(
        find.byKey(const ValueKey('reader-page-surface')),
      );
      await tester.tapAt(Offset(rect.left + rect.width * .9, rect.center.dy));
      await pumpReaderAndSettle(tester);
    }

    testWidgets('普通主题不探测，快刷按页清残影，后台和退出时恢复', (tester) async {
      SharedPreferences.setMockInitialValues({
        'reader_eink_refresh_mode': 'fast',
        'reader_eink_refresh_interval': 2,
      });
      await _mountReader(tester);
      expect(calls, isEmpty);
      einkModeNotifier.value = true;
      await pumpReaderAndSettle(tester);
      await nextPage(tester);
      expect(calls, ['getCapabilities', 'fast']);
      await nextPage(tester);
      expect(calls.last, 'fullRefresh');
      calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpReaderAndSettle(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(calls, ['restore', 'fast', 'restore']);
    });

    for (final pageMode in ['paged', 'scroll']) {
      testWidgets('全刷模式 $pageMode 每翻满两页才调用一次厂商全刷', (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_mode': pageMode,
          'reader_theme_preset': 'eink',
          'reader_eink_refresh_mode': 'full',
          'reader_eink_refresh_interval': 2,
        });
        await _mountReader(tester, paragraphCount: 100);
        expect(calls, ['getCapabilities', 'full']);
        for (var turn = 1; turn <= 4; turn++) {
          await nextPage(tester);
          await tester.pump(const Duration(milliseconds: 350));
          expect(
            calls.where((call) => call == 'fullRefresh'),
            hasLength(turn ~/ 2),
            reason: '第 $turn 次翻页后（含滚停等待）',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        expect(calls.last, 'restore');
      });

      testWidgets('全刷模式 $pageMode 关闭整屏刷新后翻页不触发全刷', (tester) async {
        SharedPreferences.setMockInitialValues({
          'reader_page_mode': pageMode,
          'reader_theme_preset': 'eink',
          'reader_eink_refresh_mode': 'full',
          'reader_eink_refresh_interval': 0,
        });
        await _mountReader(tester);
        expect(calls, ['getCapabilities', 'full']);
        await nextPage(tester);
        await tester.pump(const Duration(milliseconds: 350));
        expect(calls, ['getCapabilities', 'full']);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(calls.last, 'restore');
      });
    }
  });

  group('layout', () {
    testWidgets('mist blue is selectable in the reader background row', (
      tester,
    ) async {
      final changed = await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'theme');
      final blue = find.byKey(const ValueKey('reader-theme-mistBlue'));
      await tester.ensureVisible(blue);
      await tester.tap(blue);
      await tester.pumpAndSettle();
      expect(changed.last.themePreset, ReaderThemePreset.mistBlue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('自定义图片可导入、更换、删除并退回预设', (tester) async {
      final oldPath = '/private/reader-backgrounds/old.png';
      final newPath = '/private/reader-backgrounds/new.png';
      final deleted = <String>[];
      final changed = await _openSheet(
        tester,
        initial: ReaderPreferences(
          themePreset: ReaderThemePreset.parchment,
          customImagePath: oldPath,
          useCustomImage: true,
        ),
        onPickBackgroundImage: () async =>
            ReaderBackgroundImage(path: newPath, name: 'new.png'),
        onDeleteBackgroundImage: (path) async => deleted.add(path),
      );

      await openReaderSettingsCategory(tester, 'theme');
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-custom-image-replace')),
      );
      await tester.tap(
        find.byKey(const ValueKey('reader-custom-image-replace')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changed.last.useCustomImage, isTrue);
      expect(changed.last.customImagePath, newPath);
      expect(changed.last.themePreset, ReaderThemePreset.parchment);
      expect(deleted, [oldPath]);

      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-custom-image-delete')),
      );
      await tester.tap(
        find.byKey(const ValueKey('reader-custom-image-delete')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changed.last.useCustomImage, isFalse);
      expect(changed.last.customImagePath, isEmpty);
      expect(changed.last.themePreset, ReaderThemePreset.parchment);
      expect(deleted, [oldPath, newPath]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('自定义图片档位首次点击直接进入选图', (tester) async {
      final chosenPath = '/private/reader-backgrounds/first.png';
      final changed = await _openSheet(
        tester,
        onPickBackgroundImage: () async =>
            ReaderBackgroundImage(path: chosenPath, name: 'first.png'),
      );
      await openReaderSettingsCategory(tester, 'theme');
      await tester.tap(find.byKey(const ValueKey('reader-theme-customImage')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      expect(changed.last.useCustomImage, isTrue);
      expect(changed.last.customImagePath, chosenPath);
      expect(changed.last.customBackgroundColor, isNull);
      expect(tester.takeException(), isNull);
    });

    for (final layout in [
      (name: 'portrait', size: const Size(390, 844), scale: 1.0),
      (name: 'narrow large text', size: const Size(280, 600), scale: 2.0),
      (name: 'landscape', size: const Size(780, 360), scale: 1.4),
    ]) {
      testWidgets('settings sheet fits ${layout.name}', (tester) async {
        await _openSheet(tester, size: layout.size, scale: layout.scale);
        expect(tester.takeException(), isNull);

        // 分类网格本身也要放得下（默认面板没有书签卡片）。
        for (final id in readerSettingsCategories) {
          final card = find.byKey(ValueKey('reader-settings-category-$id'));
          expect(card, findsOneWidget, reason: id);
          expect(tester.getSize(card).width, greaterThan(0), reason: id);
        }

        // 翻页风格在「翻页」分类，间距在「段落」分类。
        await openReaderSettingsCategory(tester, 'turn');
        for (final label in const [
          '仿真',
          '覆盖',
          '平移',
          '滚动',
          '水墨消散',
          '柔边扫过',
          '云雾消散',
        ]) {
          final finder = find.text(label);
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          expect(finder.hitTestable(), findsOneWidget, reason: label);
          expect(tester.getSize(finder).width, greaterThan(0), reason: label);
        }
        await backToReaderSettingsCategories(tester);
        await openReaderSettingsCategory(tester, 'paragraph');
        for (final label in const ['紧凑', '标准', '宽松']) {
          final finder = find.text(label);
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          expect(finder.hitTestable(), findsOneWidget, reason: label);
          expect(tester.getSize(finder).width, greaterThan(0), reason: label);
        }
        expect(tester.takeException(), isNull);
      });
    }

    // 回归：chip 曾因 Container.alignment 撑满宽度，在手机上每个选项独占一行。
    testWidgets('option chips share one line on a normal phone', (
      tester,
    ) async {
      await _openSheet(tester);
      await openReaderSettingsCategory(tester, 'turn');
      for (final group in const [
        ['仿真', '覆盖', '平移', '滚动'],
      ]) {
        final top = tester.getCenter(find.text(group.first)).dy;
        for (final label in group.skip(1)) {
          expect(
            tester.getCenter(find.text(label)).dy,
            closeTo(top, 0.5),
            reason: '$label must sit on the same line as ${group.first}',
          );
        }
      }
      await backToReaderSettingsCategories(tester);
      await openReaderSettingsCategory(tester, 'paragraph');
      for (final group in const [
        ['紧凑', '标准', '宽松'],
      ]) {
        final top = tester.getCenter(find.text(group.first)).dy;
        for (final label in group.skip(1)) {
          expect(
            tester.getCenter(find.text(label)).dy,
            closeTo(top, 0.5),
            reason: '$label must sit on the same line as ${group.first}',
          );
        }
      }
      await backToReaderSettingsCategories(tester);
      await openReaderSettingsCategory(tester, 'font');
      final weightTop = tester.getCenter(find.text('细')).dy;
      for (final label in const ['适中', '偏粗', '粗']) {
        expect(tester.getCenter(find.text(label)).dy, closeTo(weightTop, 0.5));
      }
      expect(
        tester.getCenter(find.text('居左')).dy,
        closeTo(tester.getCenter(find.text('居中')).dy, 0.5),
      );
    });

    testWidgets('the main sheet fits a normal phone without scrolling', (
      tester,
    ) async {
      await _openSheet(tester);
      final scrollable = find
          .descendant(
            of: readerSettingsScroll(),
            matching: find.byType(Scrollable),
          )
          .first;
      expect(
        tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
        0,
      );
    });
  });
}

/// 设置测试必须改 View 的尺寸：只改 surface 时 MediaQuery 仍是默认 800x600，
/// 面板按错误屏高算出的最大高度会把内容挤进滚动区。
void _sizeView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _mountReader(
  WidgetTester tester, {
  int paragraphCount = 40,
}) async {
  _sizeView(tester, const Size(390, 844));
  await pumpReaderWidget(
    tester,
    MaterialApp(
      home: ReaderPage(
        bookId: 'settings-sheet-test',
        title: '设置面板测试',
        chapters: [
          Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
          Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
        ],
        startIndex: 0,
        readerDevice: _Device(),
        readerStore: MemoryReaderStore(),
        chapterCache: MemoryChapterCache(),
        chapterLoader: (_) async => List.generate(
          paragraphCount,
          (index) => '第 $index 段用于测试设置面板。',
        ).join('\n\n'),
      ),
    ),
  );
  await pumpReaderAndSettle(tester);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(
    tester.getRect(find.byKey(const ValueKey('reader-page-surface'))).center,
  );
  await tester.pumpAndSettle();
}

/// Builds a screen that opens the real settings sheet, and records every
/// preference value the sheet hands to the reader page.
Future<List<ReaderPreferences>> _openSheet(
  WidgetTester tester, {
  ReaderPreferences initial = const ReaderPreferences(),
  Size size = const Size(390, 844),
  double scale = 1,
  bool einkOverride = false,
  bool oledOverride = false,
  AppThemeStyleStore? store,
  ReaderSettingsSection section = ReaderSettingsSection.all,
  Future<ReaderBackgroundImage?> Function()? onPickBackgroundImage,
  Future<void> Function(String path)? onDeleteBackgroundImage,
}) async {
  _sizeView(tester, size);
  final changes = <ReaderPreferences>[];
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: store == null ? child! : AppUiScope(store: store, child: child!),
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showReaderSettingsSheet(
                context: context,
                initialValue: initial,
                initialSection: section,
                onChanged: changes.add,
                onPickFont: () async => null,
                onPickBackgroundImage: onPickBackgroundImage,
                onDeleteBackgroundImage: onDeleteBackgroundImage,
                deviceAvailable: true,
                systemBrightness: 0.45,
                onBrightness: (_) {},
                onBrightnessEnd: () {},
                onFollowSystem: () {},
                autoTurnActive: false,
                onAutoTurn: () {},
                einkOverride: einkOverride,
                oledOverride: oledOverride,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return changes;
}

Future<void> _mountTurnPreview(
  WidgetTester tester, {
  required ReaderPreferences value,
  bool disableAnimations = false,
  bool accessibleNavigation = false,
  bool lightweight = false,
  bool explicitReduceMotion = false,
  ThemeColors? colors,
}) async {
  _sizeView(tester, const Size(390, 844));
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [?colors]),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disableAnimations,
          accessibleNavigation: accessibleNavigation,
        ),
        child: PerformanceScope(
          preferences: PerformancePreferences(enabled: lightweight),
          explicitReduceMotion: explicitReduceMotion,
          child: child!,
        ),
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ReaderSettingsTheme(
            preset: value.themePreset,
            child: ReaderTurnPreview(value: value),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _finishTurnPreview(WidgetTester tester) async {
  for (var frame = 0; frame < 120; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(ReaderPageRipple).evaluate().isEmpty) return;
  }
  fail('manual preview did not finish its bounded playback');
}

class _Device extends ReaderDevice {
  final _events = StreamController<ReaderDeviceStatus>.broadcast(sync: true);

  _Device() {
    addTearDown(_events.close);
  }

  @override
  Stream<ReaderDeviceStatus> get changes => _events.stream;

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
