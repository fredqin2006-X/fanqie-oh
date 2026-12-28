import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/services/classic_shelf_header_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/fakes.dart';

const _captureDirectory = String.fromEnvironment('SHELF_CAPTURE_DIR');
const _previewFont = String.fromEnvironment('SHELF_PREVIEW_FONT');
const _boundaryKey = Key('shelf-overlay-preview');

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
  late Directory directory;

  setUp(() async {
    setSingleChapterPrefs({'shelfLayout': 'list'});
    ShelfViewStore.instance.resetForTest();
    ClassicShelfLayout.instance.resetForTest();
    ClassicShelfHeaderPreferences.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp('shelf-overlay-visual-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await ShelfGroupStore.instance.init();
    for (final (index, title) in [
      '山海之间',
      '长夜星河',
      '人间烟火',
      '风起时',
      '纸上春秋',
      '远山来信',
    ].indexed) {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'preview-$index',
          title: title,
          cover: '',
          author: '示例作者',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
    }
  });

  tearDown(() async {
    await ClassicShelfLayout.instance.whenIdle();
    await ShelfViewStore.instance.whenIdle();
    await ShelfGroupStore.instance.whenIdle();
    await Hive.close();
    await directory.delete(recursive: true);
    ClassicShelfLayout.instance.resetForTest();
    ClassicShelfHeaderPreferences.instance.resetForTest();
    ShelfViewStore.instance.resetForTest();
  });

  Future<void> pumpShelf(
    WidgetTester tester, {
    required bool classic,
    required bool dark,
    ClassicShelfHeaderStyle headerStyle = ClassicShelfHeaderStyle.minimal,
  }) async {
    await ClassicShelfHeaderPreferences.instance.setStyle(headerStyle);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await _loadFonts(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.createTheme(
            dark ? Brightness.dark : Brightness.light,
            style: classic ? AppThemeStyle.classic : AppThemeStyle.archive,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(size: const Size(390, 844), disableAnimations: true),
            child: child!,
          ),
          home: LibraryPage(cacheStore: MemoryChapterCache()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final classic in [true, false]) {
    final style = classic ? 'classic' : 'archive';
    for (final dark in [false, true]) {
      final appearance = dark ? 'dark' : 'light';
      testWidgets('$style category sheet ($appearance) renders from shelf', (
        tester,
      ) async {
        await pumpShelf(tester, classic: classic, dark: dark);
        await tester.tap(
          find.byKey(Key(classic ? 'shelf-group-chip' : 'shelf-category')),
        );
        await tester.pumpAndSettle();
        expect(find.text('书籍分类'), findsOneWidget);
        expect(find.text('新建分类'), findsOneWidget);
        final firstLabel = tester.getRect(find.text('全部书籍').last);
        for (final label in ['未分类', '按作者分类']) {
          expect(tester.getRect(find.text(label)).left, firstLabel.left);
        }
        final allRowFinder = find.byKey(
          const ValueKey('shelf-category-option-_all'),
        );
        final allRow = tester.getRect(allRowFinder);
        final unfiledRow = tester.getRect(
          find.byKey(const ValueKey('shelf-category-option-_unfiled')),
        );
        expect(allRow.height, 48);
        expect(unfiledRow.height, 48);
        expect(unfiledRow.top - allRow.top, 50);
        expect(firstLabel.left - allRow.left, 16);
        final categoryCheck = tester.getRect(
          find.descendant(
            of: allRowFinder,
            matching: find.byIcon(CupertinoIcons.check_mark),
          ),
        );
        expect(categoryCheck.left, greaterThan(firstLabel.right));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('shelf-category-create')),
            matching: find.byIcon(CupertinoIcons.plus),
          ),
          findsOneWidget,
        );
        expect(
          tester.getRect(find.byKey(const ValueKey('glass-sheet-drag'))).height,
          lessThan(360),
        );
        expect(tester.takeException(), isNull);
        await _capture(tester, '$style-categories-$appearance');
      });
    }
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('classic layout menu ($appearance) renders from shelf', (
      tester,
    ) async {
      await pumpShelf(tester, classic: true, dark: dark);
      await tester.tap(find.byKey(const Key('shelf-layout-picker')));
      await tester.pumpAndSettle();
      for (final segment in ['grid', 'double', 'list']) {
        expect(find.byKey(Key('shelf-layout-$segment')), findsOneWidget);
      }
      final layoutItems = [
        for (final segment in ['grid', 'double', 'list'])
          find.byKey(Key('shelf-layout-$segment')),
      ];
      final iconLefts = [
        for (final item in layoutItems)
          tester
              .getRect(
                find.descendant(of: item, matching: find.byType(Icon)).first,
              )
              .left,
      ];
      final labelLefts = [
        for (final label in ['宫格', '双列', '列表'])
          tester
              .getRect(
                find.descendant(
                  of: layoutItems[['宫格', '双列', '列表'].indexOf(label)],
                  matching: find.text(label),
                ),
              )
              .left,
      ];
      expect(iconLefts[1], iconLefts[0]);
      expect(iconLefts[2], iconLefts[0]);
      expect(labelLefts[1], labelLefts[0]);
      expect(labelLefts[2], labelLefts[0]);
      for (final label in ['宫格', '双列', '列表']) {
        final item = layoutItems[['宫格', '双列', '列表'].indexOf(label)];
        expect(
          tester
              .getRect(find.descendant(of: item, matching: find.text(label)))
              .height,
          lessThan(22),
        );
      }
      final menuBounds = tester.getRect(layoutItems.first);
      expect(menuBounds.width, lessThan(150));
      expect(menuBounds.height, 44);
      expect(iconLefts.first - menuBounds.left, 16);
      final selectedLabel = tester.getRect(
        find.descendant(of: layoutItems.first, matching: find.text('宫格')),
      );
      final selectedCheck = tester.getRect(
        find.descendant(
          of: layoutItems.first,
          matching: find.byIcon(Icons.check),
        ),
      );
      expect(selectedCheck.left, greaterThan(selectedLabel.right));
      expect(tester.takeException(), isNull);
      await _capture(tester, 'classic-layouts-$appearance');
    });
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('classic assign category sheet ($appearance) renders', (
      tester,
    ) async {
      late String groupId;
      await tester.runAsync(() async {
        groupId = await ShelfGroupStore.instance.addGroup('想读');
        await ShelfGroupStore.instance.assignKeys(['book:preview-0'], groupId);
      });
      await pumpShelf(tester, classic: true, dark: dark);
      await tester.longPress(
        find.byKey(const ValueKey('shelf-grid-book:preview-0')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shelf-move-category-action')));
      await tester.pumpAndSettle();

      expect(find.text('移至分类'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('shelf-assign-option-_unfiled')),
        findsOneWidget,
      );
      final selectedRow = find.byKey(ValueKey('shelf-assign-option-$groupId'));
      final selectedLabel = tester.getRect(
        find.descendant(of: selectedRow, matching: find.text('想读')),
      );
      final selectedCheck = tester.getRect(
        find.descendant(
          of: selectedRow,
          matching: find.byIcon(CupertinoIcons.check_mark),
        ),
      );
      expect(selectedCheck.left, greaterThan(selectedLabel.right));
      expect(find.textContaining('✓'), findsNothing);
      expect(tester.takeException(), isNull);
      await _capture(tester, 'classic-assign-$appearance');
    });
  }

  for (final style in ClassicShelfHeaderStyle.values) {
    for (final dark in [false, true]) {
      final appearance = dark ? 'dark' : 'light';
      testWidgets(
        'classic shelf header ${style.storageValue} ($appearance) renders',
        (tester) async {
          await tester.runAsync(
            () => LibraryStore.instance.accumulateReadTime(
              'preview-0',
              'book',
              12 * 60,
            ),
          );
          await pumpShelf(
            tester,
            classic: true,
            dark: dark,
            headerStyle: style,
          );
          expect(find.byKey(const Key('library-tabs')), findsOneWidget);
          expect(
            find.byKey(const Key('shelf-in-search-toggle')),
            findsOneWidget,
          );
          if (style == ClassicShelfHeaderStyle.channel) {
            expect(find.text('今日 12 分'), findsOneWidget);
          } else {
            expect(find.textContaining('今日'), findsNothing);
          }
          expect(tester.takeException(), isNull);
          await _capture(
            tester,
            'classic-shelf-header-${style.storageValue}-$appearance',
          );
        },
      );
    }
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets(
      'classic shelf header minimal filter card ($appearance) omits today',
      (tester) async {
        await tester.runAsync(() async {
          await LibraryStore.instance.accumulateReadTime(
            'preview-0',
            'book',
            12 * 60,
          );
          // Active filters used to move A's today text from the row into the
          // filter card; sorting by title also keeps the grid order stable.
          await ShelfViewStore.instance.setSort(ShelfSort.title);
        });
        await pumpShelf(
          tester,
          classic: true,
          dark: dark,
          headerStyle: ClassicShelfHeaderStyle.minimal,
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);
        expect(tester.takeException(), isNull);
        await _capture(
          tester,
          'classic-shelf-header-minimal-filter-$appearance',
        );
      },
    );
  }
}
