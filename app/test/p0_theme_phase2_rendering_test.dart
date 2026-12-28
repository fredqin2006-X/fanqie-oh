import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/search_discovery.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/search_page.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/pages/shuqi_detail_page.dart';
import 'package:fqapp/services/ai_reading/ai_controller.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/services/theme_package_files.dart';
import 'package:fqapp/widgets/app_ui/app_ui_scope.dart';
import 'package:fqapp/widgets/desktop_chapter_sidebar.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:fqapp/widgets/player/story_player_panel.dart';
import 'package:fqapp/widgets/reader/reader_directory_sheet.dart';
import 'package:fqapp/widgets/reader/settings/reader_settings_widgets.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';
import 'package:fqapp/widgets/wenku/wenku_overlay.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _samplePng({int r = 50, int g = 110, int b = 140}) {
  final image = img.Image(width: 16, height: 16);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _sampleFont() =>
    Uint8List.fromList([0x00, 0x01, 0x00, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);

ThemePackage _packageWithContainers({
  required AppThemeStyle baseStyle,
  required String bgPath,
  String? defaultCoverPath,
  List<String> albumPaths = const [],
  bool rotateAlbum = false,
}) {
  final presentation = ThemePresentation(
    covers: ThemeCoverSpec(
      defaultCoverPath: defaultCoverPath,
      albumPaths: albumPaths,
      rotateAlbum: rotateAlbum,
    ),
    containers: ThemeContainersSpec(
      detail: ThemeContainerBackgroundSpec(
        path: bgPath,
        opacity: 0.75,
        glassBlur: 10,
      ),
      panel: ThemeContainerBackgroundSpec(
        path: bgPath,
        opacity: 0.75,
        glassBlur: 10,
      ),
      search: ThemeContainerBackgroundSpec(
        path: bgPath,
        opacity: 0.75,
        glassBlur: 10,
      ),
      drawer: ThemeContainerBackgroundSpec(
        path: bgPath,
        opacity: 0.75,
        glassBlur: 10,
      ),
    ),
  );
  return ThemePackage(
    id: 'custom.p0.containers',
    name: '二期接线测试',
    baseStyle: baseStyle,
    light: ThemeColors.fromSeed(
      seed: const Color(0xFF3E6A72),
      brightness: Brightness.light,
    ),
    dark: ThemeColors.fromSeed(
      seed: const Color(0xFF3E6A72),
      brightness: Brightness.dark,
    ),
    radius: 16,
    extensions: presentation.mergeExtensions({}),
  );
}

Widget _appHost({
  required AppThemeStyle style,
  required ThemePackage? package,
  required Widget home,
  bool eink = false,
}) {
  final store = AppThemeStyleStore(missingStyle: style);
  return AppUiScope(
    store: store,
    child: MaterialApp(
      theme: AppTheme.createTheme(
        Brightness.light,
        einkMode: eink,
        style: style,
        package: package,
      ),
      home: home,
    ),
  );
}

void main() {
  late Directory tempDir;
  late ThemePackageFiles files;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    tempDir = await Directory.systemTemp.createTemp('p0-theme-phase2-');
    files = ThemePackageFiles(supportDirectory: () async => tempDir);
  });

  tearDown(() async {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'default ThemeContainerBackgroundSpec is uncustomized for legacy compatibility',
    () {
      const untouched = ThemeContainerBackgroundSpec();
      expect(untouched.opacity, 1.0);
      expect(untouched.hasCustomization, isFalse);
      expect(const ThemeContainersSpec().toJson(), isEmpty);
    },
  );

  test(
    'mergeExtensions clears removed phase 2 fields while preserving unknown keys',
    () {
      final initial =
          const ThemePresentation(
            covers: ThemeCoverSpec(
              defaultCoverPath: '/tmp/a.png',
              albumPaths: ['/tmp/b.png'],
              rotateAlbum: true,
            ),
            navigation: ThemeNavigationSpec(
              customIcons: {'home': '/tmp/h.png'},
              launcherIcon: 'study',
            ),
            typography: ThemeTypographySpec(
              customFontPath: '/tmp/f.ttf',
              customFontFamily: 'theme-font-1234',
            ),
            containers: ThemeContainersSpec(
              detail: ThemeContainerBackgroundSpec(
                path: '/tmp/d.png',
                opacity: 0.8,
                glassBlur: 8,
              ),
            ),
          ).mergeExtensions({
            'futureRoot': 1,
            'presentation': {
              'futureKey': 'keep',
              'covers': {'futureCover': true},
              'navigation': {'futureNav': 'ok'},
              'typography': {'futureTypo': 7},
            },
          });

      final cleared = const ThemePresentation().mergeExtensions(initial);
      final pres = cleared['presentation'] as Map<String, dynamic>;
      expect(cleared['futureRoot'], 1);
      expect(pres['futureKey'], 'keep');
      expect((pres['covers'] as Map)['futureCover'], isTrue);
      expect((pres['covers'] as Map).containsKey('defaultCoverPath'), isFalse);
      expect((pres['covers'] as Map).containsKey('albumPaths'), isFalse);
      expect((pres['navigation'] as Map)['futureNav'], 'ok');
      expect((pres['navigation'] as Map).containsKey('customIcons'), isFalse);
      expect((pres['typography'] as Map)['futureTypo'], 7);
      expect(
        (pres['typography'] as Map).containsKey('customFontPath'),
        isFalse,
      );
      expect(pres.containsKey('containers'), isFalse);
    },
  );

  test(
    'native fqapp-theme JSON embeds and round-trips all phase 2 images and font without leaking paths',
    () async {
      final bgDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}theme-backgrounds',
      );
      await bgDir.create(recursive: true);

      Future<String> writePng(String hex, {int r = 40}) async {
        final f = File('${bgDir.path}${Platform.pathSeparator}theme-$hex.png');
        await f.writeAsBytes(_samplePng(r: r));
        return f.path;
      }

      final dayBg = await writePng('00000000000000000000000000000001', r: 20);
      final defaultCover = await writePng(
        '00000000000000000000000000000002',
        r: 60,
      );
      final album1 = await writePng('00000000000000000000000000000003', r: 90);
      final album2 = await writePng('00000000000000000000000000000004', r: 120);
      final detailBg = await writePng(
        '00000000000000000000000000000005',
        r: 150,
      );
      final panelBg = await writePng(
        '00000000000000000000000000000006',
        r: 170,
      );
      final searchBg = await writePng(
        '00000000000000000000000000000007',
        r: 190,
      );
      final drawerBg = await writePng(
        '00000000000000000000000000000008',
        r: 210,
      );
      final homeIcon = await writePng(
        '00000000000000000000000000000009',
        r: 230,
      );
      final fontFile = File(
        '${bgDir.path}${Platform.pathSeparator}theme-font-0000000000000000000000000000000a.ttf',
      );
      await fontFile.writeAsBytes(_sampleFont());

      final presentation = ThemePresentation(
        dayBackground: ThemeBackgroundSpec(path: dayBg, blur: 4, dim: 0.2),
        covers: ThemeCoverSpec(
          shape: 'rounded',
          overlay: true,
          defaultCoverPath: defaultCover,
          albumPaths: [album1, album2],
          rotateAlbum: true,
        ),
        containers: ThemeContainersSpec(
          detail: ThemeContainerBackgroundSpec(
            path: detailBg,
            opacity: 0.78,
            glassBlur: 12,
          ),
          panel: ThemeContainerBackgroundSpec(
            path: panelBg,
            opacity: 0.80,
            glassBlur: 8,
          ),
          search: ThemeContainerBackgroundSpec(
            path: searchBg,
            opacity: 0.82,
            glassBlur: 6,
          ),
          drawer: ThemeContainerBackgroundSpec(
            path: drawerBg,
            opacity: 0.76,
            glassBlur: 10,
          ),
        ),
        navigation: ThemeNavigationSpec(
          iconSet: 'rounded',
          customIcons: {'home': homeIcon},
          launcherIcon: 'study',
        ),
        typography: ThemeTypographySpec(
          fontFamily: 'Home Serif',
          customFontPath: fontFile.path,
          customFontFamily: 'theme-font-000000000000',
        ),
      );
      final original = ThemePackage(
        id: 'custom.json.phase2',
        name: '自有JSON二期测试',
        baseStyle: AppThemeStyle.classic,
        light: ThemeColors.fromSeed(
          seed: const Color(0xFF3E6A72),
          brightness: Brightness.light,
        ),
        dark: ThemeColors.fromSeed(
          seed: const Color(0xFF3E6A72),
          brightness: Brightness.dark,
        ),
        radius: 16,
        extensions: presentation.mergeExtensions({
          'futureTag': 'preserved',
          'presentation': {'futureOption': 99},
        }),
      );

      final encodedBytes = await files.encodePackage(original);
      final encodedText = utf8.decode(encodedBytes);
      // Zero device-local paths may leak into exported JSON.
      for (final leakedPath in [
        dayBg,
        defaultCover,
        album1,
        album2,
        detailBg,
        panelBg,
        searchBg,
        drawerBg,
        homeIcon,
        fontFile.path,
      ]) {
        expect(encodedText, isNot(contains(leakedPath)));
      }
      expect(encodedText, contains('"defaultCoverImage"'));
      expect(encodedText, contains('"albumImages"'));
      expect(encodedText, contains('"customIconImages"'));
      expect(encodedText, contains('"customFont"'));

      final restored = await files.decodePackage(encodedBytes);
      expect(restored.extensions['futureTag'], 'preserved');
      final pres = restored.presentation(Brightness.light);
      expect(pres.dayBackground.path, isNotNull);
      expect(File(pres.dayBackground.path!).existsSync(), isTrue);
      expect(pres.covers.defaultCoverPath, isNotNull);
      expect(File(pres.covers.defaultCoverPath!).existsSync(), isTrue);
      expect(pres.covers.albumPaths.length, 2);
      expect(pres.covers.rotateAlbum, isTrue);
      for (final slot in ThemeContainersSpec.slots) {
        final spec = pres.containers.forSlot(slot);
        expect(spec.path, isNotNull, reason: 'slot $slot path');
        expect(File(spec.path!).existsSync(), isTrue);
        expect(spec.glassBlur, greaterThan(0));
      }
      expect(pres.navigation.customIcons['home'], isNotNull);
      expect(File(pres.navigation.customIcons['home']!).existsSync(), isTrue);
      expect(pres.navigation.launcherIcon, 'study');
      expect(pres.typography.customFontPath, isNotNull);
      expect(File(pres.typography.customFontPath!).existsSync(), isTrue);
      expect(pres.typography.customFontFamily, startsWith('theme-font-'));
    },
  );

  test(
    'native JSON import rolls back created files when embedded font is invalid',
    () async {
      final invalidJson = jsonEncode({
        'format': 'fqapp-theme',
        'version': 1,
        'package': {
          'version': 1,
          'id': 'custom.badfont',
          'name': '坏字体JSON',
          'baseStyle': 'classic',
          'tokens': {
            'light': ThemeColors.fromSeed(
              seed: const Color(0xFF3E6A72),
              brightness: Brightness.light,
            ).toJson(),
            'dark': ThemeColors.fromSeed(
              seed: const Color(0xFF3E6A72),
              brightness: Brightness.dark,
            ).toJson(),
            'radius': 16,
          },
          'extensions': {
            'presentation': {
              'covers': {
                'defaultCoverImage': {
                  'encoding': 'base64',
                  'mediaType': 'image/png',
                  'data': base64Encode(_samplePng()),
                },
              },
              'typography': {
                'fontFamily': 'system',
                'customFont': {
                  'encoding': 'base64',
                  'mediaType': 'font/ttf',
                  'data': base64Encode(utf8.encode('not-a-valid-font')),
                },
              },
            },
          },
        },
      });
      await expectLater(
        () => files.decodePackage(Uint8List.fromList(utf8.encode(invalidJson))),
        throwsFormatException,
      );
      final bgDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}theme-backgrounds',
      );
      if (await bgDir.exists()) {
        expect(await bgDir.list().toList(), isEmpty);
      }
    },
  );

  testWidgets(
    'ShelfCoverImage consumes defaultCoverPath and rotating albumPaths and bypasses e-ink',
    (tester) async {
      final albumA = File('${tempDir.path}/albumA.png')
        ..writeAsBytesSync(_samplePng(r: 200, g: 50, b: 50));
      final albumB = File('${tempDir.path}/albumB.png')
        ..writeAsBytesSync(_samplePng(r: 50, g: 50, b: 200));
      final defaultCover = File('${tempDir.path}/default.png')
        ..writeAsBytesSync(_samplePng(r: 50, g: 200, b: 50));

      final pkg = _packageWithContainers(
        baseStyle: AppThemeStyle.classic,
        bgPath: defaultCover.path,
        defaultCoverPath: defaultCover.path,
        albumPaths: [albumA.path, albumB.path],
        rotateAlbum: true,
      );
      final book1 = MediaItem(
        id: 'book-alpha',
        title: '无封面书A',
        cover: '',
        author: '作者',
        badge: '',
        ep: '',
        kind: 'book',
      );

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: Scaffold(
            body: ShelfCoverImage(item: book1, width: 100, height: 140),
          ),
        ),
      );
      final coverImg = tester.widget<Image>(
        find.byKey(const ValueKey('theme-shelf-cover')),
      );
      final rawProvider = coverImg.image is ResizeImage
          ? (coverImg.image as ResizeImage).imageProvider
          : coverImg.image;
      expect(rawProvider, isA<FileImage>());
      final expectedPath = pkg
          .presentation(Brightness.light)
          .covers
          .resolveCoverPath('book:book-alpha');
      expect((rawProvider as FileImage).file.path, expectedPath);

      // E-ink mode must bypass cover album & default cover completely.
      einkModeNotifier.value = true;
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          eink: true,
          home: Scaffold(
            body: ShelfCoverImage(item: book1, width: 100, height: 140),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('theme-shelf-cover')), findsNothing);
      expect(find.byType(ShelfCoverFallback), findsOneWidget);
    },
  );

  testWidgets(
    'ThemeContainerSurface renders on detail, panel, search and drawer and bypasses e-ink',
    (tester) async {
      final bgFile = File('${tempDir.path}/container_bg.png')
        ..writeAsBytesSync(_samplePng(r: 80, g: 120, b: 160));
      final pkg = _packageWithContainers(
        baseStyle: AppThemeStyle.classic,
        bgPath: bgFile.path,
      );

      // 1. Detail slot (DetailPage classic + ShuqiDetailPage + SeriesDetailPage)
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: DetailPage(
            item: MediaItem(
              id: 'b1',
              title: '详情测试书',
              cover: '',
              author: '作者',
              badge: '',
              ep: '',
              kind: 'book',
            ),
            detailLoader: (_, {String tab = ''}) async =>
                throw StateError('offline'),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('theme-container-bg-detail')), findsOne);
      expect(
        find.byKey(const ValueKey('theme-container-glass-detail')),
        findsOne,
      );

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: ShuqiDetailPage(
            bookId: 'sq1',
            initialTitle: '书旗测试',
            bookLoader: (_) async => <String, dynamic>{},
            tocLoader: (_) async => <String, dynamic>{},
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('theme-container-bg-detail')), findsOne);

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: SeriesDetailPage(
            seriesId: 's1',
            title: '短剧详情测试',
            initialDetail: const SeriesDetail(seriesId: 's1', title: '短剧详情测试'),
            seriesLoader: (_) async =>
                const SeriesDetail(seriesId: 's1', title: '短剧详情测试'),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('theme-container-bg-detail')), findsOne);

      // 2. Panel slot (HomeSheetFrame, ReaderSettingsSheetFrame, showJellySheet)
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: const Scaffold(
            body: HomeSheetFrame(title: '面板测试', children: [Text('内容')]),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('theme-container-bg-panel')), findsOne);
      expect(
        find.byKey(const ValueKey('theme-container-glass-panel')),
        findsOne,
      );

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: const Scaffold(
            body: ReaderSettingsSheetFrame(
              preset: ReaderThemePreset.light,
              title: '阅读面板',
              closeTooltip: '关闭',
              scrollKey: ValueKey('test-reader-sheet'),
              children: [Text('条目')],
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('theme-container-bg-panel')), findsOne);

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showJellySheet<void>(
                  context: context,
                  builder: (_) => const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('浮层内容'),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('theme-container-bg-panel')), findsOne);

      // 3. Search slot (SearchPage classic)
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: SearchPage(hotSearchLoader: () async => const HotSearch()),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('theme-container-bg-search')), findsOne);
      expect(
        find.byKey(const ValueKey('theme-container-glass-search')),
        findsOne,
      );

      // 4. Drawer slot (ReaderDirectorySheet, DesktopChapterSidebar, StoryEpisodeDrawer)
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: ReaderDirectorySheet(
            bookId: 'b1',
            title: '目录测试',
            chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
            currentIndex: 0,
            cachedIds: const <String>{},
            aiStatuses: const [],
            aiController: AiReadingController.instance,
            preset: ReaderThemePreset.light,
            onChapterSelected: (_) {},
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('theme-container-bg-drawer')), findsOne);
      expect(
        find.byKey(const ValueKey('theme-container-glass-drawer')),
        findsOne,
      );

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: Scaffold(
            body: DesktopChapterSidebar(
              chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '正文')],
              currentIndex: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('theme-container-bg-drawer')), findsOne);

      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          home: Scaffold(
            body: StoryEpisodeDrawer(
              episodes: [Chapter(itemId: 'e1', title: '第1集', volumeName: '')],
              currentIndex: 0,
              playingIndex: 0,
              watched: const <int>{},
              playing: false,
              onSelectEpisode: (_) {},
              onClose: () {},
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('theme-container-bg-drawer')), findsOne);

      // E-ink bypass: ZERO container bg/glass rendered across slots.
      einkModeNotifier.value = true;
      await tester.pumpWidget(
        _appHost(
          style: AppThemeStyle.classic,
          package: pkg,
          eink: true,
          home: const Scaffold(
            body: HomeSheetFrame(title: '墨水屏面板', children: [Text('内容')]),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('theme-container-bg-panel')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('theme-container-glass-panel')),
        findsNothing,
      );
    },
  );
}
