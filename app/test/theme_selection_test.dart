import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/pages/theme_page.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/theme_package_dock.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
  });
  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
  });

  test('both styles carry tokens through normal, OLED and e-ink themes', () {
    for (final style in AppThemeStyle.values) {
      for (final brightness in Brightness.values) {
        final theme = AppTheme.createTheme(brightness, style: style);
        expect(theme.extension<AppStyleTokens>()?.style, style);
        final ported = WenkuTheme.create(brightness, style: style);
        expect(ported.extension<AppStyleTokens>()?.style, style);
        expect(ported.extension<WenkuAppearance>(), isNotNull);
        expect(ported.extension<WenkuTonalColors>(), isNotNull);
      }
      final oled = WenkuTheme.create(Brightness.dark, oled: true, style: style);
      expect(oled.scaffoldBackgroundColor, Colors.black);
      expect(oled.colorScheme.surface, isNot(Colors.black));
      final eink = WenkuTheme.create(
        Brightness.dark,
        eink: true,
        oled: true,
        style: style,
      );
      expect(eink.brightness, Brightness.light);
      expect(eink.scaffoldBackgroundColor, Colors.white);
      expect(eink.colorScheme.onSurface, Colors.black);
      expect(eink.extension<AppStyleTokens>()?.style, style);
    }
  });

  testWidgets(
    'package dock stays bounded in Scaffold and maps visible tabs to shell indices',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final floating in [false, true]) {
        for (final showDrama in [false, true]) {
          final selections = <int>[];
          final package = _presentationPackage(
            ThemePresentation(
              dock: ThemeDockSpec(floating: floating, bottomInset: 40),
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.createTheme(Brightness.light, package: package),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: const EdgeInsets.only(bottom: 24),
                  viewPadding: const EdgeInsets.only(bottom: 24),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: const SizedBox.expand(key: ValueKey('dock-page-body')),
                bottomNavigationBar: ShellDock(
                  selectedIndex: 2,
                  onSelected: selections.add,
                  showDrama: showDrama,
                  overVideo: false,
                  staticMaterial: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ThemePackageDock), findsOneWidget);
          final dock = tester.getRect(find.byType(ThemePackageDock));
          final body = tester.getRect(
            find.byKey(const ValueKey('dock-page-body')),
          );
          expect(dock.height, lessThan(160));
          expect(dock.bottom, 640);
          expect(body.height, greaterThan(480));
          expect(body.bottom, dock.top);
          expect(find.text('短剧'), showDrama ? findsOneWidget : findsNothing);
          expect(
            tester.widget<Text>(find.text('书架')).style?.fontWeight,
            FontWeight.w700,
          );
          final labels = ['首页', if (showDrama) '短剧', '书架', '我的'];
          for (final label in labels) {
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
          }
          expect(selections, showDrama ? [0, 1, 2, 3] : [0, 2, 3]);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets('package navigation icon family reaches the real shell dock', (
    tester,
  ) async {
    final package = _presentationPackage(
      const ThemePresentation(
        navigation: ThemeNavigationSpec(iconSet: 'rounded'),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, package: package),
        home: Scaffold(
          body: const SizedBox.expand(),
          bottomNavigationBar: ShellDock(
            selectedIndex: 0,
            onSelected: (_) {},
            showDrama: true,
            overVideo: false,
            staticMaterial: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.home_rounded), findsOneWidget);
    expect(find.byIcon(Icons.movie_rounded), findsOneWidget);
    expect(find.byIcon(Icons.video_library_rounded), findsOneWidget);
    expect(find.byIcon(Icons.person_rounded), findsOneWidget);
    expect(find.byIcon(Icons.home_outlined), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'floating dock position and plate opacity change while rendered labels stay opaque',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final bounds = <Rect>[];
      final alpha = <double>[];
      for (final spec in [
        const ThemeDockSpec(position: 'left', opacity: .25),
        const ThemeDockSpec(position: 'right', opacity: .25),
        const ThemeDockSpec(position: 'right', opacity: .85),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.createTheme(
              Brightness.light,
              package: _presentationPackage(ThemePresentation(dock: spec)),
            ),
            home: Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: ShellDock(
                selectedIndex: 0,
                onSelected: (_) {},
                showDrama: true,
                overVideo: false,
                staticMaterial: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final plate = find.byKey(const ValueKey('theme-package-dock'));
        bounds.add(tester.getRect(plate));
        alpha.add(tester.widget<Material>(plate).color!.a);
        for (final label in ['首页', '短剧', '书架', '我的']) {
          final text = find.text(label);
          final richText = tester.widget<RichText>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          final renderedStyle = (richText.text as TextSpan).style!;
          expect(renderedStyle.color!.a, 1);
          for (final element
              in find
                  .ancestor(of: text, matching: find.byType(Opacity))
                  .evaluate()) {
            expect((element.widget as Opacity).opacity, 1);
          }
          for (final element
              in find
                  .ancestor(of: text, matching: find.byType(FadeTransition))
                  .evaluate()) {
            expect((element.widget as FadeTransition).opacity.value, 1);
          }
        }
        expect(tester.takeException(), isNull);
      }
      expect(bounds.every((rect) => rect.width <= 336), isTrue);
      expect(bounds[0].left, lessThan(32));
      expect(bounds[1].right, greaterThan(992));
      expect(bounds[1].left - bounds[0].left, greaterThan(400));
      expect(bounds[2], bounds[1]);
      expect(alpha[0], closeTo(.25, .01));
      expect(alpha[1], closeTo(.25, .01));
      expect(alpha[2], closeTo(.85, .01));
    },
  );

  testWidgets(
    'nested Wenku renders custom presentation while e-ink removes it from the app and nested theme',
    (tester) async {
      final package = _presentationPackage(
        const ThemePresentation(
          dayBackground: ThemeBackgroundSpec(blur: 6, dim: .4),
          dock: ThemeDockSpec(position: 'right', opacity: .6),
          typography: ThemeTypographySpec(fontFamily: 'Home Serif'),
        ),
      );
      for (final eink in [false, true]) {
        einkModeNotifier.value = eink;
        final appTheme = AppTheme.createTheme(
          Brightness.dark,
          einkMode: eink,
          package: package,
        );
        ThemeData? nested;
        await tester.pumpWidget(
          MaterialApp(
            theme: appTheme,
            home: WenkuScope(
              entrance: false,
              child: Builder(
                builder: (context) {
                  nested = Theme.of(context);
                  return Scaffold(
                    body: const Card(
                      key: ValueKey('nested-package-card'),
                      child: Text('Wenku 自定义主题'),
                    ),
                    bottomNavigationBar: ShellDock(
                      selectedIndex: 0,
                      onSelected: (_) {},
                      overVideo: false,
                      staticMaterial: true,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (eink) {
          expect(appTheme.extension<ThemePresentation>(), isNull);
          expect(appTheme.extension<ThemeColors>(), isNull);
          expect(nested!.extension<ThemePresentation>(), isNull);
          expect(nested!.extension<ThemeColors>(), isNull);
          expect(nested!.brightness, Brightness.light);
          expect(nested!.colorScheme.onSurface, Colors.black);
          expect(find.byType(ThemePackageDock), findsNothing);
        } else {
          expect(
            nested!.extension<ThemePresentation>(),
            same(appTheme.extension<ThemePresentation>()),
          );
          expect(nested!.extension<ThemePresentation>()!.dayBackground.blur, 6);
          expect(
            nested!.extension<ThemePresentation>()!.dock.position,
            'right',
          );
          expect(nested!.textTheme.bodyMedium?.fontFamily, 'Home Serif');
          expect(nested!.extension<ThemeColors>()?.accent, package.dark.accent);
          final cardMaterial = tester.widget<Material>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('nested-package-card')),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(cardMaterial.color, package.dark.card);
          expect(find.byType(ThemePackageDock), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  test(
    'presentation editing preserves nested future keys and clears a background path',
    () {
      final original = <String, dynamic>{
        'futureNamespace': {'enabled': true},
        'presentation': {
          'futureLayout': {'spacing': 12},
          'dayBackground': {
            'path': '/old/background.png',
            'blur': 9,
            'futureTint': {'strength': .3},
          },
          'nightBackground': {'path': '/kept/night.png'},
          'dock': {
            'position': 'left',
            'futureBorder': {'width': 2},
          },
          'typography': {
            'futureFontOptions': ['a', 'b'],
          },
        },
      };
      final edited = ThemePresentation.fromJson(original)
          .copyWith(
            dayBackground: const ThemeBackgroundSpec(blur: 2, dim: .25),
            dock: const ThemeDockSpec(bottomInset: 12),
          )
          .mergeExtensions(original);
      final presentation = edited['presentation'] as Map;
      final background = presentation['dayBackground'] as Map;
      expect(background.containsKey('path'), isTrue);
      expect(background['path'], isNull);
      expect(background['blur'], 2);
      expect(background['futureTint'], {'strength': .3});
      expect(
        (presentation['nightBackground'] as Map)['path'],
        '/kept/night.png',
      );
      expect((presentation['dock'] as Map)['futureBorder'], {'width': 2});
      expect((presentation['dock'] as Map)['bottomInset'], 12);
      expect((presentation['typography'] as Map)['futureFontOptions'], [
        'a',
        'b',
      ]);
      expect(presentation['futureLayout'], {'spacing': 12});
      expect(edited['futureNamespace'], {'enabled': true});
      expect(
        ((original['presentation'] as Map)['dayBackground'] as Map)['path'],
        '/old/background.png',
      );
    },
  );

  test('reader paper colours survive app style changes', () {
    for (final preset in ReaderThemePreset.values) {
      final archive = preset.theme(AppTheme.createTheme(Brightness.light));
      final classic = preset.theme(
        AppTheme.createTheme(Brightness.light, style: AppThemeStyle.classic),
      );
      expect(classic.scaffoldBackgroundColor, archive.scaffoldBackgroundColor);
      expect(classic.colorScheme.onSurface, archive.colorScheme.onSurface);
      expect(preset.backgroundColor, classic.scaffoldBackgroundColor);
      expect(classic.extension<AppStyleTokens>()?.style, AppThemeStyle.classic);
    }
  });

  // Bug: 软件深色 + 阅读浅色时，笔记筛选 / 简介分类的 Material Chip 会漏出
  // 深色 chipTheme 底 + 深色字，糊成黑块（白色软件 + 深色阅读同理）。reader 主
  // 题必须自己接管 chipTheme，不能依赖软件基主题的 chip 配色。
  test('reader chip colours follow the preset, not the app theme', () {
    final darkBase = AppTheme.createTheme(Brightness.dark);
    final lightBase = AppTheme.createTheme(Brightness.light);
    for (final preset in ReaderThemePreset.values) {
      // 浅色阅读预设叠在深色软件主题上，chip 配色必须来自阅读预设本身。
      final onDarkApp = preset.theme(darkBase);
      // 反向：深色阅读预设叠在浅色软件主题上。
      final onLightApp = preset.theme(lightBase);
      for (final theme in [onDarkApp, onLightApp]) {
        expect(theme.canvasColor, preset.backgroundColor);
        expect(theme.chipTheme.backgroundColor, preset.fieldColor);
        expect(
          theme.chipTheme.selectedColor,
          preset.accentColor.withValues(alpha: 0.12),
        );
        // ChoiceChip 选中背景读的是 secondarySelectedColor（不是
        // selectedColor），必须单独断言，否则会漏回深色。
        expect(
          theme.chipTheme.secondarySelectedColor,
          preset.accentColor.withValues(alpha: 0.12),
        );
        expect(theme.chipTheme.labelStyle?.color, preset.textColor);
        // 同一类泄漏的其余子主题：对话框 / 卡片 / 菜单 / 分隔线都必须
        // 跟随阅读预设，不能落在软件基色的深色上。
        expect(theme.dialogTheme.backgroundColor, preset.sheetColor);
        expect(theme.dialogTheme.titleTextStyle?.color, preset.textColor);
        expect(
          theme.dialogTheme.contentTextStyle?.color,
          preset.mutedTextColor,
        );
        expect(theme.cardTheme.color, preset.panelColor);
        expect(theme.popupMenuTheme.color, preset.panelColor);
        expect(theme.dividerTheme.color, preset.borderColor);
      }
      // 与软件主题无关：两种基底下派生出的 chip 配色完全一致。
      expect(onDarkApp.chipTheme.backgroundColor, preset.fieldColor);
      expect(onLightApp.chipTheme.backgroundColor, preset.fieldColor);
    }
  });

  // 字段设了不等于渲染对了：选中 Chip 的半透明 Ink 还会叠在 Material 底色上。
  // 这里在阅读预设子树里实渲染 Card / Dialog / 选中 ChoiceChip，直读绘制出来的
  // Material / Ink 颜色；Divider / PopupMenu 目前
  // 阅读无消费方（均显式传色或走自绘控件），改在真实 widget 的 element
  // context 上解析子主题，锁定「经嵌套 Theme 传到渲染 context」这一契约。
  testWidgets('reader subthemes reach the rendered widgets', (tester) async {
    final darkBase = AppTheme.createTheme(Brightness.dark);
    for (final preset in [ReaderThemePreset.light, ReaderThemePreset.dark]) {
      Color? dividerColor;
      Color? popupColor;
      await tester.pumpWidget(
        MaterialApp(
          theme: darkBase,
          home: Theme(
            data: preset.theme(darkBase),
            child: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Card(
                      key: ValueKey('probe-card'),
                      child: SizedBox(height: 24),
                    ),
                    const Dialog(
                      key: ValueKey('probe-dialog'),
                      child: SizedBox(height: 24),
                    ),
                    const Divider(key: ValueKey('probe-divider')),
                    const ChoiceChip(
                      key: ValueKey('probe-chip'),
                      label: Text('选中'),
                      selected: true,
                    ),
                    Builder(
                      builder: (context) {
                        dividerColor = DividerTheme.of(context).color;
                        popupColor = PopupMenuTheme.of(context).color;
                        return const SizedBox.shrink();
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Material painted(String key) => tester.widget<Material>(
        find
            .descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(Material),
            )
            .first,
      );
      // 卡片 / 对话框：实渲染 Material 的底色必须来自阅读预设。
      expect(painted('probe-card').color, preset.panelColor);
      expect(painted('probe-dialog').color, preset.sheetColor);
      // 选中 chip 真正画在 Ink 上的底色（本轮 bug 的载体），不能退回纯黑。
      final chipInk = tester.widget<Ink>(
        find
            .descendant(
              of: find.byKey(const ValueKey('probe-chip')),
              matching: find.byType(Ink),
            )
            .first,
      );
      expect(
        (chipInk.decoration! as ShapeDecoration).color,
        preset.accentColor.withValues(alpha: 0.12),
      );
      expect(
        (chipInk.decoration! as ShapeDecoration).color,
        isNot(Colors.black),
      );
      // Ink 正确仍可能叠在软件深色画布上，必须同时检查实际 Material 底层。
      final chipSurface = tester.widget<PhysicalShape>(
        find.descendant(
          of: find.byKey(const ValueKey('probe-chip')),
          matching: find.byType(PhysicalShape),
        ),
      );
      expect(chipSurface.color, preset.backgroundColor);
      // 分隔线 / 弹出菜单：在当前渲染 context 解析到的子主题即预设色。
      expect(dividerColor, preset.borderColor);
      expect(popupColor, preset.panelColor);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  // W3: 阅读 SnackBar 有意保持跟随软件主题（深色吐司叠在白底阅读上才看得
  // 见），preset.theme 不接管 snackBarTheme。把该设计约束钉死：一旦有人给
  // theme() 补上 snackBarTheme 覆盖，本测试立即红。
  test('reader leaves the snackbar theme to the app', () {
    for (final base in [
      AppTheme.createTheme(Brightness.dark),
      AppTheme.createTheme(Brightness.light),
    ]) {
      for (final preset in ReaderThemePreset.values) {
        // copyWith 没动 snackBarTheme，派生主题的该子主题应与软件基底同一实例。
        expect(preset.theme(base).snackBarTheme, same(base.snackBarTheme));
      }
    }
  });

  testWidgets(
    'shared headers and panels restyle without replacing child state',
    (tester) async {
      final style = ValueNotifier(AppThemeStyle.archive);
      addTearDown(style.dispose);
      await tester.pumpWidget(
        _app(
          style,
          const WenkuScope(
            entrance: false,
            child: Scaffold(
              body: Column(
                children: [
                  ArchiveMasthead(title: '设置', code: '04 / SYSTEM PROFILE'),
                  ContentPanel(child: _RetainedCounter()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('计数 0'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(_RetainedCounter));
      expect(find.text('04 / SYSTEM PROFILE'), findsOneWidget);
      RoundedRectangleBorder shape() =>
          tester
                  .widget<Material>(
                    find
                        .descendant(
                          of: find.byType(ContentPanel),
                          matching: find.byType(Material),
                        )
                        .first,
                  )
                  .shape!
              as RoundedRectangleBorder;
      expect(shape().borderRadius, BorderRadius.circular(4));
      style.value = AppThemeStyle.classic;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(_RetainedCounter)), same(state));
      expect(find.text('计数 1'), findsOneWidget);
      expect(find.text('04 / SYSTEM PROFILE'), findsNothing);
      expect(shape().borderRadius, BorderRadius.circular(16));
      expect(
        AppStyleTokens.of(tester.element(find.byType(ContentPanel))).style,
        AppThemeStyle.classic,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings appearance exposes the theme route', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('主题风格'));
    await tester.pumpAndSettle();
    expect(find.byType(ThemePage), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-choice-classic')), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-choice-archive')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('both theme cards sit side by side and fit a phone screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: ThemePage(store: store),
      ),
    );
    await tester.pumpAndSettle();
    final classic = tester.getRect(
      find.byKey(const ValueKey('theme-choice-classic')),
    );
    final archive = tester.getRect(
      find.byKey(const ValueKey('theme-choice-archive')),
    );
    // Comparing the two styles must not require scrolling past one of them.
    expect(classic.top, archive.top);
    expect(classic.right, lessThan(archive.left));
    expect(archive.bottom, lessThan(640));
    expect(
      find.byKey(const ValueKey('theme-selected-archive-true')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('theme-selected-classic-false')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing a theme preserves pushed route and saves selection', (
    tester,
  ) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final navigator = GlobalKey<NavigatorState>();
    final editor = TextEditingController(text: '保留输入');
    addTearDown(editor.dispose);
    var initializations = 0;
    await tester.pumpWidget(
      ValueListenableBuilder<AppThemeStyle>(
        valueListenable: store,
        builder: (context, style, _) => MaterialApp(
          navigatorKey: navigator,
          theme: AppTheme.createTheme(Brightness.light, style: style),
          home: _RetainedCounter(onInit: () => initializations++),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: TextField(controller: editor)),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => ThemePage(store: store)),
    );
    await tester.pumpAndSettle();
    final state = tester.state(find.byType(ThemePage));
    await tester.tap(find.byKey(const ValueKey('theme-choice-classic')));
    await tester.pumpAndSettle();
    expect(store.value, AppThemeStyle.classic);
    expect(tester.state(find.byType(ThemePage)), same(state));
    expect(
      find.byKey(const ValueKey('theme-selected-classic-true')),
      findsOneWidget,
    );
    expect(
      (await SharedPreferences.getInstance()).getString(
        AppThemeStyleStore.storageKey,
      ),
      'classic',
    );
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('保留输入'), findsOneWidget);
    expect(initializations, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in [const Size(320, 560), const Size(800, 360)]) {
    testWidgets('theme previews fit $size with large text', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = AppThemeStyleStore();
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: ThemePage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('theme-choice-archive')).hitTestable(),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

ThemePackage _presentationPackage(ThemePresentation presentation) =>
    ThemePackage(
      id: 'custom.presentation-render-test',
      name: '渲染测试',
      baseStyle: AppThemeStyle.minimal,
      light: const ThemeColors(
        accent: Color(0xff356952),
        background: Color(0xffeef3ed),
        card: Color(0xfffafcf8),
        text: Color(0xff20372b),
        muted: Color(0xff526a5b),
      ),
      dark: const ThemeColors(
        accent: Color(0xff93c9aa),
        background: Color(0xff14231b),
        card: Color(0xff213329),
        text: Color(0xffe6f0e8),
        muted: Color(0xffa2bbaa),
      ),
      radius: 14,
      extensions: {'presentation': presentation.toJson()},
    );

Widget _app(ValueNotifier<AppThemeStyle> style, Widget child) =>
    ValueListenableBuilder<AppThemeStyle>(
      valueListenable: style,
      child: child,
      builder: (context, value, child) => MaterialApp(
        theme: AppTheme.createTheme(Brightness.light, style: value),
        home: child,
      ),
    );

class _RetainedCounter extends StatefulWidget {
  const _RetainedCounter({this.onInit});
  final VoidCallback? onInit;

  @override
  State<_RetainedCounter> createState() => _RetainedCounterState();
}

class _RetainedCounterState extends State<_RetainedCounter> {
  int count = 0;

  @override
  void initState() {
    super.initState();
    widget.onInit?.call();
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => setState(() => count++),
    child: Text('计数 $count'),
  );
}
