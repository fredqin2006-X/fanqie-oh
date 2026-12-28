import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/category_front.dart';
import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/pages/plugin_discover_page.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/book_updates.dart';
import 'package:fqapp/services/legado_source_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/plugin_manager.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';

class _SpyHomeNotifier extends HomeNotifier {
  int loadCalls = 0;

  @override
  Future<void> load({bool manualRefresh = false}) async {
    loadCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = PluginManager.instance;
  final legado = LegadoSourceStore.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    manager.resetForTest();
    legado.resetForTest();
    await manager.init();
    await legado.init();
  });
  tearDown(() {
    manager.resetForTest();
    legado.resetForTest();
  });

  Widget home(_SpyHomeNotifier spy) => ProviderScope(
    overrides: [homeProvider.overrideWith(() => spy)],
    child: MaterialApp(
      theme: ThemeData(extensions: const [AppStyleTokens.classic()]),
      home: const HomePage(),
    ),
  );

  testWidgets('fresh install loads native home without top discovery links', (
    tester,
  ) async {
    final spy = _SpyHomeNotifier();
    await tester.pumpWidget(home(spy));
    await tester.pump();
    expect(manager.plugins, isEmpty);
    expect(spy.loadCalls, 1);
    expect(find.byType(HomeTabBar), findsOneWidget);
    expect(find.byKey(const Key('home_source_switcher_button')), findsNothing);
    expect(find.text('默认书源'), findsNothing);
    expect(find.text('榜单'), findsNothing);
    expect(find.text('短剧题材发现'), findsNothing);
  });

  testWidgets('Legado suppresses native load until switching back', (
    tester,
  ) async {
    await legado.upsertAll(const [
      LegadoBookSource(
        bookSourceUrl: 'https://legado.test',
        bookSourceName: 'Legado测试源',
        enabled: true,
      ),
    ]);
    await legado.setActiveSource('https://legado.test');
    final spy = _SpyHomeNotifier();
    await tester.pumpWidget(home(spy));
    await tester.pump();
    expect(spy.loadCalls, 0);
    expect(find.textContaining('Legado测试源'), findsWidgets);
    expect(
      find.byKey(const Key('home_source_switcher_button')),
      findsOneWidget,
    );
    expect(find.byType(HomeTabBar), findsNothing);
    await legado.setActiveSource(null);
    await tester.pump();
    expect(spy.loadCalls, 1);
    expect(find.byType(HomeTabBar), findsOneWidget);
  });

  test(
    'legacy official keys stay scoped but use upstream ids for requests',
    () {
      for (final source in legacyOfficialSources) {
        final key = historyStorageKeyFor('123:456', 'book', source: source);
        expect(key, '$source:book:123:456');
        expect(bookIdentityFromReaderId(key), (source: source, id: '123:456'));
        expect(manager.usesCore(source), isTrue);
      }
      expect(bookIdentityFromReaderId('123'), (source: 'fanqie', id: '123'));
      expect(bookIdentityFromReaderId('shuqi:123'), (
        source: 'shuqi',
        id: '123',
      ));
      expect(manager.usesCore('fanqie'), isTrue);
      expect(manager.usesCore('org.example.missing'), isFalse);
    },
  );

  testWidgets(
    'a missing third-party source never opens core detail or directory',
    (tester) async {
      final item = MediaItem(
        id: '123',
        title: '测试',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'book',
        source: 'org.example.missing',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openBookDetail(context, item),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('原书源 org.example.missing 不可用'),
        findsOneWidget,
      );
      expect(find.byType(DetailPage), findsNothing);
      await expectLater(
        loadBookDirectory(item.id, source: item.source),
        throwsStateError,
      );
      expect(await loadBookChapterCount(item.id, source: item.source), 0);
    },
  );

  testWidgets(
    'native drama discovery retries and filters titles and dimensions',
    (tester) async {
      var loads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: DramaDiscoverPage(
            loader: () async {
              if (++loads == 1) return CategoryFront.empty;
              return const CategoryFront(
                tabs: [],
                dims: [CategoryDim(name: '古装剧', value: '2')],
                tiles: [
                  CategoryTile(name: '都市生活', hot: true),
                  CategoryTile(name: '宫廷', dim: '2'),
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('点击重试'));
      await tester.pumpAndSettle();
      expect(find.text('热门'), findsOneWidget);
      await tester.tap(find.text('古装'));
      await tester.pumpAndSettle();
      expect(find.text('宫廷'), findsOneWidget);
      expect(find.text('都市生活'), findsNothing);
      await tester.tap(find.text('都市'));
      await tester.pumpAndSettle();
      expect(find.text('都市生活'), findsOneWidget);
      expect(find.text('宫廷'), findsNothing);
      expect(loads, 2);
    },
  );
}
