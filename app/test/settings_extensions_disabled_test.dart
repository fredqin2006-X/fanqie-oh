import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/core_library_page.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';

import 'support/app_ui_host.dart';
import 'support/flutter_test_compat.dart';

const _captureDirectory = String.fromEnvironment('SETTINGS_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SETTINGS_PREVIEW_FONT');
const _boundaryKey = Key('settings-extensions-preview');

Future<void> _loadFonts(WidgetTester tester) async {
  if (_captureDirectory.isEmpty) return;
  final disableShadows = debugDisableShadows;
  addTearDown(() => debugDisableShadows = disableShadows);
  debugDisableShadows = false;
  await tester.runAsync(() async {
    if (_previewFont.isNotEmpty) {
      final bytes = await File(_previewFont).readAsBytes();
      for (final family in ['Roboto', 'Segoe UI']) {
        await (FontLoader(
          family,
        )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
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
    final image = await boundary.toImage(pixelRatio: 2.0);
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

  Future<void> openExtensionsPage(
    WidgetTester tester, {
    required Brightness brightness,
  }) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    themeModeNotifier.value = brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;
    final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
    addTearDown(store.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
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
              data: AppTheme.createTheme(
                brightness,
                style: AppThemeStyle.classic,
              ),
              child: Localizations(
                locale: const Locale('zh', 'CN'),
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

    final extensionsEntry = find.text('书源与扩展');
    await tester.ensureVisible(extensionsEntry);
    await tester.pumpAndSettle();
    await tester.tap(extensionsEntry);
    await tester.pumpAndSettle();
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final label = brightness == Brightness.dark ? 'dark' : 'light';
    testWidgets(
      'extensions page shows experimental banner and disables all 3 entries ($label)',
      (tester) async {
        expect(kExtensionsEntriesEnabled, isFalse);
        await openExtensionsPage(tester, brightness: brightness);

        expect(
          find.byKey(const ValueKey('extensions-experimental-banner')),
          findsOneWidget,
        );
        expect(find.text('实验功能'), findsOneWidget);
        expect(find.textContaining('暂未开放'), findsOneWidget);

        for (final title in ['书源插件', 'Legado 书源', '核心库']) {
          final itemFinder = find.text(title);
          expect(itemFinder, findsOneWidget);
          final opacity = tester.widget<Opacity>(
            find.ancestor(of: itemFinder, matching: find.byType(Opacity)).first,
          );
          expect(opacity.opacity, lessThan(1.0));

          await tester.tap(itemFinder, warnIfMissed: false);
          await tester.pumpAndSettle();
        }

        expect(find.byType(PluginManagerPage), findsNothing);
        expect(find.byType(LegadoSourceManagerPage), findsNothing);
        expect(find.byType(CoreLibraryPage), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          find.byKey(const ValueKey('extensions-experimental-banner')),
          findsOneWidget,
        );

        await _capture(tester, 'extensions-disabled-$label');
      },
    );
  }
}
