import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/home/home_archive.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';
import 'package:fqapp/widgets/home/home_rank_shelf.dart';
import 'package:fqapp/widgets/home/home_skeleton.dart';

void main() {
  testWidgets(
    'manju, manga and audio tabs show the matching feed after insertion',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      MediaItem item(String label) => MediaItem(
        id: label,
        title: '$label 作品',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: HomeNotifier.tabKinds[label]!,
      );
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
                    }) async => HomepagePage(
                      items: [
                        item(
                          HomeNotifier.tabTypes.entries
                              .firstWhere((entry) => entry.value == tabType)
                              .key,
                        ),
                      ],
                      nextOffset: null,
                      sessionId: null,
                    ),
                searchLoader: (query, {int page = 1}) async => [
                  SearchTab(title: query, items: [item(query)], hasMore: false),
                ],
              ),
            ),
          ],
          child: const MaterialApp(home: HomePage()),
        ),
      );
      await tester.pumpAndSettle();
      for (final label in ['漫剧', '漫画', '听书']) {
        final index = HomeNotifier.tabs.indexOf(label);
        final tab = find.byKey(ValueKey('home_category_$index'));
        await tester.ensureVisible(tab);
        await tester.pumpAndSettle();
        await tester.tap(tab);
        await tester.pumpAndSettle();
        expect(find.text('$label 作品'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('外部 ScrollController 能驱动首页回顶部（底部栏重复点击的依据）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    // 壳层持有控制器：官方「重复点底部首页 tab 回顶部」发生在底部栏，
    // 不在页内，所以首页必须能把控制器交出去（issue：首页回顶部）。
    final controller = ScrollController();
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
                  }) async => HomepagePage(
                    items: [
                      for (var i = 0; i < 40; i++)
                        MediaItem(
                          id: 'i$i',
                          title: '作品 $i',
                          cover: '',
                          author: '',
                          badge: '',
                          ep: '',
                          kind: 'book',
                        ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: MaterialApp(home: HomePage(scrollController: controller)),
      ),
    );
    await tester.pumpAndSettle();

    final feed = find.byKey(const Key('home_feed'));
    await tester.drag(feed, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(controller.position.pixels, greaterThan(0));

    // 壳层就是这样回顶部的（官方 scrollToPosition(0) 的等价动作）。
    controller.jumpTo(controller.position.minScrollExtent);
    await tester.pumpAndSettle();
    expect(controller.position.pixels, 0);
    expect(tester.takeException(), isNull);
  });

  for (final rank in [false, true]) {
    testWidgets('墨水屏兜底网格保留正常书籍且不回填短剧（空榜单 $rank）', (tester) async {
      addTearDown(() => einkModeNotifier.value = false);
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      MediaItem card(String title, [String kind = 'book']) => MediaItem(
        id: title,
        title: title,
        kind: kind,
        cover: '',
        author: '',
        badge: '',
        ep: '',
      );
      final book = card('独立图书');
      final series = card('被错标的剧集');
      final page = HomepagePage(
        items: [book, series],
        cells: [
          HomeCell(
            showType: 384,
            name: '短剧',
            id: 'drama',
            style: const {},
            items: [series],
            children: const [],
          ),
          if (rank)
            HomeCell(
              showType: 511,
              name: '排行榜',
              id: 'rank',
              style: const {},
              items: [card('短剧榜首', 'video')],
              children: const [],
            ),
        ],
        nextOffset: null,
        sessionId: null,
      );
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
                    }) async => page,
                searchLoader: (query, {int page = 1}) async => [],
              ),
            ),
          ],
          child: const MaterialApp(home: HomePage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('被错标的剧集'), findsOneWidget);
      einkModeNotifier.value = true;
      await tester.pumpAndSettle();
      expect(find.text('被错标的剧集'), findsNothing);
      expect(find.text('短剧榜首'), findsNothing);
      expect(find.text('独立图书'), findsOneWidget);
      einkModeNotifier.value = false;
      await tester.pumpAndSettle();
      expect(find.text('被错标的剧集'), findsOneWidget);
    });
  }

  testWidgets('墨水屏过滤推荐中的短剧子区块和混合榜单里的视频', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    await tester.binding.setSurfaceSize(const Size(420, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    MediaItem item(String title, [String kind = 'book']) => MediaItem(
      id: title,
      title: title,
      kind: kind,
      cover: '',
      author: '',
      badge: '',
      ep: '',
    );
    HomeCell block(
      String name,
      List<MediaItem> items, {
      int type = 384,
      List<HomeCell> children = const [],
    }) => HomeCell(
      id: name,
      name: name,
      showType: type,
      style: const {},
      items: items,
      children: children,
    );
    final book = item('保留的小说');
    final cells = [
      block('排行榜', [item('视频榜首', 'video'), item('动画榜首', 'manju')], type: 511),
      block(
        '推荐',
        [book],
        children: [
          // 即使上游没有正确标记卡片种类，也应移除整个短剧区块。
          block('短剧', [item('短剧区块内的卡片')]),
        ],
      ),
    ];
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
                  }) async => HomepagePage(
                    items: [book],
                    cells: cells,
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('短剧区块内的卡片'), findsOneWidget);
    expect(find.text('视频榜首'), findsWidgets);
    einkModeNotifier.value = true;
    await tester.pumpAndSettle();
    expect(find.text('短剧区块内的卡片'), findsNothing);
    expect(find.text('视频榜首'), findsNothing);
    expect(find.text('动画榜首'), findsNothing);
    expect(find.text('保留的小说'), findsOneWidget);
    einkModeNotifier.value = false;
    await tester.pumpAndSettle();
    expect(find.text('短剧区块内的卡片'), findsOneWidget);
  });

  testWidgets('首页按上游区块渲染：排行榜条 + 猜你喜欢网格', (tester) async {
    // 视口要高：排行榜区块在猜你喜欢上面，矮屏会把后面的区块挤出视口，
    // find 默认只看可见节点。
    await tester.binding.setSurfaceSize(const Size(400, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    MediaItem book(String id, String title) => MediaItem(
      id: id,
      title: title,
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );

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
                  }) async => HomepagePage(
                    items: [
                      book('r1', '榜单书一'),
                      book('r2', '榜单书二'),
                      book('c1', '猜你喜欢一'),
                      book('c2', '猜你喜欢二'),
                    ],
                    cells: [
                      HomeCell(
                        showType: 511,
                        name: '排行榜',
                        id: '',
                        style: const {},
                        items: const [],
                        children: [
                          HomeCell(
                            showType: 512,
                            name: '',
                            id: '',
                            style: const {},
                            items: [book('r1', '榜单书一')],
                            children: const [],
                          ),
                          HomeCell(
                            showType: 512,
                            name: '',
                            id: '',
                            style: const {},
                            items: [book('r2', '榜单书二')],
                            children: const [],
                          ),
                        ],
                      ),
                      HomeCell(
                        showType: 384,
                        name: '猜你喜欢',
                        id: '',
                        style: const {},
                        items: const [],
                        children: [
                          HomeCell(
                            showType: 385,
                            name: '',
                            id: '',
                            style: const {},
                            items: [book('c1', '猜你喜欢一'), book('c2', '猜你喜欢二')],
                            children: const [],
                          ),
                        ],
                      ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    // 排行榜标题在；卡片流合并进一个「为你推荐」段落，上游的「猜你喜欢」
    // 这个名字不再出现。
    expect(find.text('排行榜'), findsWidgets);
    expect(find.text('猜你喜欢'), findsNothing);
    expect(find.text('为你推荐'), findsOneWidget);
    // 排行榜预览是立体书架：书脊阵列由 CustomPainter 画，书名和翻页器
    // 在书架下方，名次仍然是真实的榜单顺序。
    expect(find.byType(HomeRankShelf), findsOneWidget);
    expect(find.text('01 / 02'), findsOneWidget);
    // 卡片都在（榜单书 + 书卡流，流无标题、无话题卡）。
    expect(find.text('榜单书一'), findsWidgets);
    expect(find.text('猜你喜欢一'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非「推荐」分类也按自己的区块渲染', (tester) async {
    // 官方 m0 对每个 tab_type 一视同仁地建区块，所以「经典」「漫画」这些
    // 分类同样渲染自己那份 cell_data，而不是退回旧的「今日焦点 + 值得一看」
    // 管线。
    await tester.binding.setSurfaceSize(const Size(400, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    MediaItem book(String id, String title) => MediaItem(
      id: id,
      title: title,
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );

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
                  }) async => HomepagePage(
                    items: [book('c1', '经典书一'), book('c2', '经典书二')],
                    cells: [
                      HomeCell(
                        showType: 384,
                        name: '经典必读',
                        id: '',
                        style: const {},
                        items: const [],
                        children: [
                          HomeCell(
                            showType: 385,
                            name: '',
                            id: '',
                            style: const {},
                            items: [book('c1', '经典书一'), book('c2', '经典书二')],
                            children: const [],
                          ),
                        ],
                      ),
                    ],
                    tabs: const [
                      HomeTabItem(type: 2, title: '推荐'),
                      HomeTabItem(type: 11, title: '经典'),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    // 先切到「经典」（服务端下标 1）。
    await tester.tap(find.byKey(const ValueKey('home_category_1')));
    await tester.pumpAndSettle();

    // 区块的卡片并进当前分类的书架；但这张网格就是页面第一段，不再用分类名
    // 当分区头——顶栏已经选中「经典」，再写一遍是重复。
    expect(find.byType(HomeSectionLabel), findsNothing);
    expect(find.text('经典必读'), findsNothing);
    expect(find.text('经典书一'), findsWidgets);
    // 旧管线的东西不该出现。
    expect(find.text('值得一看'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('推荐 tab 书卡流照常渲染：无标题、无话题卡', (tester) async {
    // 书荒广场话题卡已在解析层删除；流的标题按 m0.java case 82 强制隐
    // 藏。卡片本身照常渲染。
    await tester.binding.setSurfaceSize(const Size(400, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    MediaItem book(String id, String title) => MediaItem(
      id: id,
      title: title,
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );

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
                  }) async => HomepagePage(
                    items: [book('c1', '猜你喜欢一'), book('c2', '猜你喜欢二')],
                    cells: [
                      HomeCell(
                        showType: 384,
                        name: '猜你喜欢',
                        id: '',
                        // 线上响应可能不带 hide_title——流类型必须无条件隐藏。
                        style: const {},
                        items: const [],
                        children: [
                          HomeCell(
                            showType: 385,
                            name: '',
                            id: '',
                            style: const {},
                            items: [book('c1', '猜你喜欢一'), book('c2', '猜你喜欢二')],
                            children: [],
                          ),
                        ],
                      ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    // 书卡都在，标题与话题卡不出现。
    expect(find.text('猜你喜欢一'), findsWidgets);
    expect(find.text('猜你喜欢二'), findsWidgets);
    expect(find.text('猜你喜欢'), findsNothing);
    expect(find.text('书荒广场'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.8]) {
    testWidgets('search hint fits a narrow phone at text scale $scale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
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
                    }) async => HomepagePage(
                      items: [],
                      nextOffset: null,
                      sessionId: null,
                    ),
                searchLoader: (query, {int page = 1}) async => [],
              ),
            ),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const HomePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 顶栏在窄屏大字号下也要放得下：店名不换行、两个圆形入口不溢出。
      expect(find.text(HomeMasthead.brand), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const Key('home_search_button'))).right,
        lessThanOrEqualTo(320),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a long homepage error can be scrolled to retry successfully', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final message = List.filled(60, '服务暂时不可用，请稍后重试。').join();
    var failing = true;
    var homepageRequests = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader:
                  ({int tabType = 2, int offset = 0, String? sessionId}) async {
                    // Count the novel stream only: the combined feed also asks
                    // the manju stream (24) for its manju group, which is not
                    // what this retry assertion is about.
                    if (tabType == 2) homepageRequests++;
                    if (failing) throw ApiException(message);
                    return const HomepagePage(
                      items: [],
                      nextOffset: null,
                      sessionId: null,
                    );
                  },
              searchLoader: (query, {int page = 1}) async {
                if (failing) throw ApiException(message);
                return [];
              },
            ),
          ),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: const HomePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    expect(tester.takeException(), isNull);
    // 冷启动失败不再整页替换：顶栏和分类条还在，用户可以直接换个分类。
    expect(find.byKey(const Key('home_search_button')), findsOneWidget);
    expect(find.byKey(const ValueKey('home_category_0')), findsOneWidget);
    final scrollable = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    );
    expect(
      tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
      greaterThan(0),
    );
    expect(find.text('重试').hitTestable(), findsNothing);
    await tester.scrollUntilVisible(
      find.text('重试'),
      400,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('重试').hitTestable(), findsOneWidget);

    failing = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(homepageRequests, 2);
    expect(find.text('暂无内容'), findsOneWidget);
    expect(find.text(message), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('听书续页失败保留原内容，只在流尾显示重试', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final homepageRequests = <({int offset, String? sessionId})>[];
    final audioOffsets = <int>[];
    var failedAt12 = false;
    MediaItem audio(String id) => MediaItem(
      id: id,
      title: '听书 $id',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'audio',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              initialTabIndex: HomeNotifier.tabs.indexOf('听书'),
              usesLocalTabs: true,
              homepageLoader:
                  ({int tabType = 2, int offset = 0, String? sessionId}) async {
                    if (tabType != 5) {
                      return const HomepagePage(
                        items: [],
                        nextOffset: null,
                        sessionId: null,
                      );
                    }
                    homepageRequests.add((
                      offset: offset,
                      sessionId: sessionId,
                    ));
                    if (offset == 0) {
                      return HomepagePage(
                        items: [
                          for (var index = 0; index < 12; index++)
                            audio('first-$index'),
                        ],
                        cells: const [
                          HomeCell(
                            showType: 337,
                            name: '听书',
                            id: '',
                            style: {},
                            items: [],
                            children: [],
                          ),
                        ],
                        nextOffset: 12,
                        sessionId: 'audio-session',
                        answeredTabType: 5,
                        tabScoped: true,
                      );
                    }
                    if (offset == 12 && !failedAt12) {
                      failedAt12 = true;
                      throw StateError('听书下一页暂时不可用');
                    }
                    if (offset == 12) {
                      return HomepagePage(
                        items: [audio('second-0')],
                        cells: const [],
                        nextOffset: null,
                        sessionId: 'audio-session',
                        answeredTabType: 5,
                        tabScoped: true,
                      );
                    }
                    return const HomepagePage(
                      items: [],
                      nextOffset: null,
                      sessionId: null,
                    );
                  },
              searchLoader: (query, {int page = 1}) async => const [],
              audioSearchLoader: ({int offset = 0}) async {
                audioOffsets.add(offset);
                return const [];
              },
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomePage)),
    );
    expect(container.read(homeProvider).items, hasLength(12));
    expect(find.text('听书 first-0'), findsOneWidget);
    expect(find.text('加载失败，点击重试'), findsNothing);

    await tester.drag(
      find.byKey(const Key('home_feed')),
      const Offset(0, -2000),
    );
    await tester.pumpAndSettle();
    expect(homepageRequests, [
      (offset: 0, sessionId: null),
      (offset: 12, sessionId: 'audio-session'),
    ]);
    expect(audioOffsets, isEmpty, reason: '听书续页失败时不回退搜索');
    expect(find.text('加载失败，点击重试').hitTestable(), findsOneWidget);
    expect(find.text('暂时无法加载推荐，稍后再试一次。'), findsNothing);
    expect(container.read(homeProvider).items, hasLength(12));

    await tester.tap(find.text('加载失败，点击重试'));
    await tester.pumpAndSettle();
    expect(homepageRequests, [
      (offset: 0, sessionId: null),
      (offset: 12, sessionId: 'audio-session'),
      (offset: 12, sessionId: 'audio-session'),
    ], reason: '重试必须用原 offset 与 session，不退回首屏');
    expect(audioOffsets, isEmpty);
    expect(find.text('听书 second-0'), findsOneWidget);
    expect(find.text('加载失败，点击重试'), findsNothing);
    expect(container.read(homeProvider).items, hasLength(13));
    expect(tester.takeException(), isNull);
  });

  testWidgets('听书首屏分类流失败时明确报错并可重试，不调用搜索兜底', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final homepageOffsets = <int>[];
    final audioSearchOffsets = <int>[];
    final searchCalls = <String>[];
    var audioStreamAttempts = 0;
    MediaItem audio(String id) => MediaItem(
      id: id,
      title: '听书 $id',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'audio',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              initialTabIndex: HomeNotifier.tabs.indexOf('听书'),
              usesLocalTabs: true,
              homepageLoader:
                  ({int tabType = 2, int offset = 0, String? sessionId}) async {
                    if (tabType != 5) {
                      return const HomepagePage(
                        items: [],
                        nextOffset: null,
                        sessionId: null,
                      );
                    }
                    homepageOffsets.add(offset);
                    audioStreamAttempts++;
                    if (audioStreamAttempts == 1) {
                      throw StateError('听书分类流暂时不可用');
                    }
                    return HomepagePage(
                      items: [
                        for (var index = 0; index < 12; index++)
                          audio('retry-$index'),
                      ],
                      cells: const [
                        HomeCell(
                          showType: 337,
                          name: '听书',
                          id: '',
                          style: {},
                          items: [],
                          children: [],
                        ),
                      ],
                      nextOffset: null,
                      sessionId: null,
                      answeredTabType: 5,
                      tabScoped: true,
                    );
                  },
              searchLoader: (query, {int page = 1}) async {
                searchCalls.add(query);
                return const [];
              },
              audioSearchLoader: ({int offset = 0}) async {
                audioSearchOffsets.add(offset);
                return const [];
              },
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomePage)),
    );
    expect(audioStreamAttempts, 1);
    expect(container.read(homeProvider).items, isEmpty);
    expect(container.read(homeProvider).error, '加载失败，请稍后重试');
    expect(find.text('暂时无法加载听书，稍后再试一次。'), findsOneWidget);
    expect(find.text('加载失败，请稍后重试'), findsOneWidget);
    expect(audioSearchOffsets, isEmpty);
    expect(searchCalls, isEmpty);

    await tester.ensureVisible(find.text('重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(audioStreamAttempts, 2);
    expect(homepageOffsets, [0, 0]);
    expect(find.text('听书 retry-0'), findsOneWidget);
    expect(find.text('暂时无法加载听书，稍后再试一次。'), findsNothing);
    expect(audioSearchOffsets, isEmpty, reason: '重试仍只走分类流');
    expect(searchCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('two initial empty pages continue loading until items appear', (
    tester,
  ) async {
    final offsets = <int>[];
    final secondPage = Completer<HomepagePage>();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader:
                  ({int tabType = 2, int offset = 0, String? sessionId}) async {
                    // Manju has its own stream (24) in the combined feed; keep
                    // it out of this test's cursor tracking.
                    if (tabType != 2) {
                      return const HomepagePage(
                        items: [],
                        nextOffset: null,
                        sessionId: null,
                      );
                    }
                    offsets.add(offset);
                    if (offset == 1) return secondPage.future;
                    return HomepagePage(
                      items: [
                        if (offset == 2)
                          MediaItem(
                            id: 'later-book',
                            title: '后续小说',
                            cover: '',
                            author: '',
                            badge: '',
                            ep: '',
                            kind: 'book',
                          ),
                      ],
                      nextOffset: offset == 0 ? 1 : null,
                      sessionId: 'session',
                    );
                  },
              searchLoader: (query, {int page = 1}) async => [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(offsets, [0, 1]);
    // Cold first load paints the `cmc.xml` skeleton with an explicit status,
    // rather than leaving a blank-looking placeholder.
    expect(find.byType(HomeSkeleton), findsOneWidget);
    expect(find.text('正在加载首页推荐…'), findsOneWidget);
    expect(find.text('暂无内容'), findsNothing);

    secondPage.complete(
      HomepagePage(items: [], nextOffset: 2, sessionId: 'session'),
    );
    await tester.pump();
    await tester.pump();
    expect(offsets, [0, 1]);
    expect(find.byType(HomeSkeleton), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(offsets, [0, 1, 2]);
    expect(find.text('后续小说'), findsOneWidget);
    expect(find.text('暂无内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('short fast pages continue loading without a scroll event', (
    tester,
  ) async {
    final offsets = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader:
                  ({int tabType = 2, int offset = 0, String? sessionId}) async {
                    // The combined feed also reads the manju stream (24) for its
                    // manju group; keep it empty so this test tracks the novel
                    // stream's cursor only.
                    if (tabType != 2) {
                      return const HomepagePage(
                        items: [],
                        nextOffset: null,
                        sessionId: null,
                      );
                    }
                    offsets.add(offset);
                    return HomepagePage(
                      items: [
                        MediaItem(
                          id: '$offset',
                          title: '小说 $offset',
                          cover: '',
                          author: '',
                          badge: '',
                          ep: '',
                          kind: 'book',
                        ),
                      ],
                      nextOffset: offset < 3 ? offset + 1 : null,
                      sessionId: 'session',
                    );
                  },
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();
    for (var tick = 0; tick < 5; tick++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    }
    expect(offsets, [0, 1, 2, 3]);
    // The hero and featured card push the grid below the fold, so scroll the
    // feed until the lazily-built card enters the viewport. The tab strip is
    // a horizontal Scrollable too, so match the vertical feed by axis.
    final feedScrollable = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(
      find.text('小说 3'),
      300,
      scrollable: feedScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('小说 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('the home tab bar follows theme changes from HomePage', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final mode = ValueNotifier(ThemeMode.light);
    addTearDown(mode.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<ThemeMode>(
        valueListenable: mode,
        builder: (context, themeMode, _) => ProviderScope(
          overrides: [
            homeProvider.overrideWith(
              () => HomeNotifier(
                homepageLoader:
                    ({
                      int tabType = 2,
                      int offset = 0,
                      String? sessionId,
                    }) async => HomepagePage(
                      items: [
                        MediaItem(
                          id: '1',
                          title: '小说 1',
                          cover: '',
                          author: '',
                          badge: '',
                          ep: '',
                          kind: 'book',
                        ),
                      ],
                      nextOffset: null,
                      sessionId: null,
                    ),
                searchLoader: (query, {int page = 1}) async => const [],
              ),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(brightness: Brightness.light),
            darkTheme: ThemeData(brightness: Brightness.dark),
            themeMode: themeMode,
            home: const HomePage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Color canvasOf() {
      final box = tester
          .widgetList<DecoratedBox>(
            find.ancestor(
              of: find.byKey(const ValueKey('home_category_0')),
              matching: find.byType(DecoratedBox),
            ),
          )
          .first;
      return (box.decoration as BoxDecoration).color!;
    }

    expect(canvasOf(), const HomePalette(false).canvas);
    mode.value = ThemeMode.dark;
    await tester.pumpAndSettle();
    expect(canvasOf(), const HomePalette(true).canvas);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横向手势在首页分类之间切换', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              // 只放一条卡片：空列表会落到骨架屏，那里的循环动画永远 settle
              // 不下来。
              homepageLoader:
                  ({
                    int tabType = 2,
                    int offset = 0,
                    String? sessionId,
                  }) async => HomepagePage(
                    items: [
                      MediaItem(
                        id: 'a',
                        title: '推荐 作品',
                        cover: '',
                        author: '',
                        badge: '',
                        ep: '',
                        kind: 'book',
                      ),
                    ],
                    nextOffset: null,
                    sessionId: null,
                  ),
              // 搜索发现也可能在加载时被拉一次：给空表，别落到真 ApiClient。
              searchLoader: (query, {int page = 1}) async => <SearchTab>[],
            ),
          ),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomePage)),
      listen: false,
    );
    expect(container.read(homeProvider).tabIndex, 0);

    await tester.drag(
      find.byKey(const Key('home_feed')),
      const Offset(-260, 0),
    );
    await tester.pumpAndSettle();
    expect(container.read(homeProvider).tabIndex, 1);

    // 回到首个分类，再往右滑：边界只给阻尼位移，不环绕到末位分类。
    await tester.drag(find.byKey(const Key('home_feed')), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(container.read(homeProvider).tabIndex, 0);
    await tester.drag(find.byKey(const Key('home_feed')), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(container.read(homeProvider).tabIndex, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'failed pagination keeps its retry footer after returning to a tab',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final offsets = <int>[];
      var failNextPage = true;
      MediaItem item(String id, String kind) => MediaItem(
        id: id,
        title: id,
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: kind,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            homeProvider.overrideWith(
              () => HomeNotifier(
                initialTabIndex: 1,
                homepageLoader:
                    ({
                      int tabType = 2,
                      int offset = 0,
                      String? sessionId,
                    }) async {
                      if (tabType != 2) {
                        return HomepagePage(
                          items: [item('other-tab', 'video')],
                          nextOffset: null,
                          sessionId: null,
                        );
                      }
                      offsets.add(offset);
                      if (offset == 10 && failNextPage) {
                        failNextPage = false;
                        throw ApiException(
                          'pagination temporarily unavailable',
                        );
                      }
                      return HomepagePage(
                        items: [item('novel-$offset', 'book')],
                        nextOffset: offset == 0 ? 10 : null,
                        sessionId: null,
                      );
                    },
                searchLoader: (query, {int page = 1}) async => [],
              ),
            ),
          ],
          child: const MaterialApp(home: HomePage()),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomePage)),
        listen: false,
      );
      if (container.read(homeProvider).error == null) {
        await container.read(homeProvider.notifier).loadMore();
        await tester.pumpAndSettle();
      }
      expect(offsets, [0, 10]);
      expect(find.text('加载失败，点击重试').hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('home_category_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home_category_1')));
      await tester.pumpAndSettle();

      final retry = find.text('加载失败，点击重试').hitTestable();
      expect(retry, findsOneWidget);
      expect(offsets, [
        0,
        10,
      ], reason: 'returning must keep the explicit retry');
      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(offsets, [
        0,
        10,
        10,
      ], reason: 'the footer retries the failed cursor');
      expect(find.text('novel-0'), findsWidgets);
      expect(find.text('novel-10'), findsWidgets);
      expect(find.text('加载失败，点击重试'), findsNothing);
      expect(find.text('已经到底了').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
