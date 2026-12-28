import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/classic_shelf_header_preferences.dart';
import 'package:fqapp/services/classic_shelf_layout.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';

import 'support/app_ui_host.dart';
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ClassicShelfHeaderPreferences', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    tearDown(() {
      ClassicShelfHeaderPreferences.instance.resetForTest();
      SharedPreferences.resetStatic();
    });

    test('defaults to A and parses only known stored values', () async {
      for (final (stored, expected) in [
        (null, ClassicShelfHeaderStyle.minimal),
        ('minimal', ClassicShelfHeaderStyle.minimal),
        ('channel', ClassicShelfHeaderStyle.channel),
        ('pills', ClassicShelfHeaderStyle.pills),
        ('bogus', ClassicShelfHeaderStyle.minimal),
      ]) {
        final values = <String, Object>{};
        if (stored != null) {
          values[ClassicShelfHeaderPreferences.preferenceKey] = stored;
        }
        setSingleChapterPrefs(values);
        final store = ClassicShelfHeaderPreferences();
        await store.load();
        expect(store.value, expected);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.get(ClassicShelfHeaderPreferences.preferenceKey), stored);
      }
    });

    test('a tap during delayed load wins over stored value', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      setSingleChapterPrefs({
        ClassicShelfHeaderPreferences.preferenceKey: 'channel',
      });
      var gated = false;
      final store = ClassicShelfHeaderPreferences(
        preferences: () async {
          if (!gated) {
            gated = true;
            started.complete();
            await release.future;
          }
          final prefs = await SharedPreferences.getInstance();
          return prefs;
        },
      );

      final loading = store.load();
      await started.future;
      final saving = store.setStyle(ClassicShelfHeaderStyle.pills);
      expect(store.value, ClassicShelfHeaderStyle.pills);
      release.complete();
      await loading;
      await saving;
      expect(store.value, ClassicShelfHeaderStyle.pills);
      expect(
        (await SharedPreferences.getInstance()).getString(
          ClassicShelfHeaderPreferences.preferenceKey,
        ),
        'pills',
      );
    });

    test(
      'writes serialize and a failed write rolls back without poisoning',
      () async {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesStorePlatform.instance = _FailFirstWrite();
        final store = ClassicShelfHeaderPreferences();

        await expectLater(
          store.setStyle(ClassicShelfHeaderStyle.channel),
          throwsA(isA<StateError>()),
        );
        await store.whenIdle();
        expect(store.value, ClassicShelfHeaderStyle.minimal);

        await store.setStyle(ClassicShelfHeaderStyle.pills);
        expect(store.value, ClassicShelfHeaderStyle.pills);
        expect(
          (await SharedPreferences.getInstance()).getString(
            ClassicShelfHeaderPreferences.preferenceKey,
          ),
          'pills',
        );
      },
    );
  });

  group('classic shelf header styles', () {
    late Directory directory;

    setUp(() async {
      setSingleChapterPrefs({'shelfLayout': 'shelfGrid'});
      ShelfViewStore.instance.resetForTest();
      ClassicShelfLayout.instance.resetForTest();
      ClassicShelfHeaderPreferences.instance.resetForTest();
      directory = await Directory.systemTemp.createTemp('fqapp-shelf-header-');
      Hive.init(directory.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ShelfGroupStore.instance.init();
    });

    tearDown(() async {
      await ClassicShelfLayout.instance.whenIdle();
      await ShelfViewStore.instance.whenIdle();
      await ShelfGroupStore.instance.whenIdle();
      await Hive.close();
      await directory.delete(recursive: true);
      ClassicShelfLayout.instance.resetForTest();
      ShelfViewStore.instance.resetForTest();
      ClassicShelfHeaderPreferences.instance.resetForTest();
    });

    testWidgets('A is default and all three layouts share the same controls', (
      tester,
    ) async {
      await _pumpLibrary(tester);
      expect(find.byKey(const Key('shelf-group-chip')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-in-search-toggle')), findsOneWidget);
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);
      expect(find.byKey(const Key('library-shelf-kind-all')), findsNothing);

      await ClassicShelfHeaderPreferences.instance.setStyle(
        ClassicShelfHeaderStyle.channel,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-shelf-kind-all')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-group-chip')), findsOneWidget);
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);

      await ClassicShelfHeaderPreferences.instance.setStyle(
        ClassicShelfHeaderStyle.pills,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-shelf-kind-all')), findsOneWidget);
      expect(find.byKey(const Key('shelf-group-icon')), findsOneWidget);
      expect(
        find.byKey(const Key('classic-shelf-filter-toggle')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shelf-layout-picker')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'style A hides today reading time in row and filter panel, B and C keep it',
      (tester) async {
        await tester.runAsync(
          () => LibraryStore.instance.accumulateReadTime('book-1', 'book', 600),
        );
        await _pumpLibrary(tester);

        // A: no today text inline, even with reading minutes available.
        expect(find.textContaining('今日'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);

        // Active filters used to move A's today text into the filter card.
        await tester.runAsync(
          () => ShelfViewStore.instance.setFilter(ShelfReadingFilter.unread),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        expect(find.textContaining('今日'), findsNothing);
        await tester.runAsync(
          () => ShelfViewStore.instance.setFilter(ShelfReadingFilter.all),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();

        // B keeps its short inline label and the filter-card text.
        await ClassicShelfHeaderPreferences.instance.setStyle(
          ClassicShelfHeaderStyle.channel,
        );
        await tester.pumpAndSettle();
        expect(find.text('今日 10 分'), findsOneWidget);
        expect(find.text('今日已读10分钟'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('今日已读10分钟'), findsOneWidget);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();

        // C keeps the filter-card text and still has no inline label.
        await ClassicShelfHeaderPreferences.instance.setStyle(
          ClassicShelfHeaderStyle.pills,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('今日'), findsNothing);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('今日已读10分钟'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'filter panel selects kind and clears it without duplicate rows',
      (tester) async {
        await _pumpLibrary(tester);
        await tester.tap(find.byKey(const Key('classic-shelf-filter-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-filter-panel')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('library-shelf-kind-book')));
        await tester.pumpAndSettle();
        expect(ShelfViewStore.instance.state.filter, ShelfReadingFilter.all);
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('classic-shelf-filter-reset')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('classic-shelf-active-filters')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'settings switches style immediately and persists across remount',
      (tester) async {
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
        addTearDown(store.dispose);
        await tester.pumpWidget(
          AppUiHost(store: store, home: const SettingsPage()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('settings-shelf-header-style'));
        expect(row, findsOneWidget);
        expect(find.text('两行极简'), findsOneWidget);

        await tester.tap(row);
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 B · 轻频道三行'));
        await tester.pumpAndSettle();
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.channel,
        );
        expect(
          (await SharedPreferences.getInstance()).getString(
            ClassicShelfHeaderPreferences.preferenceKey,
          ),
          'channel',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        ClassicShelfHeaderPreferences.instance.resetForTest();
        await tester.pumpWidget(
          AppUiHost(
            store: store,
            home: const SettingsPage(),
            themeAnimationDuration: Duration.zero,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-entry-外观与显示')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        expect(find.text('轻频道三行'), findsOneWidget);
      },
    );

    testWidgets('archive settings hides the classic-only selector', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = AppThemeStyleStore()..value = AppThemeStyle.archive;
      addTearDown(store.dispose);
      await tester.pumpWidget(
        AppUiHost(store: store, home: const SettingsPage()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings-shelf-header-style')),
        findsNothing,
      );
    });

    testWidgets(
      'settings reports a failed write and keeps later switches usable',
      (tester) async {
        SharedPreferencesStorePlatform.instance = _FailFirstWrite();
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
        addTearDown(store.dispose);
        await tester.pumpWidget(
          AppUiHost(store: store, home: const SettingsPage()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-entry-外观与显示')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-shelf-header-style')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 B · 轻频道三行'));
        await tester.pumpAndSettle();
        expect(find.text('未能保存书架顶部样式，已恢复原设置'), findsOneWidget);
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.minimal,
        );

        await tester.tap(
          find.byKey(const ValueKey('settings-shelf-header-style')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('方案 C · 胶囊直达'));
        await tester.pumpAndSettle();
        expect(
          ClassicShelfHeaderPreferences.instance.value,
          ClassicShelfHeaderStyle.pills,
        );
      },
    );

    testWidgets('360dp four tabs stay untruncated in all styles', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _pumpLibrary(tester, size: const Size(360, 800));
      for (final style in ClassicShelfHeaderStyle.values) {
        await ClassicShelfHeaderPreferences.instance.setStyle(style);
        await tester.pumpAndSettle();
        final tabs = tester.getRect(find.byKey(const Key('library-tabs')));
        final actions = tester.getRect(
          find.byKey(const Key('library-more-button')),
        );
        expect(tabs.right, lessThanOrEqualTo(actions.left + 0.5));
        for (final label in ['书架', '浏览历史', '收藏', '已缓存']) {
          expect(find.text(label), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    });
  });
}

Future<void> _pumpLibrary(
  WidgetTester tester, {
  Size size = const Size(400, 900),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.runAsync(
    () => ShelfStore.instance.add(
      MediaItem(
        id: '1',
        title: '测试书籍',
        cover: '',
        author: '作者',
        badge: '',
        ep: '',
        kind: 'book',
      ),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.classic,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(size: size, disableAnimations: true),
        child: child!,
      ),
      home: LibraryPage(cacheStore: MemoryChapterCache()),
    ),
  );
  await tester.pumpAndSettle();
}

class _FailFirstWrite extends InMemorySharedPreferencesStore {
  _FailFirstWrite() : super.withData({});
  int writes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    if (writes == 1) return false;
    return super.setValue(valueType, key, value);
  }
}
