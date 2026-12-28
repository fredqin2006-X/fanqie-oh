import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/pages/theme_editor_page.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/services/theme_package_files.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/theme_backdrop.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:fqapp/widgets/reader/settings/reader_panel_style.dart';

void main() {
  setUp(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(SharedPreferences.resetStatic);

  ThemePackage sample() => const ThemePackage(
    id: 'custom.test',
    name: '松间',
    baseStyle: AppThemeStyle.archive,
    light: ThemeColors(
      accent: Color(0xff356952),
      background: Color(0xffeef3ed),
      card: Color(0xfffafcf8),
      text: Color(0xff20372b),
      muted: Color(0xff526a5b),
    ),
    dark: ThemeColors(
      accent: Color(0xff93c9aa),
      background: Color(0xff14231b),
      card: Color(0xff213329),
      text: Color(0xffe6f0e8),
      muted: Color(0xffa2bbaa),
    ),
    radius: 14,
    extensions: {'background': {}, 'navigation': {}, 'typography': {}},
  );

  test('theme package round-trips tokens and keeps extension slots', () {
    final package = sample();
    final restored = ThemePackage.fromJson(package.toJson());

    expect(restored?.id, package.id);
    expect(restored?.name, package.name);
    expect(restored?.colors(Brightness.light).accent, package.light.accent);
    expect(restored?.radius, 14);
    expect(
      restored?.extensions.keys,
      containsAll(['background', 'navigation', 'typography']),
    );
    expect(package.contrastWarnings, isEmpty);
  });

  test(
    'phase three presentation settings round-trip and drive the app theme',
    () {
      const presentation = ThemePresentation(
        navigation: ThemeNavigationSpec(iconSet: 'rounded'),
        typography: ThemeTypographySpec(fontFamily: 'Home Serif'),
        covers: ThemeCoverSpec(shape: 'oval', overlay: true),
        effects: ThemeEffectsSpec(mode: 'aurora', gradient: true),
      );
      final package = sample().copyWith(
        extensions: presentation.mergeExtensions({
          'futureNamespace': {'keep': true},
        }),
      );
      final restored = ThemePackage.fromJson(
        jsonDecode(jsonEncode(package.toJson())),
      )!;
      final resolved = restored.presentation(Brightness.light);

      expect(resolved.navigation.iconSet, 'rounded');
      expect(resolved.typography.resolvedFontFamily, 'Home Serif');
      expect(resolved.covers.shape, 'oval');
      expect(resolved.covers.overlay, isTrue);
      expect(resolved.effects.resolvedMode, 'aurora');
      expect(restored.extensions['futureNamespace'], {'keep': true});

      final theme = AppTheme.createTheme(Brightness.light, package: restored);
      expect(theme.textTheme.bodyMedium?.fontFamily, 'Home Serif');
      expect(theme.primaryTextTheme.titleMedium?.fontFamily, 'Home Serif');
      final eink = AppTheme.createTheme(
        Brightness.light,
        package: restored,
        einkMode: true,
      );
      expect(eink.extension<ThemePresentation>(), isNull);
      expect(eink.textTheme.bodyMedium?.fontFamily, isNot('Home Serif'));
    },
  );

  testWidgets('theme backdrop renders gradients and respects reduced motion', (
    tester,
  ) async {
    Future<void> pumpEffect(String mode, {required bool reduceMotion}) async {
      final package = sample().copyWith(
        extensions: {
          'presentation': {
            'effects': {'mode': mode, 'gradient': mode != 'none'},
          },
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: AppTheme.createTheme(Brightness.light, package: package),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(400, 800),
              devicePixelRatio: 1,
              disableAnimations: reduceMotion,
            ),
            child: const Scaffold(
              body: ThemeBackdrop(child: SizedBox.expand()),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pumpEffect('gradient', reduceMotion: false);
    var layer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('theme-effects-gradient')),
    );
    expect((layer.decoration as BoxDecoration).gradient, isA<LinearGradient>());

    await pumpEffect('aurora', reduceMotion: false);
    layer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('theme-effects-gradient')),
    );
    final first =
        (layer.decoration as BoxDecoration).gradient! as RadialGradient;
    await tester.pump(const Duration(seconds: 4));
    layer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('theme-effects-gradient')),
    );
    final moving =
        (layer.decoration as BoxDecoration).gradient! as RadialGradient;
    expect(moving.center, isNot(first.center));

    await pumpEffect('aurora', reduceMotion: true);
    layer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('theme-effects-gradient')),
    );
    final still =
        (layer.decoration as BoxDecoration).gradient! as RadialGradient;
    await tester.pump(const Duration(seconds: 4));
    layer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('theme-effects-gradient')),
    );
    final reduced =
        (layer.decoration as BoxDecoration).gradient! as RadialGradient;
    expect(reduced.center, still.center);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'animated theme backdrop leaves foreground controls interactive',
    (tester) async {
      var taps = 0;
      final package = sample().copyWith(
        extensions: {
          'presentation': {
            'effects': {'mode': 'aurora', 'gradient': true},
          },
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: AppTheme.createTheme(Brightness.dark, package: package),
          home: Scaffold(
            body: ThemeBackdrop(
              child: Center(
                child: TextButton(
                  onPressed: () => taps++,
                  child: const Text('Open foreground control'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Open foreground control'));

      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );

  group('portable theme files', () {
    late Directory support;
    late ThemePackageFiles files;
    late Future<dynamic> Function(String, String, dynamic)? previousChannel;

    Uint8List imageBytes({int width = 4, int height = 3}) {
      final image = img.Image(width: width, height: height);
      image.setPixelRgba(0, 0, 40, 120, 80, 255);
      image.textData = {'source': 'private-source-image.png'};
      return img.encodePng(image);
    }

    Uint8List document(ThemePackage package) => Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'format': 'fqapp-theme',
          'version': 1,
          'package': package.toJson(),
        }),
      ),
    );

    Map<String, dynamic> embedded(Uint8List bytes) => {
      'encoding': 'base64',
      'mediaType': 'image/png',
      'data': base64Encode(bytes),
    };

    setUp(() async {
      support = await Directory.systemTemp.createTemp(
        'fqapp-theme-files-test-',
      );
      files = ThemePackageFiles(supportDirectory: () async => support);
      previousChannel = PlatformChannels.invoke;
    });

    tearDown(() async {
      PlatformChannels.invoke = previousChannel;
      await support.delete(recursive: true);
    });

    test(
      'picker, export and import bundle images through shared channels',
      () async {
        final original = imageBytes();
        final source = await File(
          '${support.path}/original.png',
        ).writeAsBytes(original);
        Uint8List? exported;
        String? filename;
        final calls = <String>[];
        PlatformChannels.invoke = (channel, method, arguments) async {
          calls.add('$channel/$method');
          if (channel == 'fqapp/reader' && method == 'pickImage') {
            expect(
              (arguments as Map)['maxBytes'],
              ThemePackageFiles.maxImageBytes,
            );
            return {'path': source.path, 'name': '原始.png'};
          }
          if (channel == 'fqapp/library_backup' && method == 'saveBackup') {
            final map = arguments as Map;
            exported = map['bytes'] as Uint8List;
            filename = map['name'] as String;
            return true;
          }
          if (channel == 'fqapp/library_backup' && method == 'openBackup') {
            expect(
              (arguments as Map)['maxBytes'],
              ThemePackageFiles.maxPackageBytes,
            );
            return exported;
          }
          fail('Unexpected channel: $channel/$method');
        };
        final background = await files.pickBackground(
          const ThemeBackgroundSpec(blur: 8, dim: .3),
        );
        expect(background?.path, isNot(source.path));
        expect(background?.blur, 8);
        expect(background?.dim, .3);
        final normalized = await File(background!.path!).readAsBytes();
        expect(img.decodePng(normalized)?.textData, isNull);
        final package = sample().copyWith(
          extensions: {
            'future': {
              'nested': [true, 42, 'preserved'],
            },
            'presentation': {
              'futureEffect': {'enabled': true},
              'dayBackground': {...background.toJson(), 'futureTint': 'moss'},
              'nightBackground': background.toJson(),
              'dock': const ThemeDockSpec(
                position: 'right',
                opacity: .7,
              ).toJson(),
              'navigation': {'iconSet': 'rounded'},
              'typography': {
                'fontFamily': 'Home Serif',
                'futureFontOptions': ['a', 'b'],
              },
              'covers': {'shape': 'oval', 'overlay': true},
              'effects': {'mode': 'aurora', 'gradient': true},
            },
          },
        );
        expect(await files.exportPackage(package), isTrue);
        expect(filename, matches(r'^fqapp-theme-[0-9]+\.json$'));
        final text = utf8.decode(exported!);
        expect(text, isNot(contains(background.path!)));
        expect(text, isNot(contains('private-source-image.png')));
        expect(text, isNot(contains('"path"')));
        final restored = (await files.importPackage())!;
        expect(restored.id, isNot(package.id));
        expect(restored.id, startsWith('custom.'));
        expect(restored.name, '松间 副本');
        expect(restored.light.accent, package.light.accent);
        expect(restored.extensions['future'], package.extensions['future']);
        final presentation = restored.extensions['presentation'] as Map;
        expect(presentation['futureEffect'], {'enabled': true});
        expect(presentation['navigation'], {'iconSet': 'rounded'});
        expect(presentation['typography'], {
          'fontFamily': 'Home Serif',
          'futureFontOptions': ['a', 'b'],
        });
        expect(presentation['covers'], {'shape': 'oval', 'overlay': true});
        expect(presentation['effects'], {'mode': 'aurora', 'gradient': true});
        expect(
          restored.presentation(Brightness.light).navigation.iconSet,
          'rounded',
        );
        expect(restored.presentation(Brightness.light).covers.shape, 'oval');
        expect(
          restored.presentation(Brightness.light).effects.resolvedMode,
          'aurora',
        );
        final day = presentation['dayBackground'] as Map;
        final night = presentation['nightBackground'] as Map;
        expect(day['futureTint'], 'moss');
        expect(day['image'], isNull);
        expect(day['path'], isNot(background.path));
        expect(day['path'], isNot(night['path']));
        expect(await File(day['path'] as String).readAsBytes(), normalized);
        expect(await source.readAsBytes(), original);
        final again = await files.decodePackage(exported!);
        expect(again.id, isNot(restored.id));
        expect(
          again.presentation(Brightness.light).dayBackground.path,
          isNot(day['path']),
        );
        expect(calls, [
          'fqapp/reader/pickImage',
          'fqapp/library_backup/saveBackup',
          'fqapp/library_backup/openBackup',
        ]);
        final store = AppThemeStyleStore();
        addTearDown(store.dispose);
        await store.load();
        expect(store.themes, isEmpty);
      },
    );

    test(
      'picker accepts byte payloads and cancellation does not create files',
      () async {
        PlatformChannels.invoke = (_, _, _) async => null;
        expect(await files.pickBackground(const ThemeBackgroundSpec()), isNull);
        expect(await files.importPackage(), isNull);
        expect(await files.exportPackage(sample()), isFalse);
        expect(await support.list().isEmpty, isTrue);
        PlatformChannels.invoke = (_, _, _) async => {
          'bytes': imageBytes().toList(),
          'name': 'a.png',
        };
        final picked = await files.pickBackground(const ThemeBackgroundSpec());
        expect(await File(picked!.path!).exists(), isTrue);
      },
    );

    test(
      'import ignores local paths and retains unknown JSON without opening it',
      () async {
        final source = await File(
          '${support.path}/not-an-image.txt',
        ).writeAsString('untouched');
        final imported = await files.decodePackage(
          document(
            sample().copyWith(
              name: List.filled(40, '松').join(),
              extensions: {
                'unknown': {'path': source.path, 'script': 'do not execute'},
                'presentation': {
                  'dayBackground': {'path': source.path, 'blur': 2, 'dim': .2},
                  'nightBackground': {'path': 123},
                },
              },
            ),
          ),
        );
        expect(imported.name.length, lessThanOrEqualTo(40));
        expect(imported.name, endsWith(' 副本'));
        expect(
          imported.presentation(Brightness.light).dayBackground.path,
          isNull,
        );
        expect(
          imported.presentation(Brightness.dark).nightBackground.path,
          isNull,
        );
        expect(imported.extensions['unknown'], {
          'path': source.path,
          'script': 'do not execute',
        });
        expect(await source.readAsString(), 'untouched');
        expect(await support.list().length, 1);
      },
    );

    test(
      'invalid second image or extension leaves no imported background files',
      () async {
        final valid = embedded(imageBytes());
        for (final presentation in [
          {
            'dayBackground': {'image': valid},
            'nightBackground': {
              'image': {...valid, 'data': 'not base64!'},
            },
          },
          {
            'dayBackground': {'blur': 25},
          },
          {
            'dayBackground': {'dim': '0.5'},
          },
          {
            'dock': {'opacity': .1},
          },
          {
            'dock': {'floating': 'yes'},
          },
          {
            'dock': {'position': 'outside'},
          },
          {
            'dock': {'bottomInset': 41},
          },
          {'dock': []},
        ]) {
          await expectLater(
            files.decodePackage(
              document(
                sample().copyWith(extensions: {'presentation': presentation}),
              ),
            ),
            throwsFormatException,
          );
        }
        expect(
          await support
              .list(recursive: true)
              .where((entry) => entry is File)
              .isEmpty,
          isTrue,
        );
      },
    );

    test(
      'rejects unsupported versions, malformed JSON and oversized resources',
      () async {
        await expectLater(
          files.decodePackage(Uint8List.fromList(utf8.encode('{broken'))),
          throwsFormatException,
        );
        final wrongVersion = jsonDecode(utf8.decode(document(sample()))) as Map;
        wrongVersion['version'] = 2;
        await expectLater(
          files.decodePackage(
            Uint8List.fromList(utf8.encode(jsonEncode(wrongVersion))),
          ),
          throwsFormatException,
        );
        await expectLater(
          files.decodePackage(Uint8List(ThemePackageFiles.maxPackageBytes + 1)),
          throwsFormatException,
        );
        await expectLater(
          ThemePackageFiles.normalizeImage(
            Uint8List(ThemePackageFiles.maxImageBytes + 1),
          ),
          throwsFormatException,
        );
        await expectLater(
          ThemePackageFiles.normalizeImage(Uint8List.fromList([1, 2, 3])),
          throwsFormatException,
        );
      },
    );

    test(
      'normalization resizes the longest edge and preserves aspect ratio',
      () async {
        final normalized = await ThemePackageFiles.normalizeImage(
          imageBytes(width: 1600, height: 800),
        );
        final image = img.decodePng(normalized)!;
        expect((image.width, image.height), (1440, 720));
        expect(image.textData, isNull);
      },
    );

    test(
      'cleanup protects retained images and files outside the owned directory',
      () async {
        PlatformChannels.invoke = (_, _, _) async => {'bytes': imageBytes()};
        final first = (await files.pickBackground(
          const ThemeBackgroundSpec(),
        ))!;
        final second = (await files.pickBackground(
          const ThemeBackgroundSpec(),
        ))!;
        final external = await File(
          '${support.path}/unrelated.png',
        ).writeAsBytes(imageBytes());
        final retained = sample().copyWith(
          extensions: {
            'presentation': {'nightBackground': first.toJson()},
          },
        );
        await files.discardDraftBackgrounds(
          [first.path, second.path, external.path],
          retainedPackages: [retained],
        );
        expect(await File(first.path!).exists(), isTrue);
        expect(await File(second.path!).exists(), isFalse);
        expect(await external.exists(), isTrue);
        await files.discardDraftBackgrounds([
          first.path,
        ], retainedPackages: const []);
        expect(await File(first.path!).exists(), isFalse);
        await expectLater(
          files.encodePackage(
            sample().copyWith(
              extensions: {
                'presentation': {
                  'dayBackground': {'path': external.path},
                },
              },
            ),
          ),
          throwsFormatException,
        );
      },
    );
  });

  test('custom theme add, select, delete and restart persistence', () async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final package = sample();

    expect(await store.savePackage(package), isTrue);
    expect(await store.selectPackage(package.id), isTrue);
    expect(store.selectedPackage?.name, '松间');
    expect(store.value, AppThemeStyle.archive);

    final restored = AppThemeStyleStore();
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.selectedPackage?.id, package.id);
    expect(
      restored.selectedPackage?.light.background,
      package.light.background,
    );

    expect(await restored.deletePackage(package.id), isTrue);
    expect(restored.selectedPackage, isNull);
    expect(restored.themes, isEmpty);
  });
  test(
    'startup builtin switch preserves saved packages and latest choice',
    () async {
      final package = sample();
      SharedPreferences.setMockInitialValues({
        AppThemeStyleStore.libraryKey: jsonEncode({
          'version': 1,
          'style': 'archive',
          'selectedId': package.id,
          'themes': [package.toJson()],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final gate = Completer<SharedPreferences>();
      final store = AppThemeStyleStore(preferences: () => gate.future);
      addTearDown(store.dispose);
      final loading = store.load();
      final switching = store.select(AppThemeStyle.minimal);
      gate.complete(prefs);
      await loading;
      expect(await switching, isTrue);
      final restored = AppThemeStyleStore();
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.themes.single.id, package.id);
      expect(restored.selectedId, isNull);
      expect(restored.value, AppThemeStyle.minimal);
    },
  );

  test('failed library read preserves disk data and permits retry', () async {
    final package = sample();
    final snapshot = jsonEncode({
      'version': 1,
      'style': 'archive',
      'selectedId': package.id,
      'themes': [package.toJson()],
    });
    SharedPreferences.setMockInitialValues({
      AppThemeStyleStore.libraryKey: snapshot,
    });
    var reads = 0;
    final store = AppThemeStyleStore(
      preferences: () async {
        if (++reads == 1) throw StateError('transient read failure');
        return SharedPreferences.getInstance();
      },
    );
    addTearDown(store.dispose);
    expect(
      await store.savePackage(package.copyWith(name: '修改后'), select: true),
      isFalse,
    );
    expect(store.themes, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(AppThemeStyleStore.libraryKey), snapshot);
    expect(
      await store.savePackage(package.copyWith(name: '修改后'), select: true),
      isTrue,
    );
    expect(store.selectedPackage?.name, '修改后');
  });

  test('failed deletion restores theme and blocks overlapping edits', () async {
    final package = sample();
    final platform = _FailLibraryWrite({
      'flutter.${AppThemeStyleStore.libraryKey}': jsonEncode({
        'version': 1,
        'style': 'archive',
        'selectedId': package.id,
        'themes': [package.toJson()],
      }),
    });
    SharedPreferencesStorePlatform.instance = platform;
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.load();
    final deleting = store.deletePackage(package.id);
    await platform.started.future;
    expect(await store.savePackage(package.copyWith(name: '修改后')), isFalse);
    platform.release.complete();
    expect(await deleting, isFalse);
    expect(store.selectedPackage?.id, package.id);
    expect(store.themes.single.name, package.name);
    expect(await store.deletePackage(package.id), isTrue);
    expect(store.themes, isEmpty);
  });

  testWidgets('reader overlay preserves custom panel radius', (tester) async {
    final package = sample().copyWith(radius: 32);
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.savePackage(package, select: true);
    final theme = AppTheme.createTheme(Brightness.light, package: package);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (_, child) => AppUiScope(store: store, child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('打开面板'),
              onPressed: () => showJellySheet<void>(
                context: context,
                builder: (context) {
                  final style = ReaderPanelStyle.of(
                    context,
                    ReaderThemePreset.light,
                  );
                  return SizedBox(
                    height: 100,
                    child: Text('圆角 ${style.tokens.panelRadius}'),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
    expect(find.text('圆角 32.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'custom colors reach home and reader themes with inherited layout',
    (tester) async {
      final package = sample();
      final theme = AppTheme.createTheme(Brightness.dark, package: package);
      expect(theme.extension<AppStyleTokens>()!.pageGutter, 24);
      expect(theme.extension<AppStyleTokens>()!.panelRadius, package.radius);
      final reader = ReaderThemePreset.light.theme(theme);
      expect(reader.colorScheme.onSurface, package.dark.text);
      expect(reader.scaffoldBackgroundColor, package.dark.background);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) {
              expect(HomePalette.of(context).canvas, package.dark.background);
              expect(HomePalette.accentOf(context), package.dark.accent);
              return const SizedBox();
            },
          ),
        ),
      );
      final eink = AppTheme.createTheme(
        Brightness.dark,
        package: package,
        einkMode: true,
      );
      expect(eink.extension<ThemeColors>(), isNull);
      expect(eink.colorScheme.onSurface, Colors.black);
    },
  );

  testWidgets('editor saves a low contrast theme after warning and pops', (
    tester,
  ) async {
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('主题库')),
      ),
    );
    final package = sample().copyWith(
      light: sample().light.copyWith(text: sample().light.background),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => ThemeEditorPage(
          store: store,
          baseStyle: package.baseStyle,
          package: package,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('theme-name')), '低对比度');
    await tester.tap(find.byKey(const ValueKey('theme-save')));
    await tester.pumpAndSettle();
    expect(find.text('文字对比度偏低'), findsOneWidget);
    expect(store.themes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('theme-contrast-continue')));
    await tester.pumpAndSettle();
    expect(find.byType(ThemeEditorPage), findsNothing);
    expect(store.selectedPackage!.name, '低对比度');
    expect(tester.takeException(), isNull);
  });

  testWidgets('editor saves navigation, font, cover and effect choices', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = AppThemeStyleStore();
    addTearDown(store.dispose);
    await store.load();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('主题库')),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ThemeEditorPage(store: store, baseStyle: AppThemeStyle.classic),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-section-background')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('theme-section-background')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-background-effect')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('渐变'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('渐变'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-section-other')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('theme-section-other')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-navigation-icons')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('实心'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-interface-font')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('theme-interface-font')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('等宽字体').last);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('theme-cover-shape')),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('方形'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('封面标题渐变遮罩'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('封面标题渐变遮罩'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('theme-save')));
    await tester.pumpAndSettle();
    if (find.text('文字对比度偏低').evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('theme-contrast-continue')));
      await tester.pumpAndSettle();
    }

    final saved = store.selectedPackage!;
    final presentation = saved.presentation(Brightness.light);
    expect(presentation.navigation.iconSet, 'filled');
    expect(presentation.typography.fontFamily, 'monospace');
    expect(presentation.covers.shape, 'square');
    expect(presentation.covers.overlay, isTrue);
    expect(presentation.effects.resolvedMode, 'gradient');
    expect(tester.takeException(), isNull);
  });

  testWidgets('aurora backdrop stops animating when backgrounded or covered', (
    tester,
  ) async {
    const colors = ThemeColors(
      accent: Color(0xff356952),
      background: Color(0xffeef3ed),
      card: Color(0xfffafcf8),
      text: Color(0xff20372b),
      muted: Color(0xff526a5b),
    );
    const presentation = ThemePresentation(
      effects: ThemeEffectsSpec(mode: 'aurora', gradient: true),
    );
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(
          body: ThemeBackdrop(
            presentation: presentation,
            colors: colors,
            brightness: Brightness.light,
            child: Center(child: Text('动态背景页')),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final initialGradient =
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('theme-effects-gradient')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    await tester.pump(const Duration(seconds: 2));
    final runningGradient =
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('theme-effects-gradient')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    expect(runningGradient, isNot(equals(initialGradient)));

    // App backgrounded -> animation stops.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final pausedGradient =
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('theme-effects-gradient')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    await tester.pump(const Duration(seconds: 2));
    final stillPausedGradient =
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('theme-effects-gradient')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    expect(stillPausedGradient, equals(pausedGradient));

    // Resumed -> animation runs again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    final resumedGradient =
        (tester
                    .widget<DecoratedBox>(
                      find.byKey(const ValueKey('theme-effects-gradient')),
                    )
                    .decoration
                as BoxDecoration)
            .gradient;
    expect(resumedGradient, isNot(equals(stillPausedGradient)));

    // Covered by another opaque route -> TickerMode disables and stops.
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('覆盖页')),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets(
    'low contrast warning shows day/night and jumps to color editor',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppThemeStyleStore();
      final lowContrast = ThemePackage(
        id: 'custom.low',
        name: '低对比度测试',
        baseStyle: AppThemeStyle.classic,
        radius: 12,
        light: const ThemeColors(
          accent: Color(0xff356952),
          background: Color(0xfff5f5f5),
          card: Color(0xffffffff),
          text: Color(0xffdddddd),
          muted: Color(0xff526a5b),
        ),
        dark: const ThemeColors(
          accent: Color(0xff93c9aa),
          background: Color(0xff14231b),
          card: Color(0xff213329),
          text: Color(0xffe6f0e8),
          muted: Color(0xffa2bbaa),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ThemeEditorPage(
            store: store,
            baseStyle: AppThemeStyle.classic,
            package: lowContrast,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('theme-save')));
      await tester.pumpAndSettle();
      expect(find.text('文字对比度偏低'), findsOneWidget);
      expect(find.textContaining('白天 · 背景与正文'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('theme-contrast-jump-0')));
      await tester.pumpAndSettle();
      expect(find.text('编辑正文'), findsOneWidget);
    },
  );
}

class _FailLibraryWrite extends InMemorySharedPreferencesStore {
  _FailLibraryWrite(super.data) : super.withData();
  final started = Completer<void>();
  final release = Completer<void>();
  bool failed = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (!failed) {
      failed = true;
      started.complete();
      await release.future;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}
