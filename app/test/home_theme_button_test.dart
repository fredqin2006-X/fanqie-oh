import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';
import 'package:fqapp/widgets/home/home_theme_button.dart';

const _buttonKey = Key('home_theme_button');

Future<void> _pump(WidgetTester tester, Widget header) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    ListenableBuilder(
      listenable: Listenable.merge([themeModeNotifier, einkModeNotifier]),
      builder: (context, _) => MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          einkMode: einkModeNotifier.value,
        ),
        darkTheme: AppTheme.createTheme(Brightness.dark),
        themeMode: einkModeNotifier.value
            ? ThemeMode.light
            : themeModeNotifier.value,
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: Column(
            children: [
              header,
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SettingsPage(),
                    ),
                  ),
                  child: const Text('打开设置'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    themeModeNotifier.value = ThemeMode.light;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    themeModeNotifier.value = ThemeMode.system;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeTransitionEnabledNotifier.value = true;
  });

  for (final (name, header) in [
    ('classic', HomeHero(onSearch: () {}, onCategory: () {})),
    ('archive', HomeMasthead(onSearch: () {}, onCategory: () {})),
  ]) {
    testWidgets('$name header does not render the theme shortcut', (
      tester,
    ) async {
      await _pump(tester, header);

      expect(find.byType(HomeThemeButton), findsNothing);
      expect(find.byKey(_buttonKey), findsNothing);
      expect(find.byIcon(LucideIcons.moon), findsNothing);
      expect(find.bySemanticsLabel('切换深色模式'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('standalone theme button retains its 44dp accessible target', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, const HomeThemeButton());

    final button = find.byKey(_buttonKey);
    expect(find.byType(HomeThemeButton), findsOneWidget);
    final size = tester.getSize(button);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    expect(
      tester.widget<IconButton>(button).style!.shape!.resolve({}),
      isA<CircleBorder>(),
    );
    expect(find.byIcon(LucideIcons.moon), findsOneWidget);
    expect(find.bySemanticsLabel('切换深色模式'), findsOneWidget);

    themeModeNotifier.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.sun), findsOneWidget);
    expect(find.byIcon(LucideIcons.moon), findsNothing);
    expect(find.bySemanticsLabel('切换浅色模式'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('tapping toggles the shared notifier and persisted mode', (
    tester,
  ) async {
    await _pump(tester, const HomeThemeButton());
    final prefs = await SharedPreferences.getInstance();

    for (final mode in [ThemeMode.dark, ThemeMode.light]) {
      await tester.tap(find.byKey(_buttonKey));
      expect(themeModeNotifier.value, mode);
      await tester.pumpAndSettle();
      expect(prefs.getString(themeModeKey), mode.name);
      expect(prefs.getBool(einkModeKey), isFalse);
      expect(
        find.byIcon(
          mode == ThemeMode.dark ? LucideIcons.sun : LucideIcons.moon,
        ),
        findsOneWidget,
      );
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('system $brightness uses effective brightness when tapped', (
      tester,
    ) async {
      tester.binding.platformDispatcher.platformBrightnessTestValue =
          brightness;
      addTearDown(
        tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
      );
      themeModeNotifier.value = ThemeMode.system;
      await _pump(tester, const HomeThemeButton());
      final dark = brightness == Brightness.dark;
      expect(
        find.byIcon(dark ? LucideIcons.sun : LucideIcons.moon),
        findsOneWidget,
      );

      await tester.tap(find.byKey(_buttonKey));
      expect(themeModeNotifier.value, dark ? ThemeMode.light : ThemeMode.dark);
      await tester.pumpAndSettle();
      expect(
        (await SharedPreferences.getInstance()).getString(themeModeKey),
        dark ? 'light' : 'dark',
      );
    });
  }

  testWidgets('long press offers and persists all three modes', (tester) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.light;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    await _pump(tester, const HomeThemeButton());
    final prefs = await SharedPreferences.getInstance();

    for (final (mode, label) in [
      (ThemeMode.system, '跟随系统'),
      (ThemeMode.light, '浅色'),
      (ThemeMode.dark, '深色'),
    ]) {
      final before = themeModeNotifier.value;
      await tester.longPress(find.byKey(_buttonKey));
      await tester.pumpAndSettle();
      expect(themeModeNotifier.value, before);
      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.text('浅色'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(themeModeNotifier.value, mode);
      expect(prefs.getString(themeModeKey), mode.name);
      expect(find.text('跟随系统'), findsNothing);

      if (mode == ThemeMode.system) {
        expect(find.byIcon(LucideIcons.moon), findsOneWidget);
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.dark;
        await tester.pumpAndSettle();
        expect(themeModeNotifier.value, ThemeMode.system);
        expect(find.byIcon(LucideIcons.sun), findsOneWidget);
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        await tester.pumpAndSettle();
        expect(find.byIcon(LucideIcons.moon), findsOneWidget);
      }
    }
  });

  testWidgets('standalone quick action and Settings share appearance state', (
    tester,
  ) async {
    await _pump(tester, const HomeThemeButton());
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();
    expect(find.text('深色'), findsOneWidget);
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浅色').last);
    await tester.pumpAndSettle();
    expect(themeModeNotifier.value, ThemeMode.light);
    expect(
      (await SharedPreferences.getInstance()).getString(themeModeKey),
      'light',
    );
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.popUntil((route) => route.isFirst);
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.moon), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('standalone shortcut exits e-ink mode when choosing appearance', (
    tester,
  ) async {
    einkModeNotifier.value = true;
    themeModeNotifier.value = ThemeMode.dark;
    themeTransitionEnabledNotifier.value = false;
    await _pump(tester, const HomeThemeButton());
    expect(find.byIcon(LucideIcons.moon), findsOneWidget);
    await tester.tap(find.byKey(_buttonKey));
    await tester.pumpAndSettle();
    expect(einkModeNotifier.value, isFalse);
    expect(themeModeNotifier.value, ThemeMode.dark);
    expect(themeTransitionEnabledNotifier.value, isFalse);
    expect(find.byIcon(LucideIcons.sun), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(einkModeKey), isFalse);
    expect(prefs.getString(themeModeKey), 'dark');
  });
}
