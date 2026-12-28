import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/search_discovery.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/home_feed_cache.dart';
import 'package:fqapp/widgets/home/classic_home_continue_row.dart';
import 'package:fqapp/widgets/home/classic_home_feed_states.dart';
import 'package:fqapp/widgets/home/classic_home_rank_rail.dart';
import 'package:fqapp/widgets/home/classic_home_skeleton.dart';
import 'package:fqapp/widgets/home/classic_home_stream_footer.dart';
import 'package:fqapp/widgets/home/classic_home_tab_bar.dart';
import 'package:fqapp/widgets/home/home_archive.dart';
import 'package:fqapp/widgets/home/home_cell_blocks.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';
import 'package:fqapp/widgets/home/home_media_card.dart';
import 'package:fqapp/widgets/home/home_rank_shelf.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';
import 'package:fqapp/widgets/tab_swipe_area.dart';

MediaItem _book(int i, {String prefix = '榜书'}) => MediaItem(
  id: '$prefix-$i',
  title: '$prefix$i',
  cover: '',
  author: '作者$i',
  badge: '',
  ep: '',
  kind: 'book',
  rankTags: const ['9151万热度'],
);

HomeCell _rankCell() => HomeCell(
  showType: 511,
  name: '排行榜',
  id: 'rank-1',
  style: const {},
  items: [for (var i = 1; i <= 12; i++) _book(i)],
  children: const [],
  extra: const {
    'rank_with_category_data': {
      'rank_algo_list': [
        {'rank_algo': 101, 'rank_name': '推荐榜'},
        {'rank_algo': 100, 'rank_name': '完本榜'},
        {'rank_algo': 102, 'rank_name': '巅峰榜'},
      ],
    },
  },
);

ThemeData _theme(AppThemeStyle style) =>
    ThemeData(extensions: [AppStyleTokens.forStyle(style)]);

Widget _classic(Widget child) => MaterialApp(
  theme: _theme(AppThemeStyle.classic),
  home: Scaffold(body: child),
);

Widget _switchable(ValueNotifier<AppThemeStyle> style, Widget child) =>
    ValueListenableBuilder<AppThemeStyle>(
      valueListenable: style,
      child: child,
      builder: (context, value, child) => MaterialApp(
        theme: _theme(value),
        themeAnimationDuration: const Duration(milliseconds: 300),
        home: child,
      ),
    );

/// 某个标签文字外围的 InkWell。重名榜名用 occurrence 区分先后。
Finder _boardInk(String name, {int occurrence = 0}) => find
    .ancestor(
      of: find.text(name).at(occurrence),
      matching: find.byType(InkWell),
    )
    .first;

/// 标签文字外围的 InkWell 矩形：48dp 最小热区盒。
Rect _boardWell(WidgetTester tester, String name, {int occurrence = 0}) =>
    tester.getRect(_boardInk(name, occurrence: occurrence));

/// 标签内部的胶囊表面（选中填色与非选中透明都挂在它上面）。
AnimatedContainer _boardChipWidget(
  WidgetTester tester,
  String name, {
  int occurrence = 0,
}) => tester.widget<AnimatedContainer>(
  find.descendant(
    of: _boardInk(name, occurrence: occurrence),
    matching: find.byType(AnimatedContainer),
  ),
);

TextStyle _boardTextStyle(
  WidgetTester tester,
  String name, {
  int occurrence = 0,
}) => tester
    .widget<AnimatedDefaultTextStyle>(
      find.descendant(
        of: _boardInk(name, occurrence: occurrence),
        matching: find.byType(AnimatedDefaultTextStyle),
      ),
    )
    .style;

Rect _boardChip(WidgetTester tester, String name, {int occurrence = 0}) =>
    tester.getRect(
      find.descendant(
        of: _boardInk(name, occurrence: occurrence),
        matching: find.byType(AnimatedContainer),
      ),
    );

/// 「更多」的 48dp 热区矩形。
Rect _moreRect(WidgetTester tester) =>
    tester.getRect(find.byType(ClassicHomeBlockMore));

