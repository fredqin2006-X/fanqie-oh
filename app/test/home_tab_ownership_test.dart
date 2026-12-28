import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/home_feed_cache.dart';

/// 听书首屏只走分类流（`tab_type=5`）：请求失败、上游回答的是别的分类、
/// 或这一页没有可用卡片时直接报错给重试，不再回退到听书搜索接口。
/// 首屏之后的续页仍走听书搜索的独立游标，失败时保留已加载内容。
///
/// 这里逐条钉住：
///
/// * 响应声明自己属于别的分类时，整页拒绝并报错（区块和卡片都不认领）；
/// * 追加页同样要认领归属，不能把别的分类的下一页接进来；
/// * 搜索分页只认点名本分类的桶，混合桶（综合）只喂书籍类；
/// * 解析层不再退到「第一个带 cell_data 的项」。
void main() {
  setUp(() => HomeFeedCache.hiveReady = false);
  tearDown(() => HomeFeedCache.hiveReady = false);

  final audioIndex = HomeNotifier.tabs.indexOf('听书');

  group('a page answered for another tab is refused', () {
    test('听书首页收到推荐的回答时报错且不调用搜索兜底', () async {
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async {
                if (tabType == 2) {
                  return _page(
                    items: [_item('recommended')],
                    cells: [_cell(384, '猜你喜欢')],
                  );
                }
                if (tabType != 5) {
                  return _page(items: [], cells: []);
                }
                // 上游这次回答的是推荐流：被回答项 `tab_type=2`，但顶层分类表
                // 里「听书」那一项也在（只是空的）。
                return _page(
                  items: [_item('novel-page')],
                  cells: [_cell(511, '排行榜'), _cell(384, '猜你喜欢')],
                  nextOffset: 12,
                  sessionId: 'session',
                  tabs: const [
                    HomeTabItem(type: 2, title: '推荐'),
                    HomeTabItem(type: 5, title: '听书'),
                  ],
                  answeredTabType: 2,
                  tabScoped: true,
                );
              },
          searchLoader: (query, {int page = 1}) async => const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return [
              SearchTab(
                title: '听书',
                items: [_item('audio-1', kind: 'audio')],
                hasMore: true,
                nextOffset: offset + 10,
              ),
            ];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      notifier.selectTab(audioIndex);
      await _flush();

      final state = container.read(provider);
      expect(state.tabIndex, audioIndex);
      expect(state.items, isEmpty, reason: '别的分类的卡片一张都不能进来');
      expect(state.cells, isEmpty, reason: '推荐流的排行榜/猜你喜欢不能画进听书');
      expect(state.error, isNotNull, reason: '分类流答错分类时必须明确报错');
      expect(state.hasMore, isFalse);
      expect(audioOffsets, isEmpty, reason: '听书首屏不再走搜索接口兜底');
    });

    test('分类表在但没有一项是我们的，同样拒绝', () async {
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                  tabType == 5
                  ? _page(
                      items: [_item('novel-page')],
                      cells: [_cell(511, '排行榜')],
                      nextOffset: 12,
                      sessionId: null,
                      tabs: const [HomeTabItem(type: 2, title: '推荐')],
                      tabScoped: true,
                    )
                  : _page(items: [], cells: []),
          searchLoader: (query, {int page = 1}) async => const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return const [];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      // 「全部」推荐流为空时会走降级混排，其中包含听书搜索；这里只观察切到
      // 听书分类之后的首屏请求。
      audioOffsets.clear();
      notifier.selectTab(audioIndex);
      await _flush();

      final state = container.read(provider);
      expect(state.items, isEmpty);
      expect(state.cells, isEmpty);
      expect(state.error, isNotNull, reason: '分类表没有本分类时首屏直接报错');
      expect(audioOffsets, isEmpty);
    });

    test('听书续页使用分类流游标，只追加分类流结果，不调用搜索', () async {
      final homepageRequests =
          <({int tabType, int offset, String? sessionId})>[];
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async {
                if (tabType != 5) return _page(items: [], cells: []);
                homepageRequests.add((
                  tabType: tabType,
                  offset: offset,
                  sessionId: sessionId,
                ));
                return switch (offset) {
                  0 => _page(
                    items: [_item('audio-1', kind: 'audio')],
                    cells: [_cell(337, '听书')],
                    nextOffset: 12,
                    sessionId: 'audio-session',
                    answeredTabType: 5,
                    tabScoped: true,
                  ),
                  12 => _page(
                    items: [_item('audio-2', kind: 'audio')],
                    cells: const [],
                    nextOffset: 24,
                    sessionId: 'audio-session',
                    answeredTabType: 5,
                    tabScoped: true,
                  ),
                  _ => _page(
                    items: [_item('audio-3', kind: 'audio')],
                    cells: const [],
                    nextOffset: null,
                    sessionId: 'audio-session',
                    answeredTabType: 5,
                    tabScoped: true,
                  ),
                };
              },
          searchLoader: (query, {int page = 1}) async => const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return [
              SearchTab(
                title: '听书',
                items: [_item('audio-search', kind: 'audio')],
              ),
            ];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      // 「全部」推荐流为空时会走降级混排，其中包含听书搜索；这里只观察切到
      // 听书分类之后的请求。
      audioOffsets.clear();
      notifier.selectTab(audioIndex);
      await _flush();
      expect(container.read(provider).items.map((i) => i.id), ['audio-1']);
      expect(homepageRequests, [(tabType: 5, offset: 0, sessionId: null)]);

      await notifier.loadMore();
      var state = container.read(provider);
      expect(state.items.map((i) => i.id), ['audio-1', 'audio-2']);
      expect(state.cells.map((c) => c.showType), [337]);
      expect(state.error, isNull);
      expect(state.hasMore, isTrue);
      expect(homepageRequests.last, (
        tabType: 5,
        offset: 12,
        sessionId: 'audio-session',
      ));
      expect(audioOffsets, isEmpty, reason: '听书续页不再调用搜索接口');

      await notifier.loadMore();
      state = container.read(provider);
      expect(state.items.map((i) => i.id), ['audio-1', 'audio-2', 'audio-3']);
      expect(homepageRequests.last, (
        tabType: 5,
        offset: 24,
        sessionId: 'audio-session',
      ));
      expect(state.hasMore, isFalse);
      expect(audioOffsets, isEmpty);
    });
  });

  group('audiobook first screen only uses the category stream', () {
    test('分类流失败时直接报错，重试只重拉分类流，不调用搜索', () async {
      final homepageOffsets = <int>[];
      final audioOffsets = <int>[];
      final searchCalls = <String>[];
      var attempts = 0;
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          initialTabIndex: audioIndex,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async {
                if (tabType != 5) return _page(items: [], cells: []);
                homepageOffsets.add(offset);
                attempts++;
                if (attempts == 1) {
                  throw ApiException('听书分类流暂时不可用');
                }
                return _page(
                  items: [_item('audio-retry', kind: 'audio')],
                  cells: [_cell(337, '听书')],
                  answeredTabType: 5,
                  tabScoped: true,
                );
              },
          searchLoader: (query, {int page = 1}) async {
            searchCalls.add(query);
            return const [];
          },
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return const [];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      var state = container.read(provider);
      expect(attempts, 1);
      expect(state.items, isEmpty);
      expect(state.error, '听书分类流暂时不可用');
      expect(state.hasMore, isFalse);
      expect(audioOffsets, isEmpty);
      expect(searchCalls, isEmpty);

      await notifier.retryLoadMore();
      state = container.read(provider);
      expect(attempts, 2);
      expect(homepageOffsets, [0, 0]);
      expect(state.items.map((item) => item.id), ['audio-retry']);
      expect(state.error, isNull);
      expect(audioOffsets, isEmpty);
      expect(searchCalls, isEmpty);
    });

    test('分类流返回空页时明确报错，不调用搜索', () async {
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          initialTabIndex: audioIndex,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                  tabType == 5
                  ? _page(items: [], cells: [], nextOffset: 12)
                  : _page(items: [], cells: []),
          searchLoader: (query, {int page = 1}) async => const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return [
              SearchTab(
                title: '听书',
                items: [_item('audio-search', kind: 'audio')],
              ),
            ];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      final state = container.read(provider);
      expect(state.items, isEmpty);
      expect(state.error, isNotNull, reason: '分类流没给卡片时必须报错而不是空页');
      expect(state.hasMore, isFalse);
      expect(audioOffsets, isEmpty, reason: '空首屏不能自动滑进搜索分页');
    });

    test('分类流只有无卡片区块时同样报错', () async {
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          initialTabIndex: audioIndex,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                  tabType == 5
                  ? _page(
                      items: [],
                      cells: [_cell(337, '爆款网文听听看')],
                      nextOffset: 12,
                      answeredTabType: 5,
                      tabScoped: true,
                    )
                  : _page(items: [], cells: []),
          searchLoader: (query, {int page = 1}) async => const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            return [
              SearchTab(
                title: '听书',
                items: [_item('audio-search', kind: 'audio')],
              ),
            ];
          },
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      final state = container.read(provider);
      expect(state.items, isEmpty);
      expect(state.error, isNotNull);
      expect(state.hasMore, isFalse);
      expect(audioOffsets, isEmpty);
    });
  });

  test('没有分类表的响应仍按本分类处理（老后端兼容）', () async {
    final provider = NotifierProvider<HomeNotifier, HomeState>(
      () => HomeNotifier(
        usesLocalTabs: true,
        homepageLoader:
            ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                tabType == 5
                ? _page(
                    items: [_item('audio-legacy', kind: 'audio')],
                    cells: [_cell(337, '听书')],
                  )
                : _page(items: [], cells: []),
        searchLoader: (query, {int page = 1}) async => const [],
      ),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(provider.notifier);

    await notifier.load();
    notifier.selectTab(audioIndex);
    await _flush();

    expect(container.read(provider).items.map((i) => i.id), ['audio-legacy']);
  });

  test('没有分类表、却带着推荐那一族区块的页也拒绝', () async {
    // 靶场里另一条通道：第二次响应干脆不带 `tab_item`（一个裸的推荐页）。
    // 没有分类表就无法证明归属，但区块族会暴露它：511 排行榜 + 384 猜你喜欢
    // 是书籍轴的区块，听书从来只下发 337。
    final audioOffsets = <int>[];
    final provider = NotifierProvider<HomeNotifier, HomeState>(
      () => HomeNotifier(
        usesLocalTabs: true,
        homepageLoader:
            ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                tabType == 5
                ? _page(
                    items: [_item('novel-page')],
                    cells: [_cell(511, '排行榜'), _cell(384, '猜你喜欢')],
                    nextOffset: 12,
                  )
                : _page(items: [], cells: []),
        searchLoader: (query, {int page = 1}) async => query == '听书'
            ? [
                SearchTab(
                  title: '听书',
                  items: [_item('audio-1', kind: 'audio')],
                ),
              ]
            : const [],
        audioSearchLoader: ({int offset = 0}) async {
          audioOffsets.add(offset);
          return [
            SearchTab(
              title: '听书',
              items: [_item('audio-1', kind: 'audio')],
            ),
          ];
        },
      ),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(provider.notifier);

    await notifier.load();
    // 忽略「全部」降级混排里的听书搜索，只观察切到听书分类之后的行为。
    audioOffsets.clear();
    notifier.selectTab(audioIndex);
    await _flush();

    final state = container.read(provider);
    expect(state.items, isEmpty);
    expect(state.cells, isEmpty, reason: '推荐那一族的区块不能画进听书');
    expect(state.error, isNotNull, reason: '区块族不匹配时首屏直接报错');
    expect(audioOffsets, isEmpty, reason: '听书首屏不再回退搜索');
  });

  group('the search fallback only borrows its own bucket', () {
    test('全部降级混排里的听书不会借「综合」桶里的卡片', () async {
      final audioOffsets = <int>[];
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          // 「全部」推荐流不可用时降级混排；听书来源仍走搜索，但只认自己
          // 点名的桶，不能借「综合」桶里的推荐/小说卡片。
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                  throw StateError('分类流不可用'),
          searchLoader: (query, {int page = 1}) async => query == '短剧'
              ? [
                  SearchTab(
                    title: '短剧',
                    items: [_item('video-1', kind: 'video')],
                  ),
                ]
              : const [],
          audioSearchLoader: ({int offset = 0}) async {
            audioOffsets.add(offset);
            // 搜索第 2 页只回「综合」，里面是推荐/小说卡片（这里故意标成 audio，
            // 用来证明拦截靠的是分桶身份，而不是卡片自称的种类）。
            return [
              SearchTab(
                title: '综合',
                items: [_item('novel-in-mixed-bucket', kind: 'audio')],
              ),
            ];
          },
          mangaSearchLoader: ({int offset = 0}) async => const [],
          manjuSearchLoader: ({int offset = 0}) async => const [],
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();

      expect(container.read(provider).items.map((i) => i.id), ['video-1']);
      expect(audioOffsets, [0]);
    });

    test('混合桶仍然可以喂书籍类（小说兜底不变）', () async {
      final provider = NotifierProvider<HomeNotifier, HomeState>(
        () => HomeNotifier(
          usesLocalTabs: true,
          homepageLoader:
              ({int tabType = 2, int offset = 0, String? sessionId}) async =>
                  throw StateError('recommendations unavailable'),
          searchLoader: (query, {int page = 1}) async => [
            SearchTab(title: '综合', items: [_item('novel-$page')]),
          ],
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      notifier.selectTab(HomeNotifier.tabs.indexOf('小说'));
      await _flush();

      expect(container.read(provider).items.map((i) => i.id), ['novel-1']);
    });
  });

  test('分类表没声明 tab_index 时不再拿别人的区块', () {
    final cells = parseHomeCells({
      'data': {
        'tab_item': [
          {
            'tab_type': 2,
            'title': '推荐',
            'cell_data': [
              {'show_type': 511, 'cell_name': '排行榜'},
            ],
          },
          {'tab_type': 5, 'title': '听书'},
        ],
      },
    });
    expect(cells, isEmpty, reason: '不知道哪一项被回答时，宁可不给区块，也不要拿推荐流的排行榜');
  });

  test('听书续页失败保留首屏，并从原游标重试', () async {
    final homepageRequests = <({int offset, String? sessionId})>[];
    final audioOffsets = <int>[];
    var attemptsAt12 = 0;
    final provider = NotifierProvider<HomeNotifier, HomeState>(
      () => HomeNotifier(
        usesLocalTabs: true,
        initialTabIndex: audioIndex,
        homepageLoader:
            ({int tabType = 2, int offset = 0, String? sessionId}) async {
              if (tabType != 5) return _page(items: [], cells: []);
              homepageRequests.add((offset: offset, sessionId: sessionId));
              if (offset == 0) {
                return _page(
                  items: [_item('audio-first', kind: 'audio')],
                  cells: [_cell(337, '听书')],
                  nextOffset: 12,
                  sessionId: 'audio-session',
                  answeredTabType: 5,
                  tabScoped: true,
                );
              }
              if (offset == 12) {
                if (attemptsAt12++ == 0) {
                  throw StateError('听书分类流暂时不可用');
                }
                return _page(
                  items: [_item('audio-second', kind: 'audio')],
                  cells: const [],
                  nextOffset: 24,
                  sessionId: 'audio-session',
                  answeredTabType: 5,
                  tabScoped: true,
                );
              }
              return _page(
                items: [_item('audio-third', kind: 'audio')],
                cells: const [],
                nextOffset: null,
                sessionId: 'audio-session',
                answeredTabType: 5,
                tabScoped: true,
              );
            },
        searchLoader: (query, {int page = 1}) async => const [],
        audioSearchLoader: ({int offset = 0}) async {
          audioOffsets.add(offset);
          return [
            SearchTab(
              title: '听书',
              items: [_item('audio-search', kind: 'audio')],
            ),
          ];
        },
      ),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(provider.notifier);

    await notifier.load();
    await notifier.loadMore();

    expect(homepageRequests, [
      (offset: 0, sessionId: null),
      (offset: 12, sessionId: 'audio-session'),
    ]);
    expect(container.read(provider).items.map((item) => item.id), [
      'audio-first',
    ]);
    expect(container.read(provider).error, isNotNull);
    expect(container.read(provider).hasMore, isFalse);
    expect(audioOffsets, isEmpty);

    await notifier.retryLoadMore();

    expect(homepageRequests, [
      (offset: 0, sessionId: null),
      (offset: 12, sessionId: 'audio-session'),
      (offset: 12, sessionId: 'audio-session'),
    ], reason: '重试必须复用失败时的 offset 与 session，而不是退回首屏');
    expect(container.read(provider).items.map((item) => item.id), [
      'audio-first',
      'audio-second',
    ]);
    expect(container.read(provider).error, isNull);
    expect(container.read(provider).hasMore, isTrue);

    await notifier.loadMore();

    expect(homepageRequests.last, (offset: 24, sessionId: 'audio-session'));
    expect(container.read(provider).items.map((item) => item.id), [
      'audio-first',
      'audio-second',
      'audio-third',
    ]);
    expect(container.read(provider).hasMore, isFalse);
    expect(audioOffsets, isEmpty);
  });
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

HomepagePage _page({
  required List<MediaItem> items,
  required List<HomeCell> cells,
  int? nextOffset,
  String? sessionId,
  List<HomeTabItem> tabs = const [],
  int? answeredTabType,
  bool tabScoped = false,
}) => HomepagePage(
  items: items,
  cells: cells,
  nextOffset: nextOffset,
  sessionId: sessionId,
  tabs: tabs,
  answeredTabType: answeredTabType,
  tabScoped: tabScoped,
);

HomeCell _cell(int showType, String name) => HomeCell(
  showType: showType,
  name: name,
  id: '',
  style: const {},
  items: const [],
  children: const [],
);

MediaItem _item(String id, {String kind = 'book'}) => MediaItem(
  id: id,
  title: id,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: kind,
);
