import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/settings/settings_archive_rows.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';

import 'support/app_ui_host.dart';
import 'support/flutter_test_compat.dart';

/// #315：当前主题在三套外观设置（档案手机、经典手机、Windows 双栏）都用
/// 「主题风格」行的右侧值展示，手机去掉重复概述，Windows 保留说明。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.archive;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    AppThemeStyleStore.instance.value = AppThemeStyle.archive;
  });

  Future<void> pumpSettings(WidgetTester tester, AppThemeStyle style) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // SettingsPage reads the app-wide store for the value; AppUiHost drives
    // the presentation from its own store.
    AppThemeStyleStore.instance.value = style;
    final store = AppThemeStyleStore()..value = style;
    addTearDown(store.dispose);
    await tester.pumpWidget(
      AppUiHost(store: store, home: const SettingsPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('档案外观设置把当前主题放在右侧值', (tester) async {
    await pumpSettings(tester, AppThemeStyle.archive);
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();

    final row = tester.widget<SettingsRow>(
      find.byWidgetPredicate((w) => w is SettingsRow && w.title == '主题风格'),
    );
    expect(row.subtitle, isNull);
    expect(
      find.descendant(
        of: find.byWidget(row.trailing!),
        matching: find.text('档案主题'),
      ),
      findsOneWidget,
    );
    final colors = ThemeColors.fromTheme(
      AppTheme.createTheme(Brightness.light),
    );
    final package = ThemePackage(
      id: 'settings.custom',
      name: '山间来信',
      baseStyle: AppThemeStyle.archive,
      light: colors,
      dark: colors,
      radius: 16,
    );
    expect(
      await tester.runAsync(
        () => AppThemeStyleStore.instance.savePackage(package, select: true),
      ),
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(find.text('山间来信'), findsOneWidget);
    await tester.runAsync(() async {
      await AppThemeStyleStore.instance.select(AppThemeStyle.archive);
      await AppThemeStyleStore.instance.deletePackage(package.id);
    });
  });

  testWidgets('经典外观设置用同样的右侧值并移除重复概述', (tester) async {
    await pumpSettings(tester, AppThemeStyle.classic);
    await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
    await tester.pumpAndSettle();

    final row = tester.widget<SettingsRow>(
      find.byWidgetPredicate((w) => w is SettingsRow && w.title == '主题风格'),
    );
    expect(row.subtitle, isNull);
    expect(
      find.descendant(
        of: find.byWidget(row.trailing!),
        matching: find.text('经典主题'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Windows 双栏也在右侧显示当前主题', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppThemeStyleStore.instance.value = AppThemeStyle.archive;
      final store = AppThemeStyleStore()..value = AppThemeStyle.archive;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        AppUiHost(store: store, home: const SettingsPage()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
      await tester.pumpAndSettle();

      final rowFinder = find.byWidgetPredicate(
        (w) => w is SettingsLinkRow && w.title == '主题风格',
      );
      expect(rowFinder, findsOneWidget);
      expect(
        tester.widget<SettingsLinkRow>(rowFinder).subtitle,
        '内置主题、自定义配色与主题库',
      );
      expect(
        find.descendant(of: rowFinder, matching: find.text('档案主题')),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
