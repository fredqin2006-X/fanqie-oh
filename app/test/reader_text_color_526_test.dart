import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_style_store.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/reader/reader_appearance_sheet.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/widgets/reader/settings/reader_style_colors.dart';
import 'package:fqapp/widgets/reader/settings/reader_text_color_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  test('legacy defaults remain unchanged when no manual text color is set', () {
    for (final preset in ReaderThemePreset.values) {
      final prefs = ReaderPreferences(themePreset: preset);
      expect(prefs.explicitTextColor, isNull);
      expect(prefs.hasCustomTextColor, isFalse);
      expect(prefs.effectiveTextColor, preset.textColor);
      expect(prefs.effectiveTitleColor, preset.textColor);
      expect(prefs.hasLowTextContrast, isFalse);
    }

    einkModeNotifier.value = true;
    const dayPrefs = ReaderPreferences(
      themePreset: ReaderThemePreset.parchment,
    );
    expect(dayPrefs.explicitTextColor, isNull);
    expect(dayPrefs.effectiveTextColor, ReaderThemePreset.eink.textColor);
    expect(
      dayPrefs.effectiveBackgroundColor,
      ReaderThemePreset.eink.backgroundColor,
    );
  });

  test(
    'manual text color persists across save/load and updates scroll/paged paint specs without remeasuring',
    () async {
      const targetColor = Color(0xFF1F3552);
      final initial = const ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
      );
      final customized = initial.withManualTextColor(targetColor);
      expect(customized.explicitTextColor, targetColor);
      expect(customized.hasCustomTextColor, isTrue);
      expect(customized.effectiveTextColor, targetColor);
      expect(customized.effectiveTitleColor, targetColor);

      // Verify LayoutSpec invalidates for both paged and scroll modes.
      for (final mode in [ReaderPageMode.paged, ReaderPageMode.scroll]) {
        final specBefore = ReaderLayoutSpec(
          viewport: const Size(390, 800),
          textScaler: TextScaler.noScaling,
          preferences: initial.copyWith(pageMode: mode),
          fontFamily: null,
        );
        final specAfter = ReaderLayoutSpec(
          viewport: const Size(390, 800),
          textScaler: TextScaler.noScaling,
          preferences: customized.copyWith(pageMode: mode),
          fontFamily: null,
        );
        expect(specAfter, equals(specBefore));
        expect(specAfter.sameVisual(specBefore), isFalse);
        expect(specAfter.bodyStyle.color, targetColor);
        expect(specAfter.titleStyle.color, targetColor);
      }

      // Verify persistence across cold restart (SharedPreferences save -> load).
      await customized.save();
      final reloaded = await ReaderPreferences.load();
      expect(reloaded.themePreset, ReaderThemePreset.parchment);
      expect(reloaded.explicitTextColor, targetColor);
      expect(reloaded.effectiveTextColor, targetColor);
      expect(reloaded.hasCustomTextColor, isTrue);

      // Resetting returns to paper preset default cleanly.
      final reset = reloaded.withManualTextColor(null);
      expect(reset.explicitTextColor, isNull);
      expect(reset.hasCustomTextColor, isFalse);
      expect(reset.effectiveTextColor, ReaderThemePreset.parchment.textColor);
    },
  );

  test(
    'manual text color works on e-ink preset and global e-ink mode while keeping white paper',
    () {
      const einkInk = Color(0xFF333333);

      // 1. ReaderThemePreset.eink
      final presetEink = const ReaderPreferences(
        themePreset: ReaderThemePreset.eink,
      ).withManualTextColor(einkInk);
      expect(presetEink.effectiveBackgroundColor, Colors.white);
      expect(presetEink.effectiveTextColor, einkInk);
      expect(presetEink.effectiveTitleColor, einkInk);
      expect(presetEink.hasCustomTextColor, isTrue);

      // 2. Global e-ink mode override on a day preset
      einkModeNotifier.value = true;
      final globalEink = const ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
        style: ReaderConfigValues({'bgType': 1, 'bgStr': '羊皮纸1.jpg'}),
      ).withManualTextColor(const Color(0xFF1B2D3E));
      expect(globalEink.effectiveBackgroundColor, Colors.white);
      expect(globalEink.activeBackgroundPath, isEmpty);
      expect(globalEink.effectiveTextColor, const Color(0xFF1B2D3E));
      expect(globalEink.effectiveTitleColor, const Color(0xFF1B2D3E));
    },
  );

  test(
    'low contrast triggers non-blocking guidance and preserves user selection',
    () {
      final low = const ReaderPreferences(
        themePreset: ReaderThemePreset.light,
      ).withManualTextColor(const Color(0xFFE6E2D5));
      expect(low.textContrastRatio, isNotNull);
      expect(low.textContrastRatio!, lessThan(kReaderLowContrastThreshold));
      expect(low.hasLowTextContrast, isTrue);
      expect(low.effectiveTextColor, const Color(0xFFE6E2D5));

      final high = const ReaderPreferences(
        themePreset: ReaderThemePreset.light,
      ).withManualTextColor(const Color(0xFF1E3A2F));
      expect(high.textContrastRatio!, greaterThanOrEqualTo(4.5));
      expect(high.hasLowTextContrast, isFalse);
    },
  );

  test(
    'ReaderStyleStore saves and switches paired background + text color presets',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('fqapp-526-style-');
      addTearDown(() async {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      });
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (call) async {
            if (call.method == 'getApplicationSupportDirectory') {
              return tempDir.path;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null),
      );

      final store = ReaderStyleStore.instance;
      await store.load();
      await store.restoreAll();

      final presetA = const ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
        style: ReaderConfigValues({'bgType': 0, 'bgStr': '#F3E4C2'}),
      ).withManualTextColor(const Color(0xFF1E3A2F));
      final presetB = const ReaderPreferences(
        themePreset: ReaderThemePreset.dark,
        style: ReaderConfigValues({'bgTypeNight': 0, 'bgStrNight': '#171717'}),
      ).withManualTextColor(const Color(0xFFE2C290));

      await store.create('青墨羊皮', presetA);
      final idA = store.readStyleSelect;
      await store.create('夜间琥珀', presetB);
      final idB = store.readStyleSelect;

      final selectedA = await store.select(
        idA,
        bookId: 'book-526',
        current: const ReaderPreferences(),
      );
      expect(selectedA.themePreset, ReaderThemePreset.parchment);
      expect(selectedA.effectiveBackgroundColor, const Color(0xFFF3E4C2));
      expect(selectedA.effectiveTextColor, const Color(0xFF1E3A2F));

      final selectedB = await store.select(
        idB,
        bookId: 'book-526',
        current: selectedA,
      );
      expect(selectedB.themePreset, ReaderThemePreset.dark);
      expect(selectedB.effectiveBackgroundColor, const Color(0xFF171717));
      expect(selectedB.effectiveTextColor, const Color(0xFFE2C290));

      // Export & import JSON preserves paired background + text color.
      final exported = store.exportJson(id: idA);
      expect(exported, contains('#1E3A2F'));
      expect(exported, contains('#F3E4C2'));
      await store.drainWritesForTesting();
    },
  );

  testWidgets(
    'ReaderTextColorRow selects preset swatch, warns on low contrast without blocking custom HEX apply',
    (tester) async {
      var prefs = const ReaderPreferences(themePreset: ReaderThemePreset.light);

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: ReaderTextColorRow(
                value: prefs,
                compact: true,
                onChanged: (next) => setState(() => prefs = next),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap curated preset swatch (靛青 #1F3552).
      await tester.tap(
        find.byKey(const ValueKey('reader-text-color-slateBlue')),
      );
      await tester.pumpAndSettle();
      expect(prefs.effectiveTextColor, const Color(0xFF1F3552));
      expect(
        find.byKey(const ValueKey('reader-text-color-contrast-warning')),
        findsNothing,
      );

      // Open custom color picker and enter a low-contrast light color (#DCDCDC).
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-text-color-custom')),
      );
      await tester.tap(find.byKey(const ValueKey('reader-text-color-custom')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('reader-color-picker-hex')),
        '#DCDCDC',
      );
      await tester.pumpAndSettle();

      // Low-contrast warning appears inside picker, yet Apply remains enabled.
      expect(
        find.byKey(const ValueKey('reader-color-picker-contrast-warning')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader-color-picker-apply')));
      await tester.pumpAndSettle();

      expect(prefs.effectiveTextColor, const Color(0xFFDCDCDC));
      expect(
        find.byKey(const ValueKey('reader-text-color-contrast-warning')),
        findsOneWidget,
      );

      // Reset to default clears custom color and warning.
      await tester.tap(find.byKey(const ValueKey('reader-text-color-default')));
      await tester.pumpAndSettle();
      expect(prefs.explicitTextColor, isNull);
      expect(prefs.effectiveTextColor, ReaderThemePreset.light.textColor);
      expect(
        find.byKey(const ValueKey('reader-text-color-contrast-warning')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Classic and Archive appearance sheets expose body text color picker including under e-ink override',
    (tester) async {
      for (final style in [AppThemeStyle.classic, AppThemeStyle.archive]) {
        var prefs = const ReaderPreferences(
          themePreset: ReaderThemePreset.light,
        );
        final uiStore = AppThemeStyleStore(missingStyle: style);
        await tester.pumpWidget(
          AppUiScope(
            store: uiStore,
            child: MaterialApp(
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) => ReaderAppearanceSheet(
                    initialValue: prefs,
                    onChanged: (next) => setState(() => prefs = next),
                    onPickFont: () async => null,
                    deviceAvailable: false,
                    systemBrightness: null,
                    onBrightness: (_) {},
                    onBrightnessEnd: () {},
                    onFollowSystem: () {},
                    autoTurnActive: false,
                    onAutoTurn: null,
                    einkOverride: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        if (style == AppThemeStyle.archive) {
          await tester.tap(find.text('主题'));
          await tester.pumpAndSettle();
        }

        expect(
          find.byKey(const ValueKey('reader-text-color-row')),
          findsWidgets,
        );
        await tester.tap(
          find.byKey(const ValueKey('reader-text-color-einkDark')).first,
        );
        await tester.pumpAndSettle();
        expect(prefs.explicitTextColorFor('EInk'), const Color(0xFF333333));
        expect(tester.takeException(), isNull);
      }
    },
  );

  test(
    'reader_epub.js honors forceColor override for manual body text color',
    () {
      final js = File(
        'android/app/src/main/assets/reader_epub.js',
      ).readAsStringSync();
      expect(
        js,
        contains(
          "const overrideColor = off('color') || o.forceColor === true;",
        ),
      );
      expect(
        js,
        contains("if (overrideColor) set(root, 'color', o.color || '#222');"),
      );
      expect(js, contains('else if (overrideColor)'));
    },
    skip: !File('android/app/src/main/assets/reader_epub.js').existsSync(),
  );

  testWidgets('ReaderStyleColors renders without overflow on narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(280, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var prefs = const ReaderPreferences();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(280, 600),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: ReaderStyleColors(
                value: prefs,
                onChanged: (next) => prefs = next,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-text-color-row')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
