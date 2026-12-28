import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/widgets/settings/settings_home_list.dart';

import 'support/app_ui_host.dart';
import 'support/flutter_test_compat.dart';

const _captureDirectory = String.fromEnvironment('SETTINGS_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SETTINGS_PREVIEW_FONT');
const _boundaryKey = Key('settings-home-preview');

Future<void> _loadFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final disableShadows = debugDisableShadows;
  addTearDown(() => debugDisableShadows = disableShadows);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    final bytes = await File(_previewFont).readAsBytes();
    for (final family in ['Roboto', 'Segoe UI']) {
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
    for (final (family, asset) in [
      ('Home Serif', 'assets/fonts/NotoSerifSC-Regular.otf'),
      ('Home Mono', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('monospace', 'assets/fonts/RobotoMono-Medium.ttf'),
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/flutter_lucide/lucide',
        'packages/flutter_lucide/lib/fonts/lucide.ttf',
      ),
      (
        'packages/cupertino_icons/CupertinoIcons',
        'packages/cupertino_icons/assets/CupertinoIcons.ttf',
      ),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
  });
}

Future<void> _capture(WidgetTester tester, String name) async {
  if (_captureDirectory.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$_captureDirectory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
  });

  Future<void> pumpPreview(
    WidgetTester tester, {
    required AppThemeStyle style,
    required Brightness brightness,
    required Size size,
    TargetPlatform platform = TargetPlatform.android,
    Locale? locale,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    themeModeNotifier.value = brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
    AppThemeStyleStore.instance.value = style;
    final store = AppThemeStyleStore()..value = style;
    addTearDown(store.dispose);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: AppUiHost(
          store: store,
          home: Builder(
            builder: (context) => Theme(
              data: AppTheme.createTheme(brightness, style: style),
              child: Localizations(
                locale: locale ?? const Locale('zh', 'CN'),
                delegates: const [
                  AppLocalizations.delegate,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                child: const SettingsPage(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('mobile classic home fits 8 grouped entries in light and dark', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await pumpPreview(
        tester,
        style: AppThemeStyle.classic,
        brightness: brightness,
        size: const Size(390, 844),
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(8));
      expect(find.text('偏好设置'), findsOneWidget);
      expect(find.text('数据与扩展'), findsOneWidget);
      expect(find.text('书源与扩展'), findsOneWidget);
      expect(find.text('同步设置'), findsNothing);
      expect(find.text('短剧设置'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'settings-home-classic-${brightness == Brightness.dark ? 'dark' : 'light'}',
      );
    }
  });

  testWidgets('mobile minimal and archive home render grouped 8 entries', (
    tester,
  ) async {
    for (final style in [AppThemeStyle.minimal, AppThemeStyle.archive]) {
      await pumpPreview(
        tester,
        style: style,
        brightness: Brightness.light,
        size: const Size(390, 844),
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(8));
      expect(find.text('偏好设置'), findsOneWidget);
      expect(find.text('数据与扩展'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'settings-home-${style.name}-light');
    }
  });

  testWidgets('Windows two-pane sidebar displays all 8 entries without scroll', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      await pumpPreview(
        tester,
        style: AppThemeStyle.classic,
        brightness: brightness,
        size: const Size(1280, 800),
        platform: TargetPlatform.windows,
      );
      expect(find.byType(SettingsCategoryRow), findsNWidgets(8));
      final aboutEntry = find.byKey(const ValueKey('settings-entry-关于'));
      expect(aboutEntry.hitTestable(), findsOneWidget);
      expect(tester.getBottomLeft(aboutEntry).dy, lessThanOrEqualTo(800));
      expect(find.text('主题与语言'), findsOneWidget);
      expect(find.text('显示与布局'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(
        tester,
        'settings-home-windows-${brightness == Brightness.dark ? 'dark' : 'light'}',
      );
    }
  });

  testWidgets('Android exposes screen capture protection while iOS hides it', (
    tester,
  ) async {
    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      platform: TargetPlatform.android,
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-通用与安全')));
    await tester.pumpAndSettle();
    expect(find.text('启动与交互'), findsOneWidget);
    expect(find.text('隐私与安全'), findsOneWidget);
    expect(find.text('截图与录屏保护'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      platform: TargetPlatform.iOS,
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-通用与安全')));
    await tester.pumpAndSettle();
    expect(find.text('应用锁'), findsOneWidget);
    expect(find.text('截图与录屏保护'), findsNothing);
  });

  testWidgets('English locale renders all 8 localized settings titles', (
    tester,
  ) async {
    await pumpPreview(
      tester,
      style: AppThemeStyle.classic,
      brightness: Brightness.light,
      size: const Size(390, 844),
      locale: const Locale('en', 'US'),
    );
    for (final title in [
      'Appearance & Display',
      'Reading',
      'Listening & Drama',
      'General & Security',
      'Data & Sync',
      'Sources & Extensions',
      'Network & Services',
      'About',
    ]) {
      expect(find.widgetWithText(SettingsCategoryRow, title), findsOneWidget);
    }
    expect(find.text('Preferences'), findsOneWidget);
    expect(find.text('Data & Extensions'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
