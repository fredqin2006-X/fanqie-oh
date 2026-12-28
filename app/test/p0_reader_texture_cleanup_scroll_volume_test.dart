import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_background_textures.dart';
import 'package:fqapp/services/reader_config_values.dart';
import 'package:fqapp/services/reader_menu_settings.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/reader/reader_appearance_sheet.dart';
import 'package:fqapp/widgets/reader/reader_more_config_sheet.dart';
import 'package:fqapp/widgets/reader/reader_menu_settings_sheet.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/volume-key'),
          null,
        );
  });

  test(
    'built-in texture catalog covers all 20 bundled files and legacy aliases',
    () {
      expect(ReaderBackgroundTextures.all.length, 20);
      for (final texture in ReaderBackgroundTextures.all) {
        expect(
          File(texture.assetPath).existsSync(),
          isTrue,
          reason: 'Missing bundled texture asset: ${texture.assetPath}',
        );
        expect(
          ReaderBackgroundTextures.resolveAssetPath(texture.fileName),
          texture.assetPath,
        );
        expect(
          ReaderBackgroundTextures.resolveAssetPath(texture.assetPath),
          texture.assetPath,
        );
      }
      expect(
        ReaderBackgroundTextures.resolveAssetPath('暖色渐变.png'),
        'assets/reader/backgrounds/暖色渐变.webp',
      );
      expect(
        ReaderBackgroundTextures.resolveAssetPath('竹影之韵.png'),
        'assets/reader/backgrounds/竹影之韵.webp',
      );
      expect(ReaderBackgroundTextures.resolveAssetPath('missing.jpg'), isNull);
    },
  );

  test(
    'ReaderMenuSettings removes dead shells and migrates legacy prefs safely',
    () {
      expect(
        ReaderMenuSettings.defaults.containsKey('autoChangeSource'),
        isFalse,
      );
      expect(
        (ReaderMenuSettings.defaults['textSelectionActionOrder'] as List),
        isNot(contains('dictionary')),
      );

      // Loading legacy JSON containing old dead keys must not throw and strips them.
      final migrated = ReaderMenuSettings.fromJson({
        'autoChangeSource': false,
        'textSelectionActionOrder': ['copy', 'dictionary', 'share'],
        'textSelectionDisabledActions': ['dictionary', 'edit'],
      });
      expect(migrated.toJson().containsKey('autoChangeSource'), isFalse);
      expect(
        migrated.strings('textSelectionActionOrder'),
        isNot(contains('dictionary')),
      );
      expect(
        migrated.strings('textSelectionDisabledActions'),
        isNot(contains('dictionary')),
      );
      expect(
        migrated.strings('textSelectionDisabledActions'),
        contains('edit'),
      );
    },
  );

  testWidgets(
    'dead shells autoChangeSource and dictionary are absent from UI',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () => showReaderMoreConfigSheet(
                      context: context,
                      preset: ReaderThemePreset.light,
                      settings: const ReaderMenuSettings(),
                      onChanged: (_) {},
                      onToolSelected: (_) {},
                      onPageTurning: () {},
                    ),
                    child: const Text('more'),
                  ),
                  TextButton(
                    onPressed: () => showReaderFloatingSettingsSheet(
                      context: context,
                      preset: ReaderThemePreset.light,
                      settings: const ReaderMenuSettings(),
                      onChanged: (_) {},
                      style: const ReaderConfigValues(),
                      onStyleChanged: (_) {},
                    ),
                    child: const Text('floating'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('more'));
      await tester.pumpAndSettle();
      expect(find.text('自动换源'), findsNothing);
      Navigator.of(tester.element(find.text('更多设置'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('floating'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('选中文字工具栏'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('字典'), findsNothing);
    },
  );

  testWidgets(
    'built-in texture gallery selects texture, renders in ReaderPage, and bypasses e-ink',
    (tester) async {
      ReaderPreferences current = const ReaderPreferences(
        themePreset: ReaderThemePreset.light,
      );
      await tester.pumpWidget(
        AppUiScope(
          store: AppThemeStyleStore(missingStyle: AppThemeStyle.classic),
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showReaderSettingsSheet(
                    context: context,
                    initialValue: current,
                    onChanged: (next) => current = next,
                    onPickFont: () async => null,
                    deviceAvailable: false,
                    systemBrightness: 0.5,
                    onBrightness: (_) {},
                    onBrightnessEnd: () {},
                    onFollowSystem: () {},
                    autoTurnActive: false,
                    onAutoTurn: () {},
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

      expect(find.byKey(const ValueKey('reader-texture-gallery')), findsOne);
      await tester.tap(find.byKey(const ValueKey('reader-texture-羊皮纸1.jpg')));
      await tester.pumpAndSettle();
      expect(current.style.integer('bgType'), 1);
      expect(current.style.text('bgStr'), '羊皮纸1.jpg');

      // Render ReaderPage with that built-in texture preference.
      final prefsWithTexture = ReaderPreferences(
        themePreset: ReaderThemePreset.parchment,
        style: const ReaderConfigValues({'bgType': 1, 'bgStr': '羊皮纸1.jpg'}),
      );
      expect(prefsWithTexture.activeBackgroundType, 1);
      expect(prefsWithTexture.activeBackgroundPath, '羊皮纸1.jpg');

      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await prefsWithTexture.save();

      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ReaderPage(
            bookId: 'texture-test',
            title: '纹理测试',
            chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
            startIndex: 0,
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
            chapterLoader: (_) async => '测试正文内容。' * 20,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      expect(
        find.byKey(
          const ValueKey(
            'reader-texture-background-assets/reader/backgrounds/羊皮纸1.jpg',
          ),
        ),
        findsOneWidget,
      );

      // E-ink bypass: built-in texture must not render when e-ink mode is on.
      einkModeNotifier.value = true;
      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ReaderPage(
            bookId: 'texture-test-eink',
            title: '墨水屏纹理绕过',
            chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
            startIndex: 0,
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
            chapterLoader: (_) async => '测试正文内容。' * 20,
          ),
        ),
      );
      await pumpReaderAndSettle(tester);
      expect(
        find.byKey(
          const ValueKey(
            'reader-texture-background-assets/reader/backgrounds/羊皮纸1.jpg',
          ),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'scroll mode enables VolumeKeyService and turns pages via volume keys',
    (tester) async {
      final enabledCalls = <bool>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('fqapp/volume-key'), (
            call,
          ) async {
            if (call.method == 'setEnabled') {
              final args = call.arguments as Map;
              enabledCalls.add(args['enabled'] == true);
            }
            return null;
          });

      SharedPreferences.setMockInitialValues({
        'reader_page_mode': 'scroll',
        'reader_volume_key_turn': true,
      });
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await pumpReaderWidget(
        tester,
        MaterialApp(
          home: ReaderPage(
            bookId: 'scroll-vol-test',
            title: '滚动音量键测试',
            chapters: [
              Chapter(itemId: 'c1', title: '第一章', volumeName: '正文'),
              Chapter(itemId: 'c2', title: '第二章', volumeName: '正文'),
            ],
            startIndex: 0,
            readerStore: MemoryReaderStore(),
            chapterCache: MemoryChapterCache(),
            chapterLoader: (_) async => List.generate(
              80,
              (i) => '第 $i 段。这是用于验证滚动模式音量键翻页的长段测试正文内容。',
            ).join('\n\n'),
          ),
        ),
      );
      await pumpReaderAndSettle(tester);

      // Native volume key interception must be enabled in scroll mode!
      expect(enabledCalls, isNotEmpty);
      expect(enabledCalls.last, isTrue);

      ScrollableState scrollState() =>
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      final initialOffset = scrollState().position.pixels;

      Future<void> sendVolumeKey(int direction) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              'fqapp/volume-key',
              const StandardMethodCodec().encodeMethodCall(
                MethodCall('volumeKey', direction),
              ),
              (_) {},
            );
      }

      // Volume down (+1) scrolls forward by ~86% of viewport.
      await sendVolumeKey(1);
      await tester.pumpAndSettle();
      final afterDown = scrollState().position.pixels;
      expect(afterDown, greaterThan(initialOffset + 300));

      // Volume up (-1) scrolls back toward initial offset.
      await sendVolumeKey(-1);
      await tester.pumpAndSettle();
      final afterUp = scrollState().position.pixels;
      expect(afterUp, lessThan(afterDown - 200));
    },
  );
}