Finder _rankTabViewport() => find.descendant(
  of: find.byType(ClassicHomeRankRail),
  matching: find.byType(SingleChildScrollView),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HomeFeedCache.hiveReady = false;
  });
  tearDown(() => HomeFeedCache.hiveReady = false);

  testWidgets(
    'search row separates source, search and category surfaces and keeps injected cues',
    (tester) async {
      var searches = 0;
      var categories = 0;
      var loads = 0;
      await tester.pumpWidget(
        _classic(
          HomeHero(
            leading: const SizedBox(
              key: Key('home_source_switcher_button'),
              width: 96,
              height: 32,
            ),
            onSearch: () => searches++,
            onCategory: () => categories++,
            cueLoader: () async {
              loads++;
              return const SearchCue(
                words: ['番茄四大封神小说', '下一条'],
                rotateIntervalMs: 1000,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(loads, 1);
      expect(find.text('番茄四大封神小说'), findsOneWidget);
      final source = find.byKey(const Key('home_source_switcher_button'));
      final search = find.byKey(const Key('home_search_button'));
      final category = find.byKey(const Key('home_category_button'));
      expect(
        tester.getRect(source).left,
        lessThan(tester.getRect(search).left),
      );
      expect(
        tester.getRect(search).left,
        lessThan(tester.getRect(category).left),
      );
      expect(tester.getSize(search).height, 44);
      expect(tester.getSize(category), const Size(44, 44));
      final searchIcon = tester.widget<Icon>(
        find.descendant(of: search, matching: find.byIcon(LucideIcons.search)),
      );
      expect(searchIcon.color, HomePalette.accentOf(tester.element(search)));
      expect(find.text(HomeHero.categoryLabel), findsNothing);
      expect(find.byIcon(LucideIcons.moon), findsNothing);
      await tester.tap(find.byKey(const Key('home_search_button')));
      await tester.tap(find.byKey(const Key('home_category_button')));
      expect(searches, 1);
      expect(categories, 1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('下一条'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('null and failing cue loaders keep the offline search hint', (
    tester,
  ) async {
    for (final Future<SearchCue> Function()? loader in [
      null,
      () => throw StateError('sync offline'),
      () async => throw StateError('async offline'),
    ]) {
      await tester.pumpWidget(
        _classic(
          HomeHero(key: UniqueKey(), onSearch: () {}, cueLoader: loader),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(HomeHero.searchHint), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'classic category labels retain the old underline and selected typography',
    (tester) async {
      var selected = -1;
      await tester.pumpWidget(
        _classic(
          HomeTabBar(selectedIndex: 0, onSelect: (index) => selected = index),
        ),
      );
      expect(find.byType(ClassicHomeTabBar), findsOneWidget);
      final tab = find.byKey(const ValueKey('home_category_0'));
      final style = tester.widget<AnimatedDefaultTextStyle>(
        find.descendant(
          of: tab,
          matching: find.byType(AnimatedDefaultTextStyle),
        ),
      );
      expect(style.style.fontSize, 17);
      expect(style.style.fontWeight, FontWeight.w700);
      // The underline is drawn once for the whole bar now, so it can slide
      // between the categories; it keeps the old 16 × 2.5dp shape.
      final indicator = tester.widget<AnimatedPositioned>(
        find.byKey(const ValueKey('home_tab_indicator')),
      );
      expect(indicator.width, 16);
      expect(indicator.height, 2.5);
      await tester.tap(find.byKey(const ValueKey('home_category_1')));
      expect(selected, 1);
    },
  );

  testWidgets(
    'phone continue row adapts and displays progress once without a card',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = 0;
      var dismissed = 0;
      final style = ValueNotifier(AppThemeStyle.archive);
      addTearDown(style.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _switchable(
            style,
            Scaffold(
              body: HomeContinueRow(
                now: ReadingNow(
                  item: _book(1),
                  verb: '继续阅读',
                  detail: '读到 第3章',
                  progress: .4,
                ),
                onOpen: () => opened++,
                onDismiss: () => dismissed++,
              ),
            ),
          ),
        );
        expect(find.text('CONTINUE / 读到 第3章'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          .4,
        );
        style.value = AppThemeStyle.classic;
        await tester.pumpAndSettle();
        expect(find.byType(ClassicHomeContinueRow), findsOneWidget);
        expect(find.byType(StoryCover), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byType(HomeCode), findsNothing);
        expect(
          find.descendant(
            of: find.byType(ClassicHomeContinueRow),
            matching: find.byType(Container),
          ),
          findsNothing,
        );
        expect(find.text('继续阅读'), findsOneWidget);
        expect(find.text('榜书1'), findsOneWidget);
        expect(find.text('读到 第3章'), findsOneWidget);
        expect(find.text('40%'), findsOneWidget);
        expect(tester.getSize(find.byType(ClassicHomeContinueRow)).height, 48);
        await tester.tap(find.text('榜书1'));
        await tester.tap(find.bySemanticsLabel('隐藏继续阅读'));
        expect(opened, 1);
        expect(dismissed, 1);
        style.value = AppThemeStyle.archive;
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.text('CONTINUE / 读到 第3章'), findsOneWidget);
        style.value = AppThemeStyle.classic;
        await tester.pumpWidget(
          _switchable(
            style,
            Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(
                  size: Size(400, 900),
                  textScaler: TextScaler.linear(1.5),
                ),
                child: HomeContinueRow(
                  now: ReadingNow.fromHistory({
                    'id': 'continue-audio',
                    'title': '用于检查长书名与大字体的继续收听作品',
                    'kind': 'audio',
                    'episode': 1,
                    'chapterCount': 10,
                    'progress': 1.0,
                  }),
                  onOpen: () => opened++,
                  onDismiss: () => dismissed++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('已听 20%'), findsOneWidget);
        expect(find.text('20%'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'classic TOP covers are a multi-cover 100x140 rail; each opens on one tap',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final opened = <String>[];
      var more = 0;
      await tester.pumpWidget(
        _classic(
          HomeRankCell(
            cell: _rankCell(),
            onOpen: (item) => opened.add(item.id),
            onMore: () => more++,
          ),
        ),
      );
      expect(find.byType(HomeRankShelf), findsNothing);
      expect(find.text('排行榜'), findsNothing);
      expect(find.byType(HomeSectionLabel), findsNothing);
      expect(find.byType(HomeCode), findsNothing);
      expect(find.text('完整榜单'), findsNothing);
      for (var i = 1; i <= 3; i++) {
        expect(find.text('TOP $i'), findsOneWidget);
        final card = find.byKey(ValueKey('rank:book:榜书-$i'));
        final cover = find.descendant(
          of: card,
          matching: find.byType(StoryCover),
        );
        expect(tester.getSize(cover), const Size(100, 140));
        final clip = tester.widget<ClipRRect>(
          find.descendant(of: card, matching: find.byType(ClipRRect)),
        );
        expect(clip.borderRadius, BorderRadius.circular(10));
        await tester.tap(find.text('TOP $i'));
        await tester.pumpAndSettle();
      }
      expect(opened, ['榜书-1', '榜书-2', '榜书-3']);
      expect(find.text('TOP 4'), findsNothing);
      expect(_boardTextStyle(tester, '推荐榜').fontSize, 13);
      final palette = HomePalette.of(
        tester.element(find.byType(ClassicHomeRankRail)),
      );
      final selectedChip =
          _boardChipWidget(tester, '推荐榜').decoration! as BoxDecoration;
      expect(selectedChip.color, palette.ink);
      expect(selectedChip.borderRadius, BorderRadius.circular(18));
      expect(_boardTextStyle(tester, '推荐榜').color, palette.canvas);
      expect(_boardTextStyle(tester, '完本榜').color, palette.muted);
      final unselectedChip =
          _boardChipWidget(tester, '完本榜').decoration! as BoxDecoration;
      expect(unselectedChip.color, Colors.transparent);
      // 48dp 热区：文字只占顶部约 39×15dp，四周留白也是可点区。覆盖
      // 方案（#384）里热区不参与行高，若被祖先裁剪或 sibling 遮挡，边缘
      // 两下会静默失效——只 tap 文字中心测不到这件事。
      final moreBox = tester.getRect(find.byType(ClassicHomeBlockMore));
      await tester.tapAt(Offset(moreBox.left + 2, moreBox.center.dy));
      expect(more, 1, reason: '文字左侧留白必须可点');
      await tester.tapAt(Offset(moreBox.center.dx, moreBox.bottom - 2));
      expect(more, 2, reason: '文字下方的热区必须可点');
      await tester.tap(find.text('更多'));
      expect(more, 3);
      await tester.drag(
        find.byKey(const Key('classic_home_rank_rail')),
        const Offset(-780, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('榜书9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'in-flight rank selection survives classic/archive switch without duplicate requests',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final style = ValueNotifier(AppThemeStyle.archive);
      addTearDown(style.dispose);
      final wasDegraded = HomeRankShelf.degraded;
      HomeRankShelf.degraded = false;
      addTearDown(() => HomeRankShelf.degraded = wasDegraded);
      final pending = Completer<List<MediaItem>>();
      final calls = <String>[];
      final cell = _rankCell();
      await tester.pumpWidget(
        _switchable(
          style,
          Scaffold(
            body: HomeRankCell(
              cell: cell,
              onOpen: (_) {},
              onMore: () {},
              loadBoard: (id, algo) {
                calls.add('$id/$algo');
                return pending.future;
              },
            ),
          ),
        ),
      );
      expect(find.byType(HomeRankShelf), findsOneWidget);
      expect(find.byKey(const Key('home_rank_flat_rail')), findsNothing);
      expect(find.text('01 / RANKING'), findsOneWidget);
      final cellState = tester.state(find.byType(HomeRankCell));
      await tester.tap(find.text('完本榜'));
      await tester.pump();
      expect(calls, ['rank-1/100']);
      style.value = AppThemeStyle.classic;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.state(find.byType(HomeRankCell)), same(cellState));
      expect(find.byType(HomeRankShelf), findsNothing);
      expect(
        tester
            .widget<ClassicHomeRankRail>(find.byType(ClassicHomeRankRail))
            .loading,
        isTrue,
      );
      pending.complete([_book(1, prefix: '完本'), _book(2, prefix: '完本')]);
      await tester.pumpAndSettle();
      expect(find.text('完本1'), findsOneWidget);
      expect(
        tester
            .widget<ClassicHomeRankRail>(find.byType(ClassicHomeRankRail))
            .selectedIndex,
        1,
      );
      style.value = AppThemeStyle.archive;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(HomeRankCell)), same(cellState));
      expect(find.byType(HomeRankShelf), findsOneWidget);
      expect(find.byKey(const Key('home_rank_flat_rail')), findsNothing);
      expect(find.text('完本1'), findsOneWidget);
      style.value = AppThemeStyle.classic;
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ClassicHomeRankRail>(find.byType(ClassicHomeRankRail))
            .selectedIndex,
        1,
      );
      expect(find.text('完本1'), findsOneWidget);
      expect(calls, ['rank-1/100']);
      expect(tester.takeException(), isNull);
    },
  );

  for (final initial in [0, 2]) {
    for (final swipe in [false, true]) {
      testWidgets('首页${swipe ? '滑动' : '点按'} $initial 到 1 下划线逐帧不越位', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              homeProvider.overrideWith(
                () => HomeNotifier(
                  usesLocalTabs: true,
                  initialTabIndex: initial,
                  homepageLoader:
                      ({
                        int tabType = 2,
                        int offset = 0,
                        String? sessionId,
                      }) async => const HomepagePage(
                        items: [],
                        nextOffset: null,
                        sessionId: null,
                      ),
                  searchLoader: (query, {int page = 1}) async => const [],
                ),
              ),
            ],
            child: _classic(const HomePage()),
          ),
        );
        await tester.pumpAndSettle();
        final indicator = find.byKey(const ValueKey('home_tab_indicator'));
        final targetTab = find.byKey(const ValueKey('home_category_1'));
        final target = tester.getCenter(targetTab).dx;
        final direction = initial == 0 ? 1 : -1;
        var previous = tester.getCenter(indicator).dx;
        if (swipe) {
          // 真分页的吸附阈值是半页（且起手会吃掉一个 touch slop）：拖够 24 格
          // 才稳稳越过中点，与 PiliPlus 的 TabBarView 一致。
          final gesture = await tester.startGesture(const Offset(180, 500));
          for (var frame = 0; frame < 24; frame++) {
            await gesture.moveBy(Offset(-10.0 * direction, 0));
            await tester.pump(const Duration(milliseconds: 16));
          }
          previous = tester.getCenter(indicator).dx;
          await gesture.up();
        } else {
          await tester.tap(targetTab);
        }
        await tester.pump();
        for (var frame = 0; frame < 45; frame++) {
          final centre = tester.getCenter(indicator).dx;
          expect(
            (centre - target) * direction,
            lessThanOrEqualTo(0.1),
            reason: '第 $frame 帧越过目标',
          );
          expect(
            (centre - previous) * direction,
            greaterThanOrEqualTo(-0.1),
            reason: '第 $frame 帧反向回弹',
          );
          previous = centre;
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(tester.widget<TabSwipeArea>(find.byType(TabSwipeArea)).index, 1);
        expect(previous, closeTo(target, 0.1));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'cached neighbouring tabs cannot bring archive slivers into classic home',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final style = ValueNotifier(AppThemeStyle.archive);
      addTearDown(style.dispose);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      var loads = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            homeProvider.overrideWith(
              () => HomeNotifier(
                usesLocalTabs: true,
                indexedHomepageLoader:
                    ({
                      int tabType = 2,
                      int offset = 0,
                      String? sessionId,
                      int? tabIndex,
                      int? lastTabIndex,
                    }) async {
                      loads++;
                      final items = [
                        for (var i = 1; i <= 20; i++)
                          _book(i, prefix: '分类$tabIndex-'),
                      ];
                      return HomepagePage(
                        items: items,
                        cells: [
                          HomeCell(
                            showType: 385,
                            name: '',
                            id: '$tabType',
                            style: const {},
                            items: items,
                            children: const [],
                          ),
                        ],
                        nextOffset: null,
                        sessionId: null,
                        answeredTabType: tabType,
                        tabScoped: true,
                      );
                    },
                searchLoader: (query, {int page = 1}) async => const [],
              ),
            ),
          ],
          child: _switchable(style, const HomePage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home_category_1')));
      await tester.pumpAndSettle();
      final pageState = tester.state(find.byType(HomePage));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomePage)),
      );
      final feed = container.read(homeProvider);
      final before = loads;
      expect(find.byType(HomeSectionLabel, skipOffstage: false), findsWidgets);
      style.value = AppThemeStyle.classic;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(HomePage)), same(pageState));
      expect(container.read(homeProvider), same(feed));
      expect(container.read(homeProvider).tabIndex, 1);
      expect(loads, before);
      // 回到已经挂载过的分类：页面子树保活，但按新皮肤重建，不能留下
      // 档案主题的区块组件，也不能重新发请求。
      await tester.tap(find.byKey(const ValueKey('home_category_0')));
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(HomePage)), same(pageState));
      expect(loads, before);
      expect(find.byType(HomeMasthead), findsNothing);
      expect(find.byType(HomeHero), findsOneWidget);
      expect(find.byType(HomeSectionLabel), findsNothing);
      expect(find.byType(ClassicHomeSkeleton), findsNothing);
      final cards = tester.widgetList<HomeMediaCard>(
        find.byType(HomeMediaCard),
      );
      expect(cards, isNotEmpty);
      expect(
        cards.every(
          (card) =>
              card.item.title.startsWith('分类0-') &&
              card.radius == 12 &&
              card.titleSize == 15,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('首页频道栏后紧凑显示排行行，且不放重复的分类名', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              usesLocalTabs: true,
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [for (var i = 1; i <= 12; i++) _book(i)],
                    cells: [_rankCell()],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
        ],
        child: _classic(const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 排行榜标题不再绘制，榜签行以 8dp 留白紧接频道栏。
    final tabBar = tester.getRect(find.byType(ClassicHomeTabBar));
    final rankViewport = tester.getRect(_rankTabViewport());
    expect(rankViewport.top - tabBar.bottom, closeTo(8, 0.01));
    expect(find.text('排行榜'), findsNothing);
    expect(_moreRect(tester).center.dy, closeTo(rankViewport.center.dy, 0.01));

    // 非「推荐」分类不再用分类名当分区头：网格就是第一段，页面里也不应再
    // 出现第二个「小说」。
    await tester.tap(find.byKey(const ValueKey('home_category_1')));
    await tester.pumpAndSettle();
    expect(find.text('小说'), findsOneWidget);
    expect(find.text('排行榜'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不绘制排行榜标题，更多与榜签同行居右且保留 48dp 热区', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              usesLocalTabs: true,
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [for (var i = 1; i <= 12; i++) _book(i)],
                    cells: [_rankCell()],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
        ],
        child: _classic(const HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final more = _moreRect(tester);
    final board = _boardWell(tester, '推荐榜');
    final viewport = tester.getRect(_rankTabViewport());
    final firstCard = tester.getRect(
      find.byKey(const ValueKey('rank:book:榜书-1')),
    );

    expect(find.text('排行榜'), findsNothing);
    expect(viewport.overlaps(more), isFalse, reason: '榜签视口不能覆盖更多热区');
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    expect(more.right, closeTo(390 - 16, 0.01));
    expect(board.center.dy, closeTo(more.center.dy, 0.5));
    expect(firstCard.top, closeTo(viewport.bottom, 0.01));
    expect(board.height, 48);
    expect(more.width, 48);
    expect(more.height, 48);

    final palette = HomePalette.of(
      tester.element(find.byType(ClassicHomeRankRail)),
    );
    final selectedChip =
        _boardChipWidget(tester, '推荐榜').decoration! as BoxDecoration;
    final selectedBounds = _boardChip(tester, '推荐榜');
    expect(_boardTextStyle(tester, '推荐榜').fontWeight, FontWeight.w700);
    expect(_boardTextStyle(tester, '推荐榜').color, palette.canvas);
    expect(selectedChip.color, palette.ink);
    expect(selectedChip.borderRadius, BorderRadius.circular(18));
    expect(selectedBounds.height, 36);
    expect(selectedBounds.top - viewport.top, greaterThanOrEqualTo(6));
    expect(viewport.bottom - selectedBounds.bottom, greaterThanOrEqualTo(6));
    expect(selectedBounds.center.dy, closeTo(viewport.center.dy, 0.5));
    final unselectedChip =
        _boardChipWidget(tester, '完本榜').decoration! as BoxDecoration;
    expect(_boardTextStyle(tester, '完本榜').fontWeight, FontWeight.w500);
    expect(_boardTextStyle(tester, '完本榜').color, palette.muted);
    expect(unselectedChip.color, Colors.transparent);

    final handle = tester.ensureSemantics();
    final boardTap = _boardInk('推荐榜');
    expect(tester.getSemantics(boardTap).flagsCollection.isButton, isTrue);
    expect(
      tester.getSemantics(boardTap).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    expect(
      tester
          .getSemantics(find.byType(ClassicHomeBlockMore))
          .flagsCollection
          .isButton,
      isTrue,
      reason: '「更多」必须保留按钮语义',
    );
    handle.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp 下四个三字榜签与行尾更多完整同排且不裁切', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    const names = ['推荐榜', '完本榜', '巅峰榜', '口碑榜'];
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: names,
          selectedIndex: names.length - 1,
          books: [_book(1)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );

    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('排行榜'), findsNothing);
    for (final name in names) {
      final well = _boardWell(tester, name);
      expect(well.height, 48);
      expect(well.left, greaterThanOrEqualTo(viewport.left));
      expect(well.right, lessThanOrEqualTo(viewport.right + 0.01));
    }
    final selected = _boardChip(tester, names.last);
    expect(selected.height, 36);
    expect(selected.right, lessThanOrEqualTo(viewport.right + 0.01));
    expect(find.text(names.last).hitTestable(), findsOneWidget);
    expect(viewport.overlaps(more), isFalse);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
  });

  testWidgets('单榜单也渲染榜签与更多入口，卡片紧接同一行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var opened = 0;
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: const ['推荐榜'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) => opened++,
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    final well = _boardWell(tester, '推荐榜');
    final card = tester.getRect(find.byKey(const ValueKey('rank:book:榜书-1')));
    expect(find.text('排行榜'), findsNothing);
    expect(well.left, closeTo(viewport.left, 0.01));
    expect(well.height, 48);
    expect(_boardChip(tester, '推荐榜').height, 36);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    expect(card.top, closeTo(viewport.bottom, 0.01));
    final lastCard = tester.getRect(
      find.byKey(const ValueKey('rank:book:榜书-3')),
    );
    await tester.tapAt(Offset(lastCard.right - 10, lastCard.top + 4));
    expect(opened, 1, reason: '最后一张卡片顶部的点击被「更多」热区截获');
    expect(tester.takeException(), isNull);
  });

  testWidgets('多榜单横向滚到底时，最后一个标签的点击不被「更多」截获', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var selected = -1;
    var more = 0;
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 9; i++) '榜单$i'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (i) => selected = i,
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    await tester.drag(find.text('榜单1'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('榜单9'));
    expect(selected, 8, reason: '最后标签的点击不能被「更多」热区截获');
    expect(more, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('榜签从页面 gutter 起排，滚至末项后与更多入口分别可点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var selected = -1;
    var more = 0;
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 9; i++) '榜单$i'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (i) => selected = i,
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final first = tester.getRect(find.text('榜单1'));
    final firstInk = _boardWell(tester, '榜单1');
    final firstCard = tester.getRect(
      find.byKey(const ValueKey('rank:book:榜书-1')),
    );
    expect(
      firstInk.left,
      closeTo(viewport.left, 0.01),
      reason: '首个榜签热区从 gutter 开始',
    );
    expect(first.left, closeTo(firstInk.left + 14, 0.01));
    expect(firstCard.left, closeTo(viewport.left, 0.01));

    final moreRect = _moreRect(tester);
    expect(viewport.top, closeTo(moreRect.top, 0.01));
    expect(viewport.bottom, closeTo(moreRect.bottom, 0.01));
    expect(viewport.right, closeTo(moreRect.left, 0.01));
    expect(viewport.overlaps(moreRect), isFalse);
    await tester.drag(find.text('榜单1'), const Offset(-1200, 0));
    await tester.pumpAndSettle();
    final last = tester.getRect(find.text('榜单9'));
    final lastInk = _boardWell(tester, '榜单9');
    expect(lastInk.right, closeTo(viewport.right, 0.01));
    expect(last.right, closeTo(lastInk.right - 14, 0.01));

    await tester.tapAt(Offset(moreRect.center.dx, moreRect.top + 6));
    expect(more, 1, reason: '「更多」的视觉区域必须仍可点');
    await tester.tap(find.text('榜单9'));
    expect(selected, 8, reason: '最后标签的点击不能被「更多」截获');
    expect(more, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('更多热区与榜签行互不重叠且各自可点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var selected = -1;
    var more = 0;
    const boardNames = ['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'];
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: boardNames,
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (i) => selected = i,
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final moreRect = _moreRect(tester);
    final viewport = tester.getRect(_rankTabViewport());
    expect(moreRect.top, closeTo(viewport.top, 0.01));
    expect(moreRect.bottom, closeTo(viewport.bottom, 0.01));
    expect(moreRect.left, closeTo(viewport.right, 0.01));
    expect(viewport.overlaps(moreRect), isFalse, reason: '榜签视口不能覆盖更多热区');
    await tester.tap(find.text(boardNames.first));
    expect(selected, 0, reason: '首个榜签必须可以选择');
    await tester.tapAt(moreRect.center);
    expect(more, 1, reason: '「更多」热区必须独立可点');
    await tester.drag(find.text(boardNames.first), const Offset(-1200, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text(boardNames.last));
    expect(selected, 8, reason: '滚动后的末标签也必须可以选择');
    expect(more, 1, reason: '榜签点击不能触发「更多」');
    expect(tester.takeException(), isNull);
  });

  testWidgets('「更多」内横拖不滚动标签，标签视口内空隙横拖仍可滚动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var more = 0;
    const boardNames = ['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'];
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: boardNames,
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final moreRect = _moreRect(tester);
    final viewport = tester.getRect(_rankTabViewport());
    final before = tester.getRect(find.text('推荐')).left;
    // 手势从按钮起始时，即使后来划进标签列，也不能滚动标签或触发按钮。
    await tester.dragFrom(
      Offset(moreRect.center.dx, moreRect.top + 32),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.text('推荐')).left,
      closeTo(before, 0.01),
      reason: '按钮热区不属于标签的横向滚动视口',
    );
    expect(more, 0, reason: '拖动不应触发「更多」');

    final first = _boardWell(tester, boardNames.first);
    final second = _boardWell(tester, boardNames[1]);
    final gap = Offset((first.right + second.left) / 2, first.center.dy);
    expect(second.left - first.right, closeTo(4, 0.01));
    expect(viewport.contains(gap), isTrue, reason: '拖动起点必须在标签视口内的空隙');
    await tester.dragFrom(gap, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.text('推荐')).left,
      lessThan(before - 60),
      reason: '标签视口内空隙处的横向拖动仍应滚动标签行',
    );
    expect(more, 0, reason: '拖动不应触发「更多」');
    expect(tester.takeException(), isNull);
  });

  testWidgets('重名榜名按出现顺序取值，不会错位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var selected = -1;
    var more = 0;
    // 生产数据榜名唯一，但 Finder 必须按出现顺序区分重复标签。
    const boardNames = ['推荐', '推荐', '推荐', '推荐', '推荐', '推荐', '推荐', '推荐', '推荐'];
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: boardNames,
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (i) => selected = i,
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final first = _boardWell(tester, boardNames[0], occurrence: 0);
    final second = _boardWell(tester, boardNames[1], occurrence: 1);
    expect(
      second.left,
      closeTo(first.right + 4, 0.01),
      reason: 'occurrence 必须区分先后：第二个标签紧跟在第一个之后',
    );
    expect(first.width, greaterThanOrEqualTo(48));
    expect(first.height, 48);
    await tester.tap(find.text('推荐').at(1));
    expect(selected, 1, reason: '重复名称的第二个标签必须单独可选');
    await tester.tapAt(_moreRect(tester).center);
    expect(more, 1, reason: '「更多」仍可单独点击');
    expect(tester.takeException(), isNull);
  });

  testWidgets('RTL 下榜签从右侧 gutter 起排，更多位于行尾且间距保持 4dp', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        Directionality(
          textDirection: TextDirection.rtl,
          child: ClassicHomeRankRail(
            title: '排行榜',
            names: const ['推荐榜', '完本榜'],
            selectedIndex: 0,
            books: [_book(1)],
            loading: false,
            onSelect: (_) {},
            onOpen: (_) {},
            onMore: () {},
          ),
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    final first = _boardWell(tester, '推荐榜');
    final second = _boardWell(tester, '完本榜');
    expect(first.right, closeTo(viewport.right, 0.01));
    expect(second.right, closeTo(first.left - 4, 0.01));
    expect(more.right, closeTo(viewport.left, 0.01));
    expect(more.left, closeTo(16, 0.01));
    expect(more.center.dy, closeTo(viewport.center.dy, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('3 字榜名横滚前后，「更多」上下沿点击均不切换标签', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var selected = -1;
    var more = 0;
    // 九个长榜名超出视口，也不能覆盖按钮的完整 48dp 热区。
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 9; i++) '榜单$i'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (i) => selected = i,
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final moreRect = _moreRect(tester);
    final viewport = tester.getRect(_rankTabViewport());
    expect(moreRect.height, greaterThanOrEqualTo(48));
    expect(viewport.top, closeTo(moreRect.top, 0.01));
    expect(viewport.bottom, closeTo(moreRect.bottom, 0.01));
    await tester.tapAt(Offset(moreRect.center.dx, moreRect.top + 2));
    expect(more, 1, reason: '「更多」热区上沿必须可点');
    await tester.tapAt(Offset(moreRect.center.dx, moreRect.bottom - 2));
    expect(selected, -1, reason: '「更多」下沿点击不能切换榜单');
    expect(more, 2, reason: '「更多」热区下沿必须可点');
    await tester.drag(find.text('榜单1'), const Offset(-1600, 0));
    await tester.pumpAndSettle();
    await tester.tapAt(Offset(moreRect.center.dx, moreRect.top + 2));
    expect(more, 3, reason: '滚到最右后「更多」上沿仍必须可点');
    await tester.tapAt(Offset(moreRect.center.dx, moreRect.bottom - 2));
    expect(selected, -1, reason: '末标签不能遮住「更多」下沿');
    expect(more, 4, reason: '滚到最右后「更多」下沿仍必须可点');
    await tester.tap(find.text('榜单9'));
    expect(selected, 8, reason: '末标签在自己的视口内仍可选择');
    expect(more, 4, reason: '点击末标签不应触发「更多」');
    expect(tester.takeException(), isNull);
  });

  testWidgets('textScale 0.8 下标签热区仍为 48dp，更多热区保持分离', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var more = 0;
    const boardNames = ['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'];
    await tester.pumpWidget(
      _classic(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(0.8)),
            child: ClassicHomeRankRail(
              title: '排行榜',
              names: boardNames,
              selectedIndex: 0,
              books: [for (var i = 1; i <= 3; i++) _book(i)],
              loading: false,
              onSelect: (_) {},
              onOpen: (_) {},
              onMore: () => more++,
            ),
          ),
        ),
      ),
    );
    final firstInk = _boardWell(tester, '推荐');
    expect(firstInk.width, greaterThanOrEqualTo(48));
    expect(firstInk.height, 48, reason: '文字缩小后标签热区仍为 48dp 高');
    final moreRect = _moreRect(tester);
    final viewport = tester.getRect(_rankTabViewport());
    expect(moreRect.top, closeTo(viewport.top, 0.01));
    expect(moreRect.bottom, closeTo(viewport.bottom, 0.01));
    expect(moreRect.left, closeTo(viewport.right, 0.01));
    await tester.tap(find.text('推荐'));
    await tester.tapAt(moreRect.center);
    expect(more, 1, reason: 'textScale 0.8 下「更多」热区仍可点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('榜签胶囊在 3 字 / 2 字 / 单字下均居中于热区且保持可点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final cases = <(List<String>, String, String)>[
      ([for (var i = 1; i <= 9; i++) '榜单$i'], '榜单1', '榜单9'),
      (['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'], '推荐', '完结'),
      (['榜', '单', '剧', '新', '热', '收', '连', '完', '终'], '榜', '终'),
    ];
    void expectCentered(String label) {
      final text = tester.getRect(find.text(label));
      final chip = _boardChip(tester, label);
      final well = _boardWell(tester, label);
      expect(
        chip.center.dx,
        closeTo(text.center.dx, 1),
        reason: '$label 的胶囊偏离文字中心 ${chip.center.dx - text.center.dx}dp',
      );
      expect(
        chip.center.dy,
        closeTo(well.center.dy, 0.5),
        reason: '$label 的胶囊应垂直居中于 48dp 热区',
      );
      expect(
        text.height,
        lessThan(chip.height),
        reason: '$label 的文字应保留胶囊上下内边距，不能被纵向拉满',
      );
      expect(
        text.center.dy,
        closeTo(chip.center.dy, 0.5),
        reason: '$label 的文字应垂直居中于选中胶囊',
      );
      expect(chip.height, closeTo(36, 0.01));
      expect(well.width, greaterThanOrEqualTo(48));
      expect(well.height, 48);
      expect(chip.left, greaterThanOrEqualTo(well.left));
      expect(chip.top, greaterThanOrEqualTo(well.top));
      expect(chip.right, lessThanOrEqualTo(well.right + 0.01));
      expect(chip.bottom, lessThanOrEqualTo(well.bottom + 0.01));
    }

    for (final (names, first, last) in cases) {
      await tester.pumpWidget(
        _classic(
          ClassicHomeRankRail(
            key: ValueKey('rank-chip-$first'),
            title: '排行榜',
            names: names,
            selectedIndex: 0,
            books: [for (var i = 1; i <= 3; i++) _book(i)],
            loading: false,
            onSelect: (_) {},
            onOpen: (_) {},
            onMore: () {},
          ),
        ),
      );
      expectCentered(first);
      await tester.drag(find.text(first), const Offset(-1600, 0));
      await tester.pumpAndSettle();
      expectCentered(last);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('点击中间榜签后选中填色与文字样式同步切换', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    const boardNames = ['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'];
    var selected = 0;
    await tester.pumpWidget(
      _classic(
        StatefulBuilder(
          builder: (context, setState) => ClassicHomeRankRail(
            title: '排行榜',
            names: boardNames,
            selectedIndex: selected,
            books: [for (var i = 1; i <= 3; i++) _book(i)],
            loading: false,
            onSelect: (i) => setState(() => selected = i),
            onOpen: (_) {},
            onMore: () {},
          ),
        ),
      ),
    );
    await tester.drag(find.text(boardNames.first), const Offset(-180, 0));
    await tester.pumpAndSettle();
    final mid = boardNames[4];
    final palette = HomePalette.of(
      tester.element(find.byType(ClassicHomeRankRail)),
    );
    Color chipColor(String name) =>
        (_boardChipWidget(tester, name).decoration! as BoxDecoration).color!;
    expect(chipColor(mid), Colors.transparent);
    expect(chipColor(boardNames.first), palette.ink);
    final beforeWell = _boardWell(tester, mid);
    await tester.tap(find.text(mid));
    await tester.pumpAndSettle();
    expect(selected, 4, reason: '点击中间标签应回调对应下标');
    expect(chipColor(mid), palette.ink);
    expect(chipColor(boardNames.first), Colors.transparent);
    expect(_boardTextStyle(tester, mid).fontWeight, FontWeight.w700);
    expect(_boardTextStyle(tester, mid).color, palette.canvas);
    final afterWell = _boardWell(tester, mid);
    expect(afterWell.height, beforeWell.height);
    expect(afterWell.center.dy, closeTo(beforeWell.center.dy, 0.01));
    expect(
      tester.getRect(find.text(mid)).center.dx,
      closeTo(_boardChip(tester, mid).center.dx, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('榜名不满屏时「更多」整块 48×48 都可点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var more = 0;
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 3; i++) '榜单$i'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () => more++,
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final moreRect = _moreRect(tester);
    expect(moreRect.top, closeTo(viewport.top, 0.01));
    expect(moreRect.bottom, closeTo(viewport.bottom, 0.01));
    expect(moreRect.left, closeTo(viewport.right, 0.01));
    expect(tester.getRect(find.text('榜单3')).right, lessThan(viewport.right));
    for (final dy in const [4.0, 24.0, 44.0]) {
      await tester.tapAt(Offset(moreRect.center.dx, moreRect.top + dy));
    }
    expect(more, 3, reason: '不满屏时「更多」热区的上/中/下都必须可点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('榜签行内的竖向拖动滚页面，不横滚榜签也不触发「更多」', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    var more = 0;
    const boardNames = ['推荐', '完本', '新书', '飙升', '热搜', '口碑', '收藏', '连载', '完结'];
    await tester.pumpWidget(
      _classic(
        SingleChildScrollView(
          child: Column(
            children: [
              ClassicHomeRankRail(
                title: '排行榜',
                names: boardNames,
                selectedIndex: 0,
                books: [for (var i = 1; i <= 3; i++) _book(i)],
                loading: false,
                onSelect: (_) {},
                onOpen: (_) {},
                onMore: () => more++,
              ),
              const SizedBox(height: 2000),
            ],
          ),
        ),
      ),
    );
    final railTop = tester.getRect(find.byType(ClassicHomeRankRail)).top;
    final railLeft = tester.getRect(find.text('推荐')).left;
    // 从榜签热区竖向拖动时，外层页面应赢得手势竞技场。
    await tester.dragFrom(
      _boardWell(tester, '推荐').center,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(ClassicHomeRankRail)).top,
      lessThan(railTop - 100),
      reason: '榜签行内的竖向拖动应滚动页面',
    );
    expect(
      tester.getRect(find.text('推荐')).left,
      closeTo(railLeft, 0.01),
      reason: '标签行不应横向滚动',
    );
    expect(more, 0, reason: '拖动不应触发「更多」');
    expect(tester.takeException(), isNull);
  });

  testWidgets('textScale 1.5 下单字榜签保留 48dp 热区且可横滑至末项', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(1.5)),
            child: ClassicHomeRankRail(
              title: '排行榜',
              names: const ['榜', '单', '剧', '新', '热', '收', '连', '完', '终'],
              selectedIndex: 0,
              books: [for (var i = 1; i <= 3; i++) _book(i)],
              loading: false,
              onSelect: (_) {},
              onOpen: (_) {},
              onMore: () {},
            ),
          ),
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    final firstWell = _boardWell(tester, '榜');
    expect(firstWell.left, closeTo(viewport.left, 0.01));
    expect(firstWell.height, 48);
    expect(firstWell.width, 48);
    expect(
      tester.getRect(find.text('榜')).center.dx,
      closeTo(_boardChip(tester, '榜').center.dx, 0.5),
    );
    await tester.drag(find.text('榜'), const Offset(-1600, 0));
    await tester.pumpAndSettle();
    final lastWell = _boardWell(tester, '终');
    expect(
      lastWell.right,
      closeTo(viewport.right, 0.01),
      reason: '滚到末端后最后一个热区停在更多热区左侧',
    );
    expect(lastWell.height, 48);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有 2 个榜名时左对齐且不拉伸', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: const ['推荐榜', '完本榜'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final firstInk = _boardWell(tester, '推荐榜');
    expect(
      firstInk.left,
      closeTo(viewport.left, 0.01),
      reason: '2 个榜名时首个热区从 gutter 开始',
    );
    expect(
      _boardWell(tester, '完本榜').right,
      lessThan(viewport.right),
      reason: '2 个榜名时不强行拉伸填满整行',
    );
    expect(_moreRect(tester).left, closeTo(viewport.right, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义 gutter 继续约束榜签、更多与卡片', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: const ['推荐榜', '完本榜'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
          gutter: 8,
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    final firstInk = _boardWell(tester, '推荐榜');
    expect(viewport.left, 8, reason: '榜签视口应从 gutter 8 开始');
    expect(more.right, closeTo(390 - 8, 0.01), reason: '更多入口应贴合 gutter 8');
    expect(firstInk.left, 8, reason: '榜签热区应从 gutter 8 开始');
    expect(tester.getRect(find.text('推荐榜')).left, closeTo(8 + 14, 0.01));
    expect(
      _boardWell(tester, '完本榜').right,
      lessThan(viewport.right),
      reason: '两个榜签不应拉伸填满视口',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('rank:book:榜书-1'))).left,
      closeTo(8, 0.01),
      reason: '卡片行必须与标签行共用同一个 gutter',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('单字榜签热区从 gutter 起排且文字居中于胶囊', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: const ['榜', '单', '剧'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final firstWell = _boardWell(tester, '榜');
    expect(firstWell.left, closeTo(viewport.left, 0.01));
    expect(firstWell.width, 48);
    expect(firstWell.height, 48);
    expect(
      tester.getRect(find.text('榜')).center.dx,
      closeTo(_boardChip(tester, '榜').center.dx, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('单字榜签滚到末端后热区停在右侧 gutter', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: const ['榜', '单', '剧', '新', '热', '收', '连', '完', '终'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    await tester.drag(find.text('榜'), const Offset(-1600, 0));
    await tester.pumpAndSettle();
    final lastWell = _boardWell(tester, '终');
    expect(lastWell.right, closeTo(viewport.right, 0.01));
    expect(lastWell.height, 48);
    expect(tester.takeException(), isNull);
  });

  testWidgets('榜签行在 textScale 0.8 / 1.5 下仍从两端 gutter 起止', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    for (final scale in const [0.8, 1.5]) {
      await tester.pumpWidget(
        _classic(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: ClassicHomeRankRail(
                key: ValueKey('rank-rail-scale-$scale'),
                title: '排行榜',
                names: [for (var i = 1; i <= 9; i++) '榜单$i'],
                selectedIndex: 0,
                books: [for (var i = 1; i <= 3; i++) _book(i)],
                loading: false,
                onSelect: (_) {},
                onOpen: (_) {},
                onMore: () {},
              ),
            ),
          ),
        ),
      );
      final viewport = tester.getRect(_rankTabViewport());
      expect(
        _boardWell(tester, '榜单1').left,
        closeTo(viewport.left, 0.01),
        reason: 'textScale $scale：首个热区从 gutter 开始',
      );
      await tester.drag(find.text('榜单1'), const Offset(-1600, 0));
      await tester.pumpAndSettle();
      expect(
        _boardWell(tester, '榜单9').right,
        closeTo(viewport.right, 0.01),
        reason: 'textScale $scale：末个热区停在更多热区左侧',
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('textScale 2.0 下胶囊随文字增长且不溢出 48dp 行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2.0)),
            child: ClassicHomeRankRail(
              title: '排行榜',
              names: const [
                '推荐',
                '完本',
                '新书',
                '飙升',
                '热搜',
                '口碑',
                '收藏',
                '连载',
                '完结',
              ],
              selectedIndex: 0,
              books: [_book(1)],
              loading: false,
              onSelect: (_) {},
              onOpen: (_) {},
              onMore: () {},
            ),
          ),
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final firstWell = _boardWell(tester, '推荐');
    final firstChip = _boardChip(tester, '推荐');
    final firstText = tester.getRect(find.text('推荐'));
    final more = _moreRect(tester);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    expect(firstWell.height, 48);
    expect(firstWell.width, greaterThanOrEqualTo(48));
    expect(firstChip.height, 36);
    expect(firstChip.width, closeTo(firstText.width + 28, 0.01));
    expect(
      firstText.center.dx,
      closeTo(firstChip.center.dx, 0.5),
      reason: '2.0× 下文字仍居中于胶囊',
    );
    expect(
      firstText.height,
      lessThan(firstChip.height),
      reason: '2.0× 下文字仍保留胶囊上下内边距',
    );
    expect(
      firstText.center.dy,
      closeTo(firstChip.center.dy, 0.5),
      reason: '2.0× 下文字仍垂直居中于胶囊',
    );
    await tester.drag(find.text('推荐'), const Offset(-1600, 0));
    await tester.pumpAndSettle();
    final lastWell = _boardWell(tester, '完结');
    expect(
      lastWell.right,
      closeTo(viewport.right, 0.01),
      reason: '2.0× 下滚到末端仍停在更多热区左侧',
    );
    expect(lastWell.height, 48);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏 320dp 下榜签行仍从两端 gutter 起止', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 9; i++) '榜单$i'],
          selectedIndex: 0,
          books: [for (var i = 1; i <= 3; i++) _book(i)],
          loading: false,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    expect(_boardWell(tester, '榜单1').left, closeTo(viewport.left, 0.01));
    await tester.drag(find.text('榜单1'), const Offset(-1600, 0));
    await tester.pumpAndSettle();
    expect(_boardWell(tester, '榜单9').right, closeTo(viewport.right, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading 态榜签行与更多同行且仍可横滑', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _classic(
        ClassicHomeRankRail(
          title: '排行榜',
          names: [for (var i = 1; i <= 9; i++) '榜单$i'],
          selectedIndex: 0,
          books: const [],
          loading: true,
          onSelect: (_) {},
          onOpen: (_) {},
          onMore: () {},
        ),
      ),
    );
    final viewport = tester.getRect(_rankTabViewport());
    final more = _moreRect(tester);
    expect(more.top, closeTo(viewport.top, 0.01));
    expect(more.bottom, closeTo(viewport.bottom, 0.01));
    expect(more.left, closeTo(viewport.right, 0.01));
    expect(_boardWell(tester, '榜单1').left, closeTo(viewport.left, 0.01));
    await tester.drag(find.text('榜单1'), const Offset(-1600, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(_boardWell(tester, '榜单9').right, closeTo(viewport.right, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading 态空榜名隐藏榜签，单榜名保留榜签，更多入口始终存在', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    // 数据未到时 names 可能是空列表或单个榜名：空列表不画榜签，单榜名仍保留
    // 榜签来标识当前榜单；loading 分支只画转圈，卡片列表也不存在。转圈是
    // 无限动画，用 pump 而不是 pumpAndSettle。
    final cases = <(String, List<String>)>[
      ('empty', const []),
      ('single', const ['推荐榜']),
    ];
    for (final (label, names) in cases) {
      await tester.pumpWidget(
        _classic(
          ClassicHomeRankRail(
            key: ValueKey('rank-rail-loading-$label'),
            title: '排行榜',
            names: names,
            selectedIndex: 0,
            books: const [],
            loading: true,
            onSelect: (_) {},
            onOpen: (_) {},
            onMore: () {},
          ),
        ),
      );
      await tester.pump();
      if (names.isEmpty) {
        expect(_rankTabViewport(), findsNothing, reason: '$label：空榜名不渲染榜签');
      } else {
        final viewport = tester.getRect(_rankTabViewport());
        expect(_boardWell(tester, names.single).height, 48);
        expect(_boardWell(tester, names.single).left, viewport.left);
      }
      expect(
        find.byKey(const Key('classic_home_rank_rail')),
        findsNothing,
        reason: '$label：loading 态不应渲染卡片列表',
      );
      final more = _moreRect(tester);
      expect(more.width, 48);
      expect(more.height, 48);
      expect(find.text('排行榜'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'classic loading, error and stream footer have no archive vocabulary',
    (tester) async {
      await tester.pumpWidget(
        _classic(
          SingleChildScrollView(
            child: Column(
              children: [
                const ClassicHomeFeedLoading(),
                ClassicHomeFeedError(
                  headline: '故事还在路上',
                  message: '暂时无法加载推荐，稍后再试一次。',
                  detail: 'offline',
                  onRetry: () async {},
                ),
                const ClassicHomeStreamFooter.loading(),
                ClassicHomeStreamFooter.retry(onRetry: () {}),
                const ClassicHomeStreamFooter.done(),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(HomeCode), findsNothing);
      expect(find.text('正在刷新内容'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('加载中...'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsOneWidget);
      expect(find.text('已显示全部内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'home top row hides the default source and presents search plus category',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        for (final size in const [
          Size(320, 800),
          Size(390, 844),
          Size(412, 915),
        ]) {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                homeProvider.overrideWith(
                  () => HomeNotifier(
                    homepageLoader:
                        ({
                          int tabType = 2,
                          int offset = 0,
                          String? sessionId,
                        }) async => const HomepagePage(
                          items: [],
                          nextOffset: null,
                          sessionId: null,
                        ),
                    searchLoader: (query, {int page = 1}) async => const [],
                  ),
                ),
              ],
              child: MaterialApp(
                theme: ThemeData.light().copyWith(
                  extensions: const [AppStyleTokens.classic()],
                ),
                home: const HomePage(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('榜单'), findsNothing);
          expect(find.text('短剧题材发现'), findsNothing);

          final source = find.byKey(const Key('home_source_switcher_button'));
          final search = find.byKey(const Key('home_search_button'));
          final category = find.byKey(const Key('home_category_button'));
          expect(source, findsNothing);
          expect(find.text('默认书源'), findsNothing);
          expect(find.bySemanticsLabel('当前书源：默认书源，切换书源'), findsNothing);

          final searchRect = tester.getRect(search);
          final categoryRect = tester.getRect(category);
          expect(searchRect.left, 16);
          expect(categoryRect.left - searchRect.right, 8);
          expect(categoryRect.right, size.width - 16);
          expect(searchRect.width, greaterThan(200));
          expect(searchRect.center.dy, closeTo(categoryRect.center.dy, 0.5));
          expect(searchRect.height, HomeHero.searchBarHeight);
          expect(categoryRect.width, 44);
          expect(categoryRect.height, 44);

          final palette = HomePalette.of(tester.element(search));
          final searchDeco =
              tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: search,
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration!
                  as BoxDecoration;
          final categoryDeco =
              tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: category,
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration!
                  as BoxDecoration;
          expect(searchDeco.color, palette.searchBar);
          expect(searchDeco.border, isNotNull);
          expect(categoryDeco.color, palette.searchBar);
          expect(categoryDeco.border, isNotNull);
          final searchIcon = tester.widget<Icon>(
            find.descendant(
              of: search,
              matching: find.byIcon(LucideIcons.search),
            ),
          );
          expect(searchIcon.color, palette.accentFill);
          expect(find.byIcon(LucideIcons.layout_grid), findsOneWidget);
          expect(find.byKey(const Key('home_theme_button')), findsNothing);
          expect(tester.takeException(), isNull);
        }
        await tester.binding.setSurfaceSize(null);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('dark classic home search and board chips use dark palette', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              usesLocalTabs: true,
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [for (var i = 1; i <= 12; i++) _book(i)],
                    cells: [_rankCell()],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(
            extensions: const [AppStyleTokens.classic()],
          ),
          home: const HomePage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final palette = HomePalette.of(tester.element(find.byType(HomePage)));
    expect(palette.dark, isTrue);
    final search = find.byKey(const Key('home_search_button'));
    final category = find.byKey(const Key('home_category_button'));
    expect(find.byKey(const Key('home_source_switcher_button')), findsNothing);

    BoxDecoration surfaceDecoration(Finder target) {
      final container = tester.widget<Container>(
        find.descendant(of: target, matching: find.byType(Container)).first,
      );
      return container.decoration! as BoxDecoration;
    }

    for (final target in [search, category]) {
      final decoration = surfaceDecoration(target);
      expect(decoration.color, palette.searchBar);
      expect(decoration.borderRadius, BorderRadius.circular(16));
      final border = decoration.border! as Border;
      expect(border.top.color, palette.line);
      expect(border.top.width, 0.8);
    }
    final searchIcon = tester.widget<Icon>(
      find.descendant(of: search, matching: find.byIcon(LucideIcons.search)),
    );
    expect(searchIcon.color, palette.accentFill);
    final categoryIcon = tester.widget<Icon>(
      find.descendant(
        of: category,
        matching: find.byIcon(LucideIcons.layout_grid),
      ),
    );
    expect(categoryIcon.color, palette.ink);

    final selectedChip =
        _boardChipWidget(tester, '推荐榜').decoration! as BoxDecoration;
    final unselectedChip =
        _boardChipWidget(tester, '完本榜').decoration! as BoxDecoration;
    expect(selectedChip.color, palette.ink);
    expect(_boardTextStyle(tester, '推荐榜').color, palette.canvas);
    expect(unselectedChip.color, Colors.transparent);
    expect(_boardTextStyle(tester, '完本榜').color, palette.muted);
    expect(tester.takeException(), isNull);
  });
}
