import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/home_cell.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';
import '../services/frame_stats.dart';
import '../services/backend_transport.dart';
import '../services/drama_feature_preferences.dart';
import '../services/home_feed_cache.dart';
import '../services/home_page_affinity.dart';
import '../services/user_facing_error.dart';

typedef HomepageLoader =
    Future<HomepagePage> Function({int tabType, int offset, String? sessionId});

/// 生产加载器（[ApiClient.homepagePage]）的形状。
///
/// 顶栏选中下标是这一页自己的状态，测试里的 loader 只关心 `tabType`，
/// 所以注入点保持 [HomepageLoader] 的宽签名，真正要下发的下标在
/// [_loadInitial] / [_loadNext] 里按形状喂给生产加载器。
typedef HomepageLoaderWithIndex =
    Future<HomepagePage> Function({
      int tabType,
      int offset,
      String? sessionId,
      int? tabIndex,
      int? lastTabIndex,
    });
typedef SearchTabsLoader =
    Future<List<SearchTab>> Function(String query, {int page});
typedef CategorySearchLoader = Future<List<SearchTab>> Function({int offset});

enum HomeLoadStage { initial, append }

/// One tab's request and continuation state. A failure keeps its retry target
/// with the message instead of masquerading as an exhausted cursor.
sealed class HomePagination {
  const HomePagination();

  bool get isLoading => switch (this) {
    HomePaginationLoading(stage: HomeLoadStage.initial) => true,
    _ => false,
  };

  bool get isLoadMore => switch (this) {
    HomePaginationLoading(stage: HomeLoadStage.append) => true,
    _ => false,
  };

  bool get hasMore => switch (this) {
    HomePaginationReady() || HomePaginationLoading() => true,
    HomePaginationFailed() || HomePaginationExhausted() => false,
  };

  String? get error => switch (this) {
    HomePaginationFailed(:final message) => message,
    HomePaginationReady() ||
    HomePaginationLoading() ||
    HomePaginationExhausted() => null,
  };
}

final class HomePaginationReady extends HomePagination {
  const HomePaginationReady();
}

final class HomePaginationLoading extends HomePagination {
  const HomePaginationLoading(this.stage);

  final HomeLoadStage stage;
}

final class HomePaginationFailed extends HomePagination {
  const HomePaginationFailed(this.message, {required this.stage});

  final String message;
  final HomeLoadStage stage;
}

final class HomePaginationExhausted extends HomePagination {
  const HomePaginationExhausted();
}

/// Immutable view-model of the home recommendation feed.
class HomeState {
  final List<MediaItem> items;

  /// The same page keeping upstream block boundaries (see [HomeCell]).
  ///
  /// Empty when the payload had no recognisable blocks, or when the page came
  /// from the disk cache. Callers that render blocks must fall back to [items]
  /// rather than showing nothing.
  final List<HomeCell> cells;

  /// 这份 [cells] 属于哪个顶栏分类（加载它的那个 tab 的下标）。
  ///
  /// 渲染区块前必须拿它和 [tabIndex] 比一次：上游曾把 `tab_index` 写死成 0，
  /// 于是「听书」里画出了推荐榜。请求侧已经修好，这里让数据自己声明归属，
  /// 页面就不必猜这份区块是谁的。`null` 表示来源没有声明（旧快照/测试构造），
  /// 此时按原来的方式照常渲染。
  final int? cellsTabIndex;

  final int tabIndex;

  /// 服务端下发的顶栏分类（`data.tab_item`）。空时调用方用 [HomeNotifier.tabs]
  /// 的本地兜底表。
  final List<HomeTabItem> tabs;

  final HomePagination pagination;

  bool get isLoading => pagination.isLoading;
  bool get isLoadMore => pagination.isLoadMore;
  bool get hasMore => pagination.hasMore;
  String? get error => pagination.error;

  const HomeState({
    this.items = const [],
    this.cells = const [],
    this.cellsTabIndex,
    this.tabs = const [],
    this.tabIndex = 0,
    this.pagination = const HomePaginationReady(),
  });

  HomeState copyWith({
    List<MediaItem>? items,
    List<HomeCell>? cells,
    int? cellsTabIndex,
    bool clearCellsTabIndex = false,
    List<HomeTabItem>? tabs,
    int? tabIndex,
    HomePagination? pagination,
  }) {
    return HomeState(
      items: items ?? this.items,
      cells: cells ?? this.cells,
      // 区块换了归属要能一起改；没给就沿用上一次的归属。
      cellsTabIndex: clearCellsTabIndex
          ? null
          : (cellsTabIndex ?? this.cellsTabIndex),
      tabs: tabs ?? this.tabs,
      tabIndex: tabIndex ?? this.tabIndex,
      pagination: pagination ?? this.pagination,
    );
  }
}

/// Mutable pagination state owned by exactly one tab.
class _TabFeed {
  List<MediaItem> items = [];

  /// Upstream blocks for the current page; empty when none were recognised.
  List<HomeCell> cells = [];

  /// 追加页的书：区块管线渲染 `cells`，而分页响应不再带区块结构，新拉的
  /// 书若只进 [items] 就永远进不了网格。这里按去重顺序攒着，发布 state
  /// 时在全部原始区块之后形成一个唯一的流区块（见 [cellsForView]）。
  final List<MediaItem> appendedStreamItems = [];

  /// 服务端下发的顶栏分类，跟区块一起按整页替换（分页响应里只有第一页
  /// 带 `tab_item`，跟其他光标字段一样不能在追加时被空值冲掉）。
  List<HomeTabItem> tabs = [];
  int offset = 0;
  String? sessionId;
  int searchPage = 0;
  Map<String, int> searchPages = const {};
  Map<String, int> searchOffsets = const {};
  bool manjuSearchExhausted = false;
  bool mangaSearchExhausted = false;
  bool audioSearchExhausted = false;
  final Set<String> seen = {};
  bool recommendExhausted = false;
  HomePagination pagination = const HomePaginationReady();
  bool get hasMore => pagination.hasMore;
  bool loaded = false;

  /// 上一次 load 的响应没落地（被切分类取消、或页面已换）：列表里可能是
  /// 快照种子而不是新数据，下次进入要回源。`loaded` 区分不了这种情况——
  /// 快照在 await 之前就铺了 items，取消时 `loaded` 仍是假但 items 非空。
  bool stale = false;

  /// The video card the user is currently on, reported by the video page as it
  /// renders. Persisted so the next cold start can resume from it (officially
  /// the landing cache keeps one video plus its position,
  /// `recordNextVideoData`, and consumes it once on the first response).
  String? lastVid;

  /// Set when a video load seeded its list from the snapshot's resume point;
  /// the first network response then appends instead of replacing (official
  /// `onMoreDataLoaded` path, `Te` → `uf`), and is cleared right after.
  String? resumedVid;

  void reset() {
    items = [];
    cells = [];
    appendedStreamItems.clear();
    _viewCache = null;
    offset = 0;
    sessionId = null;
    searchPage = 0;
    searchPages = const {};
    searchOffsets = const {};
    manjuSearchExhausted = false;
    mangaSearchExhausted = false;
    audioSearchExhausted = false;
    seen.clear();
    recommendExhausted = false;
    pagination = const HomePaginationReady();
    loaded = false;
    stale = false;
    // A cancelled load must not leave its resume intent behind; lastVid is
    // deliberately kept — it tracks the card on screen across refreshes.
    resumedVid = null;
  }

  /// 发布给 UI 的区块：追加页作为唯一的尾部卡片流。
  ///
  /// 上游的 339 书卡位于 385 的 children 里，而 flatten 会先返回 items。
  /// 若把追加卡写进原 385.items，它们会排到所有旧 children 前面；有多个
  /// 385 时还会把同一批卡复制到每个区块。独立的尾部 385 保持原始区块
  /// 不变，并让页面去重后的卡片顺序严格成为「原卡片 → 追加卡片」。
  ///
  /// 结果按需缓存：切回一个分类时 `selectTab` 会再读一次，若每次都拼一份
  /// 新列表，页面那边「数据没变就复用 body」的判据永远不成立，切一次就
  /// 重建一次整页。缓存随 `reset()` 与追加一并失效。
  List<HomeCell>? _viewCache;

  List<HomeCell> cellsForView() {
    if (appendedStreamItems.isEmpty) return cells;
    final cached = _viewCache;
    if (cached != null) return cached;
    return _viewCache = [
      ...cells,
      HomeCell(
        showType: kHomeCellDoubleRowFeedShowType,
        name: '',
        id: '',
        style: const {},
        items: List<MediaItem>.unmodifiable(appendedStreamItems),
        children: const [],
      ),
    ];
  }
}

class _FetchedFeed {
  final List<MediaItem> items;

  /// Upstream blocks, when this page came from the bookstore tab feed.
  /// Empty for search/other sources, which have no block structure.
  final List<HomeCell> cells;

  /// 服务端下发的顶栏分类；空表示这页没带 `tab_item`。
  final List<HomeTabItem> tabs;
  final int? nextOffset;
  final String? sessionId;
  final int searchPage;
  final Map<String, int> searchPages;
  final Map<String, int> searchOffsets;
  final bool manjuSearchExhausted;
  final bool mangaSearchExhausted;
  final bool audioSearchExhausted;
  final bool searchCanAdvance;
  final bool recommendExhausted;
  final bool hasMore;

  const _FetchedFeed({
    required this.items,
    this.cells = const [],
    this.tabs = const [],
    required this.nextOffset,
    required this.sessionId,
    required this.searchPage,
    this.searchPages = const {},
    this.searchOffsets = const {},
    this.manjuSearchExhausted = false,
    this.mangaSearchExhausted = false,
    this.audioSearchExhausted = false,
    this.searchCanAdvance = false,
    required this.recommendExhausted,
    required this.hasMore,
  });
}

class _Attempt<T> {
  final T? value;
  final Object? error;

  const _Attempt.value(T this.value) : error = null;
  const _Attempt.error(this.error) : value = null;
  const _Attempt.skipped() : value = null, error = null;
}

// 隐藏时不发起独立的视频请求。跳过不算成功，也不推进翻页游标。
Future<_Attempt<T>> _attemptDrama<T>(Future<T> Function() load) =>
    DramaFeaturePreferences.visible
    ? _attempt(load())
    : Future.value(_Attempt<T>.skipped());

Future<_Attempt<T>> _attempt<T>(Future<T> future) async {
  try {
    return _Attempt<T>.value(await future);
  } catch (error) {
    return _Attempt<T>.error(error);
  }
}

/// The manju group of the combined feed, with the search cursor state that
/// continues it once the uncursored recommendation stream runs out.
typedef _AllManjuGroup = ({
  List<MediaItem> items,
  int? searchOffset,
  bool searchCanAdvance,
  bool searchExhausted,
  bool hasMore,
});

/// The manju group once the previous page already exhausted its search cursor:
/// empty, with no page left to advance to.
const _AllManjuGroup _emptyManjuGroup = (
  items: <MediaItem>[],
  searchOffset: null,
  searchCanAdvance: false,
  searchExhausted: true,
  hasMore: false,
);

/// A mixed short-drama feed may advance while every card on the page belongs
/// to another media type. Follow a few such pages, then use the search fallback
/// (and its real empty state when necessary) instead of leaving pagination
/// permanently enabled.
const int _maxFilteredVideoPages = 3;

/// Loads and pages the homepage feeds. Each async operation captures its tab
/// and feed before the first await, so switching tabs can never redirect a
/// late response into a different tab's cache.
class HomeNotifier extends Notifier<HomeState> {
  static const tabs = ['全部', '小说', '短剧', '漫剧', '漫画', '听书', '短篇', '视频'];
  static const tabKinds = {
    '小说': 'book',
    '短剧': 'video',
    '漫剧': 'manju',
    '漫画': 'manga',
    '听书': 'audio',
    '短篇': 'ugc',
    // The 短剧 tab's 推荐 channel. `BookstoreTabType.video_feed = 16`; the
    // bookstore strip happens to label 16 「视频」, while the seriesmall tab
    // shows the same feed under 「推荐」 (用户截图与 ap3.xml 的兜底名都如此).
    '视频': 'video',
  };
  static const tabTypes = {
    '小说': 2,
    '短剧': 8,
    '漫剧': 24,
    '漫画': 9,
    '听书': 5,
    '视频': 16,
  };

  /// 服务端 `tab_type`（官方 `BookstoreTabType`）→ 卡片种类。
  ///
  /// 服务端下发的 `data.tab_item` 有 11 项（推荐/小说/经典/知识/听书/看剧/
  /// 视频/短篇/漫画/新书/商城），与本地分类表既不同长也不同序。若用本地
  /// 表按服务端下标取名字，点「经典」（服务端下标 2）会去拉 `tab_type=8`
  /// （短剧）——串台。所以索引落在服务端表内时，种类与 `tab_type` 都从那一项
  /// 自己的类型推。
  static const _kindByTabType = <int, String>{
    2: 'book', // recommend
    3: 'book', // new_book
    5: 'audio', // audio
    8: 'video', // video_episode（看剧）
    9: 'manga', // comic
    11: 'book', // classic
    12: 'book', // knowledge2
    15: 'book', // ecom_book
    16: 'video', // video_feed
    24: 'manju', // dynamic_comic
    25: 'book', // novel
    31: 'book', // latest_published_book
    103: 'book', // ugc_story（短篇）
  };

  /// 一个顶栏分类的身份：显示名、卡片种类、要请求的 `tab_type`。
  ///
  /// [tabType] 为 null 表示这一项没有可请求的书城流（官方 `female`/`male`
  /// 这类性别入口），只能走搜索兜底。
  ///
  /// 索引口径由 [usesLocalTabs] 决定，**不能靠 state.tabs 是否为空来猜**：
  /// 短剧页（`dramaProvider`）用本地表下标驱动自己的频道条，它的 state.tabs
  /// 同样会被服务端那 11 项填满，若跟着服务端下标解析，它的「短剧」（本地 2）
  /// 就会变成服务端的「经典」。
  ({String name, String kind, int? tabType}) identityOf(int tabIndex) {
    final server = state.tabs;
    if (!usesLocalTabs && tabIndex >= 0 && tabIndex < server.length) {
      final tab = server[tabIndex];
      final type = tab.type;
      return (
        name: tab.title,
        kind: _kindByTabType[type] ?? 'book',
        // 0/1 是官方 female/male 性别入口，没有对应的书城流。
        tabType: type <= 1 ? null : type,
      );
    }
    final name = tabIndex >= 0 && tabIndex < tabs.length
        ? tabs[tabIndex]
        : tabs.first;
    return (
      name: name,
      kind: tabKinds[name] ?? 'book',
      tabType: tabTypes[name],
    );
  }

  bool _supportsVideoResume(int tabIndex) {
    final identity = identityOf(tabIndex);
    return resumeVideoFeed &&
        identity.kind == 'video' &&
        identity.tabType == 16;
  }

  final HomepageLoaderWithIndex _indexedHomepageLoader;
  final SearchTabsLoader _searchLoader;
  final CategorySearchLoader _audioSearchLoader;
  final CategorySearchLoader _mangaSearchLoader;
  final CategorySearchLoader _manjuSearchLoader;

  /// 拉一页首页流，带上顶栏选中下标——上游按 `tab_index` 决定回哪个分类
  /// 的区块。测试注入的加载器在构造期已适配成同一形状（多余参数被忽略）。
  ///
  /// [tabIndex] 缺省取当前顶栏选中项，而不是传进来的 `tabType` 对应的位置：
  /// 「全部」在内部是以小说（`tab_type=2`）去拉的，顶栏上却停在第 0 项，
  /// 拿 `tabType` 反推会把 2 报成 1。
  Future<HomepagePage> _fetchHomepage({
    required int tabType,
    int? tabIndex,
    int offset = 0,
    String? sessionId,
  }) => _indexedHomepageLoader(
    tabType: tabType,
    offset: offset,
    sessionId: sessionId,
    tabIndex: tabIndex ?? state.tabIndex,
    lastTabIndex: _lastTabIndex,
  );

  /// 这一页能不能当成本分类的载荷（判定与日志都在 [homePageAffinity]）。
  ///
  /// 上游的回答不可信时（回答别的分类、或区块族与分类轴不匹配）整页拒绝：
  /// 拿它当自己这份，就是真机上「听书」里画出推荐/小说的排行榜与猜你喜欢，
  /// 再经 `_forceKind` 把小说变成「听书」。
  bool _answersTab(HomepagePage page, int tabType, String kind) =>
      homePageAffinity(page, tabType: tabType, kind: kind) ==
      HomePageAffinity.ours;

  final HomeFeedCache? _feedCache;
  final int initialTabIndex;

  /// 顶栏下标的口径：`true` 表示这一页的分类条由本地 [tabs] 表驱动。
  ///
  /// 短剧页（[dramaProvider]）的频道条是本地表下标拼的
  /// （`drama_page.dart` 的 `dramaChannels` 全用 `HomeNotifier.tabs.indexOf`），
  /// 而它的 `state.tabs` 同样会被服务端那 11 项填满。若跟着服务端下标解析，
  /// 它的「短剧」（本地下标 2）就会变成服务端的「经典」——所以这一页必须
  /// 固定走本地表，不能靠 `state.tabs` 空不空来猜。
  final bool usesLocalTabs;

  /// Whether this feed has a playable video surface that reports the visible
  /// card through [noteCurrentVid]. A `video` kind alone is not enough: only
  /// `tab_type=16` plays inline; the 8/4 video categories render grids.
  final bool resumeVideoFeed;

  /// Keep mixed-feed manju cards typed as manju so a caller can route them to
  /// the matching directory/player flow. The standard short-drama feed keeps
  /// its existing normalization by default.
  final bool keepManjuInVideoFeed;

  HomeNotifier({
    /// 只关心 `tabType` 的加载器（测试注入点）。给了它就不再看下标，所以
    /// 这里在构造期直接把它适配成带下标的形状。
    HomepageLoader? homepageLoader,

    /// 需要顶栏下标的加载器；缺省走 [ApiClient.homepagePage]。
    HomepageLoaderWithIndex? indexedHomepageLoader,
    SearchTabsLoader? searchLoader,
    CategorySearchLoader? audioSearchLoader,
    CategorySearchLoader? mangaSearchLoader,
    CategorySearchLoader? manjuSearchLoader,
    HomeFeedCache? feedCache,
    this.initialTabIndex = 0,
    this.usesLocalTabs = false,
    this.resumeVideoFeed = false,
    this.keepManjuInVideoFeed = false,
  }) : _feedCache = feedCache ?? HomeFeedCache.instance,
       // 注入的 loader 只认 `tabType`；生产路径要额外带上顶栏下标，所以
       // 缺省时直接用带下标的那个（见 [HomepageLoaderWithIndex]）；注入的
       // 测试加载器只认 `tabType`，这里补一层适配，多余的下标参数丢弃。
       _indexedHomepageLoader =
           indexedHomepageLoader ??
           (homepageLoader == null
               ? ApiClient.instance.homepagePage
               : ({
                   int tabType = 2,
                   int offset = 0,
                   String? sessionId,
                   int? tabIndex,
                   int? lastTabIndex,
                 }) => homepageLoader(
                   tabType: tabType,
                   offset: offset,
                   sessionId: sessionId,
                 )),
       _searchLoader = searchLoader ?? ApiClient.instance.searchTabs,
       _audioSearchLoader =
           audioSearchLoader ??
           (searchLoader == null
               ? _searchAudio
               : ({int offset = 0}) =>
                     searchLoader('听书', page: offset ~/ 10 + 1)),
       _mangaSearchLoader =
           mangaSearchLoader ??
           (searchLoader == null
               ? _searchManga
               : ({int offset = 0}) =>
                     searchLoader('漫画', page: offset ~/ 10 + 1)),
       _manjuSearchLoader =
           manjuSearchLoader ??
           (searchLoader == null
               ? _searchManju
               : ({int offset = 0}) =>
                     searchLoader('漫剧', page: offset ~/ 10 + 1));

  static Future<List<SearchTab>> _searchAudio({int offset = 0}) =>
      ApiClient.instance.searchTabs('听书', tabType: 2, offset: offset);

  Future<List<SearchTab>> _requestAudioSearch({int offset = 0}) {
    AppLog.d('home', '听书搜索请求 offset=$offset');
    return _audioSearchLoader(offset: offset);
  }

  static Future<List<SearchTab>> _searchManga({int offset = 0}) =>
      ApiClient.instance.searchTabs('漫画', tabType: 8, offset: offset);

  static Future<List<SearchTab>> _searchManju({int offset = 0}) =>
      ApiClient.instance.searchTabs('漫剧', tabType: 11, offset: offset);

  Future<List<SearchTab>> _searchByType(
    String name, {
    int page = 1,
    int offset = 0,
  }) => switch (name) {
    '听书' => _requestAudioSearch(offset: offset),
    '漫画' => _mangaSearchLoader(offset: offset),
    '漫剧' => _manjuSearchLoader(offset: offset),
    _ => _searchLoader(name, page: page),
  };

  final Map<int, _TabFeed> _feeds = {};
  int _generation = 0;

  /// In-flight feed request. Cancelled when a newer load supersedes it, when
  /// the tab changes, and on dispose, so leaving the page stops the upstream
  /// work instead of only ignoring its result.
  BackendRequest? _activeRequest;

  /// Tabs whose appends are waiting on the debounced snapshot write; see
  /// [_scheduleSave].
  final Set<int> _dirtySaveTabs = {};
  Timer? _saveDebounce;

  /// 上一次选中的顶栏下标，随请求发给上游（官方 `lastTabIndex`）。
  ///
  /// 上游按 `tab_index` 决定回哪个 tab 的 `cell_data`，只带 `tab_type` 时
  /// 拿回的是推荐流的区块——「听书」里显示推荐榜就是这么来的。这里记住
  /// 切换前的位置，切走后第一次加载就能把「从哪来」一起告诉上游。
  int? _lastTabIndex;

  /// The category this feed opens on. The home page starts on 全部; a page that
  /// is locked to one channel starts on that channel and never shows the strip.
  @override
  HomeState build() {
    ++_generation;
    // Leaving the page (or rebuilding the provider) stops whatever is in
    // flight instead of only ignoring its result. The pending snapshot write
    // dies with it: _feeds is cleared below, so there is nothing left to save.
    ref.onDispose(() {
      _activeRequest?.cancel();
      _saveDebounce?.cancel();
    });
    _activeRequest?.cancel();
    _feeds.clear();
    return HomeState(tabIndex: initialTabIndex);
  }

  _TabFeed _feedFor(int tabIndex) => _feeds.putIfAbsent(tabIndex, _TabFeed.new);

  /// A cancelled request no longer owns a loading state. First pages must be
  /// fetched again; an interrupted append keeps its already-published cursor.
  void _cancelCurrentLoad() {
    final feed = _feeds[state.tabIndex];
    if (feed != null) {
      if (feed.pagination case HomePaginationLoading(:final stage)) {
        if (stage == HomeLoadStage.initial) feed.stale = true;
        feed.pagination = const HomePaginationReady();
      }
    }
    _activeRequest?.cancel();
  }

  /// Reloads the selected tab from page one.
  ///
  /// A manual refresh (pull-to-refresh, error retry) always replaces the list
  /// (official `SaasClientReqType.Refresh` path). A background first load of a
  /// playback video feed may resume from the snapshot's last viewed card: the
  /// list is trimmed to start there and the network response is appended, so
  /// the video on screen never flips (official landing-cache flow, `Se` →
  /// `sf(listOf(cache))` + `Te` → `uf` append). Any other feed replaces.
  Future<void> load({bool manualRefresh = false}) async {
    final tabIndex = state.tabIndex;
    // The independent UGC provider owns short-story data and pagination.
    if (identityOf(tabIndex).kind == 'ugc') return;
    FrameStats.mark('load start tab=$tabIndex');
    final generation = ++_generation;
    final feed = _feedFor(tabIndex)..reset();
    // Only a feed with an actual playable surface reports the card the user was
    // watching. Other feeds, including video-kind grids, replace page one.
    final canResume = _supportsVideoResume(tabIndex);
    // Stale-while-revalidate: show the last rendered cards while the network
    // refresh runs. Cursors stay reset; grids replace page one, while videos
    // may append it after the resumed card.
    // 启动闸门已不等可选缓存：预热在途时先等它结束再读快照，保持冷启动
    // 仍先展示缓存页，而不是被骨架/网络结果抢跑。
    final pendingWarmUp = _feedCache?.pendingWarmUp;
    if (pendingWarmUp != null) {
      await pendingWarmUp;
      if (!ref.mounted ||
          generation != _generation ||
          state.tabIndex != tabIndex) {
        return;
      }
    }
    final snapshot = manualRefresh ? null : _feedCache?.load(tabIndex);
    if (snapshot != null) {
      final resumeIndex = !canResume || snapshot.lastVid == null
          ? -1
          : snapshot.items.indexWhere((item) => item.id == snapshot.lastVid);
      if (resumeIndex > 0) {
        // Resume from the card the user was last on: earlier cards are
        // dropped, matching the official single-video landing cache.
        feed.items = snapshot.items.sublist(resumeIndex);
        feed.resumedVid = snapshot.lastVid;
        // Seed the reported position too: if the user never swipes this
        // session, the next save keeps the same resume point.
        feed.lastVid = snapshot.lastVid;
      } else if (resumeIndex == 0) {
        // Resume point is already the first card; nothing to trim, but the
        // response must still append instead of replacing the visible card.
        feed.resumedVid = snapshot.lastVid;
        feed.lastVid = snapshot.lastVid;
        feed.items = snapshot.items;
      } else {
        // No resume point (or it fell out of the snapshot): show the full
        // snapshot and let the response replace it wholesale, as before.
        feed.items = snapshot.items;
      }
      if (feed.resumedVid != null) {
        // Every snapshot card counts as seen (the client-side equivalent of
        // the official `filterIds` request parameter): a fresh response that
        // still contains them is deduplicated away on append.
        for (final item in snapshot.items) {
          if (item.id.isNotEmpty) feed.seen.add('${item.kind}:${item.id}');
        }
      }
      if (snapshot.cells.isNotEmpty) {
        // Seed the block structure too, so the first frame renders the
        // shelf (rank block + book grid). Without it the page can only draw
        // the flat `items` grid and flips to blocks once the network answers
        // — a flash of a different layout on every cold start. Older
        // snapshots have no cells and keep that previous behaviour.
        feed.cells = snapshot.cells;
        // 旧快照只保留了区块结构，没有给扁平卡片标记来源。
        feed.items = _markDramaCards(feed.items, snapshot.cells);
      }
    }
    feed.pagination = const HomePaginationLoading(HomeLoadStage.initial);
    state = state.copyWith(
      items: feed.items,
      cells: feed.cellsForView(),
      cellsTabIndex: tabIndex,
      pagination: feed.pagination,
    );

    _activeRequest?.cancel();
    final request = _activeRequest = BackendRequest();

    try {
      final fetched = await ApiClient.instance.withCancellation(
        request,
        () => _loadInitial(tabIndex),
      );
      if (!ref.mounted ||
          generation != _generation ||
          state.tabIndex != tabIndex) {
        // Tab cancellation marks stale synchronously. A superseded request
        // must not change the state now owned by a newer load of this feed.
        return;
      }
      final resume = feed.resumedVid != null;
      feed.stale = false;
      FrameStats.mark('load apply tab=$tabIndex');
      _applyFetched(feed, fetched, replace: !resume);
      feed.resumedVid = null;
      state = state.copyWith(
        items: feed.items,
        cells: feed.cellsForView(),
        cellsTabIndex: tabIndex,
        tabs: feed.tabs,
        pagination: feed.pagination,
      );
      // 播放视频页在滑动前可能还没有上报 lastVid，保存时用首卡兜底；其他
      // 网格不写续播点。当前页立即落盘，但不能取消其他 tab 的待保存位置。
      _dirtySaveTabs.remove(tabIndex);
      if (_dirtySaveTabs.isEmpty) {
        _saveDebounce?.cancel();
        _saveDebounce = null;
      }
      _writeSnapshot(tabIndex);
      AppLog.d(
        'home',
        '整页落地 tab=$tabIndex resume=$resume items=${feed.items.length} '
            'cells=${describeHomeCells(feed.cells)} '
            'kinds=${_kindCounts(feed.items)}',
      );
    } catch (error) {
      if (!ref.mounted ||
          generation != _generation ||
          state.tabIndex != tabIndex) {
        return;
      }
      // 请求失败也是「没落地」：下次进入要重试，而不是拿着快照当已加载。
      AppLog.w(
        'home',
        '首页加载失败 tab=$tabIndex type=${error.runtimeType} '
            'code=${error is ApiException ? error.upstreamCode : null}',
      );
      feed.stale = true;
      feed.pagination = HomePaginationFailed(
        userFacingError(error),
        stage: HomeLoadStage.initial,
      );
      // The seeded snapshot (or nothing, on a cold start) stays on screen;
      // the error surface only takes over when there is nothing to show.
      state = state.copyWith(pagination: feed.pagination);
    }
  }

  /// Restores a cached tab immediately. Incrementing the generation happens
  /// even on a cache hit, which invalidates requests started by the old tab.
  void selectTab(int index) {
    // 上限跟着下标口径走：走服务端表时是它下发的分类数（首页 11 个），走本地
    // 表时是本地表的长度。用错口径会把短剧页的「短剧」（本地下标 2）拦掉或
    // 放进越界下标。
    final limit = usesLocalTabs || state.tabs.isEmpty
        ? tabs.length
        : state.tabs.length;
    if (index == state.tabIndex || index < 0 || index >= limit) return;
    // 记住切换前的位置：下一次加载要把它当 `last_tab_index` 交给上游，
    // 上游据此知道用户是从哪个分类过来的。
    _lastTabIndex = state.tabIndex;
    ++_generation;
    _cancelCurrentLoad();
    final cached = _feeds[index];
    state = state.copyWith(
      tabIndex: index,
      items: cached?.items ?? const [],
      // cells / tabs 必须跟着换：切到新 tab 时沿用上一个 tab 的区块会让
      // 首页显示别的 tab 的内容；而回到首页时旧的 cells 已随 feed 重建，
      // 不显式清空就会渲染出上一页的块。
      cells: cached?.cellsForView() ?? const [],
      // 区块的归属跟着换到新分类：缓存里那份就是这个分类的。
      cellsTabIndex: cached == null ? null : index,
      clearCellsTabIndex: cached == null,
      tabs: state.tabs,
      pagination: identityOf(index).kind == 'ugc'
          ? const HomePaginationExhausted()
          : cached?.pagination ?? const HomePaginationReady(),
    );
    if (identityOf(index).kind == 'ugc') {
      return;
    }
    // 只有「还什么都没有、且没成功落地过」才在进入时重拉。
    //
    // 旧判据 `!cached.loaded` 有个陷阱：快速连滑会取消上一路的请求，
    // `load()` 开头的 `reset()` 已经把 `loaded` 置假、列表清空，于是**每次**
    // 切回来都判定为未加载 → 再 reset 一次 → 再请求一次；页面那边看到的
    // items/cells 每切一次就换一份实例，body 复用永远不命中，于是每切一次
    // 都重排整页（真机日志：每次 selectTab 后面紧跟一次 body build）。
    // 只看 items 又会把「加载成功但确实为空」当成没加载过：每次进入都清空
    // 重拉、空态闪回骨架。两个条件一起判才既不空转也不重拉。
    //
    // 还有第三种情况：[stale]——快照在 await 之前就铺了 items，请求却被
    // 切分类取消（或失败），此时 items 非空、loaded 为假，必须回源。
    if (cached == null ||
        cached.stale ||
        (!cached.loaded && cached.items.isEmpty)) {
      cached?.stale = false;
      load();
    }
  }

  /// Appends the next page to the selected feed.
  Future<void> loadMore() async {
    if (identityOf(state.tabIndex).kind == 'ugc') return;
    if (state.isLoading || state.isLoadMore || !state.hasMore) return;
    final tabIndex = state.tabIndex;
    final generation = _generation;
    final feed = _feedFor(tabIndex);
    feed.pagination = const HomePaginationLoading(HomeLoadStage.append);
    state = state.copyWith(pagination: feed.pagination);

    _activeRequest?.cancel();
    final request = _activeRequest = BackendRequest();

    try {
      final fetched = await ApiClient.instance.withCancellation(
        request,
        () => _loadNext(tabIndex, feed),
      );
      if (!ref.mounted ||
          generation != _generation ||
          state.tabIndex != tabIndex) {
        return;
      }
      _applyFetched(feed, fetched, replace: false);
      state = state.copyWith(
        items: feed.items,
        cells: feed.cellsForView(),
        cellsTabIndex: tabIndex,
        pagination: feed.pagination,
      );
      AppLog.d(
        'home',
        '追加落地 tab=$tabIndex items=${feed.items.length} '
            'cells=${describeHomeCells(feed.cells)} '
            'kinds=${_kindCounts(feed.items)}',
      );
      _scheduleSave(tabIndex);
    } catch (error) {
      if (!ref.mounted ||
          generation != _generation ||
          state.tabIndex != tabIndex) {
        return;
      }
      // Stop automatic bottom-of-grid retry loops; the error reaches the
      // stream footer's retry state (hasMore alone would read as 「已显示全部
      // 内容」, which lies about a failed page). Pull-to-refresh resets both.
      feed.pagination = HomePaginationFailed(
        userFacingError(error),
        stage: HomeLoadStage.append,
      );
      state = state.copyWith(pagination: feed.pagination);
    }
  }

  /// 重试上一页失败的追加。
  ///
  /// Failed pages block automatic loading until this explicit retry. First-page
  /// failures (including cached content shown during refresh) restart page one.
  Future<void> retryLoadMore() async {
    if (identityOf(state.tabIndex).kind == 'ugc') return;
    final feed = _feedFor(state.tabIndex);
    if (feed.pagination case HomePaginationFailed(:final stage)) {
      if (stage == HomeLoadStage.initial) {
        await load(manualRefresh: true);
        return;
      }
    } else {
      return;
    }
    feed.pagination = const HomePaginationReady();
    state = state.copyWith(pagination: feed.pagination);
    await loadMore();
  }

  /// Writes one tab's current feed to the snapshot store, fire-and-forget.
  ///
  /// 有播放 surface 的视频页滑动前可能还没有上报 lastVid，因此保存时用当前
  /// 列表首卡兜底；上报值已不在列表中时也回退到首卡。其他页面不写续播点。
  void _writeSnapshot(int tabIndex) {
    final feed = _feeds[tabIndex];
    final cache = _feedCache;
    if (feed == null || cache == null || feed.items.isEmpty) return;
    String? savedVid;
    if (_supportsVideoResume(tabIndex)) {
      final lastVid = feed.lastVid;
      savedVid = lastVid != null && feed.items.any((item) => item.id == lastVid)
          ? lastVid
          : feed.items.first.id;
    }
    FrameStats.mark('snapshot tab=$tabIndex items=${feed.items.length}');
    unawaited(
      cache.save(
        tabIndex,
        feed.items,
        hasMore: feed.hasMore,
        lastVid: savedVid,
        cells: feed.cellsForView(),
      ),
    );
  }

  /// Debounced [_writeSnapshot] for pagination and reported resume positions.
  ///
  /// A snapshot write encodes up to [HomeFeedCache.maxItems] cards plus the
  /// whole block tree on the UI isolate; firing one per appended page lands
  /// exactly on the frame the new cards render. Debouncing coalesces a paging
  /// burst into one write per tab of its final state. `load()` keeps writing
  /// immediately: it replaces page one (pull-to-refresh, tab entry) and is not
  /// a burst.
  void _scheduleSave(int tabIndex) {
    _dirtySaveTabs.add(tabIndex);
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(seconds: 2), () {
      _saveDebounce = null;
      if (!ref.mounted) return;
      final tabs = _dirtySaveTabs.toSet();
      _dirtySaveTabs.clear();
      for (final tab in tabs) {
        _writeSnapshot(tab);
      }
    });
  }

  /// Records the card currently on screen. The page reports this as the user
  /// swipes, so a changed position is persisted without another page load.
  void noteCurrentVid(String vid) {
    final tabIndex = state.tabIndex;
    if (vid.isEmpty || !_supportsVideoResume(tabIndex)) return;
    final feed = _feedFor(tabIndex);
    if (feed.lastVid == vid) return;
    feed.lastVid = vid;
    _scheduleSave(tabIndex);
  }

  Future<_FetchedFeed> _loadInitial(int tabIndex) async {
    final identity = identityOf(tabIndex);
    final name = identity.name;
    if (name == '全部') return _loadAllInitial();

    final kind = identity.kind;
    if (kind == 'audio') return _loadAudioInitial(identity.tabType);

    final tabType = identity.tabType;
    // 搜索兜底的关键词：推荐流（`tab_type=2`）本身就是小说推荐，拿「推荐」
    // 去搜既不是有效书名也匹配不到搜索结果的 tab；用「小说」才能命中。
    final searchName = tabType == 2 ? '小说' : name;
    Object? loaderFailure;
    if (tabType != null) {
      try {
        var page = await _fetchHomepage(tabType: tabType);
        var requestOffset = 0;
        var checkedPages = 0;
        String? sessionId;
        while (true) {
          if (!_answersTab(page, tabType, kind)) {
            // 上游回答的是别的分类：这份 cells/items 不是这一页的内容。宁可退回
            // 搜索，也不要画别人的榜和书（再经 `_forceKind` 重标成本分类）。
            loaderFailure = StateError('响应不属于 tab_type=$tabType');
            break;
          }

          sessionId = page.sessionId ?? sessionId;
          checkedPages++;
          final items = _forceKind(
            _markDramaCards(page.items, page.cells),
            kind,
          );
          final nextOffset = page.nextOffset;
          final canAdvance = nextOffset != null && nextOffset > requestOffset;
          // 准入条件必须包含 cells：官方书城区块（`tab_type=2`）的书全嵌在
          // `cell_data` 里，`parseMediaItems` 不一定能拉平出 items。只看 items
          // 会把一整页区块当成「空响应」丢掉，然后退回搜索路径，cells 全丢——
          // 这正是真机上区块一个都不出现、首页退回旧网格的原因。
          final hasPayload =
              items.isNotEmpty || page.cells.isNotEmpty || canAdvance;
          if (!hasPayload) break;

          final filteredEmpty =
              usesLocalTabs &&
              (kind == 'video' || kind == 'manga') &&
              items.isEmpty;
          if (filteredEmpty &&
              canAdvance &&
              checkedPages < _maxFilteredVideoPages) {
            requestOffset = nextOffset;
            page = await _fetchHomepage(
              tabType: tabType,
              offset: requestOffset,
              sessionId: sessionId,
            );
            continue;
          }
          if (filteredEmpty) break;
          return _FetchedFeed(
            items: items,
            cells: page.cells,
            tabs: page.tabs,
            nextOffset: canAdvance ? nextOffset : null,
            sessionId: sessionId,
            searchPage: 0,
            recommendExhausted: !canAdvance,
            // Search remains available after recommendations are exhausted.
            hasMore: true,
          );
        }
      } catch (loaderError) {
        // Older backends may not expose recommendations; search below keeps the
        // tab usable. An empty fallback without an advancing cursor is still a
        // failed page and must surface the original error (the stream footer's
        // retry state depends on it).
        loaderFailure = loaderError;
      }
    }
    return _initialFromSearch(searchName, kind, loaderFailure);
  }

  /// 听书首屏只走分类流（`tab_type=5` 的 `cell/change` / series-feed）。
  ///
  /// 请求失败、上游回答的是别的分类、或这一页没有可用卡片时直接抛错，由
  /// `load()` 落成首屏错误态并给出重试入口；不再调用听书搜索接口兜底。
  /// 续页由 [_loadAudioNext] 继续走同一分类流的 `next_offset` / `session_id`。
  Future<_FetchedFeed> _loadAudioInitial(int? tabType) async {
    if (tabType == null) {
      throw StateError('听书分类没有可请求的分类流');
    }
    final page = await _fetchHomepage(tabType: tabType);
    if (!_answersTab(page, tabType, 'audio')) {
      throw StateError('响应不属于 tab_type=$tabType');
    }
    final items = _forceKind(page.items, 'audio');
    if (items.isEmpty) {
      AppLog.w(
        'home',
        '听书首屏分类流没有可用卡片（shows=${describeHomeCells(page.cells)}，'
            'next=${page.nextOffset}）',
      );
      throw StateError('听书分类流未返回内容');
    }
    final nextOffset = page.nextOffset;
    final canAdvance = nextOffset != null && nextOffset > 0;
    return _FetchedFeed(
      items: items,
      cells: page.cells,
      tabs: page.tabs,
      nextOffset: canAdvance ? nextOffset : null,
      sessionId: page.sessionId,
      searchPage: 0,
      recommendExhausted: !canAdvance,
      hasMore: canAdvance,
    );
  }

  /// 分类首页的搜索兜底（流不可用 / 回答的是别的分类时走这里；听书除外，
  /// 见 [_loadAudioInitial]）。
  ///
  /// [loaderFailure] 是流那边失败的原因；搜索也拿不出东西时把错误透传出去，
  /// 而不是给一张谎报「暂无内容」的空页（流尾重试态靠它）。
  Future<_FetchedFeed> _initialFromSearch(
    String searchName,
    String kind,
    Object? loaderFailure,
  ) async {
    final search = await _searchByType(searchName);
    final items = _searchItems(search, searchName, kind);
    final progress = _searchProgress(search, searchName, items, offset: 0);
    final cursorAfterFailure = kind == 'manga' && progress.hasCursor;
    if (items.isEmpty && loaderFailure != null && !cursorAfterFailure) {
      throw loaderFailure;
    }
    return _FetchedFeed(
      items: items,
      nextOffset: null,
      sessionId: null,
      searchPage: 1,
      searchOffsets: {
        if (progress.nextOffset != null) searchName: progress.nextOffset!,
      },
      searchCanAdvance: progress.hasCursor,
      recommendExhausted: true,
      hasMore: progress.hasMore,
    );
  }

  /// "全部" combines the novel recommendation stream with first pages for
  /// the other supported categories.
  /// Loads the "全部" tab.
  ///
  /// The official bookstore tab (`tab_type=2`) shows its own blocks and nothing
  /// else, so once the recommendation stream answers we stop there: the former
  /// cross-media interleave — mixing short drama, manju, manga and audio search
  /// results into the same card list — is gone. Those sources keep their own
  /// tabs.
  ///
  /// The interleave survives as a degraded path only: when the recommendation
  /// stream fails outright, mixing the other sources keeps the tab usable
  /// instead of blanking it.
  Future<_FetchedFeed> _loadAllInitial() async {
    final recommendation = await _attempt(_loadInitial(1));
    final page = recommendation.value;
    if (page != null && (page.items.isNotEmpty || page.cells.isNotEmpty)) {
      return _FetchedFeed(
        items: page.items,
        cells: page.cells,
        tabs: page.tabs,
        nextOffset: page.nextOffset,
        sessionId: page.sessionId,
        searchPage: page.searchPage,
        searchPages: {'小说': page.searchPage},
        recommendExhausted: page.recommendExhausted,
        hasMore: page.items.isNotEmpty || page.nextOffset != null,
      );
    }
    return _loadAllInterleaved(recommendation);
  }

  /// Degraded path for [loadAll]: the recommendation stream is unavailable, so
  /// mix whatever the other sources returned.
  Future<_FetchedFeed> _loadAllInterleaved(
    _Attempt<_FetchedFeed> recommendation,
  ) => _assembleAllSources(
    recommendationFuture: Future.value(recommendation),
    videoFuture: _attemptDrama(() => _searchLoader('短剧')),
    manjuFuture: _loadAllManju(),
    mangaFuture: _attempt(_mangaSearchLoader()),
    audioFuture: _attempt(_requestAudioSearch()),
    previous: null,
  );

  /// 「全部」多源兜底页的公共组装。
  ///
  /// 首次页（[previous] 为 null）与翻页只在来源的请求参数和上一页游标上
  /// 不同：等待、全失败时的错误透传、各来源的分组顺序与交错、结果游标的
  /// 组装都走这一份实现。
  Future<_FetchedFeed> _assembleAllSources({
    required Future<_Attempt<_FetchedFeed>> recommendationFuture,
    required Future<_Attempt<List<SearchTab>>> videoFuture,
    required Future<_Attempt<_AllManjuGroup>> manjuFuture,
    required Future<_Attempt<List<SearchTab>>> mangaFuture,
    required Future<_Attempt<List<SearchTab>>> audioFuture,
    required _TabFeed? previous,
  }) async {
    final initial = previous == null;
    final videoPage = (previous?.searchPages['短剧'] ?? 0) + 1;
    final recommendation = await recommendationFuture;
    final video = await videoFuture;
    final manju = await manjuFuture;
    final manga = await mangaFuture;
    final audio = await audioFuture;
    if (recommendation.value == null &&
        video.value == null &&
        manju.value == null &&
        manga.value == null &&
        audio.value == null) {
      throw recommendation.error ??
          video.error ??
          manju.error ??
          manga.error ??
          audio.error ??
          StateError(initial ? '首页加载失败' : '首页分页失败');
    }

    final manjuGroup = manju.value;
    final manjuItems = manjuGroup?.items ?? const <MediaItem>[];
    final mangaItems = _searchItems(
      manga.value ?? const <SearchTab>[],
      '漫画',
      'manga',
    );
    final mangaProgress = _searchProgress(
      manga.value ?? const <SearchTab>[],
      '漫画',
      mangaItems,
      offset: previous?.searchOffsets['漫画'] ?? 0,
    );
    final audioItems = _searchItems(
      audio.value ?? const <SearchTab>[],
      '听书',
      'audio',
    );
    final audioProgress = _searchProgress(
      audio.value ?? const <SearchTab>[],
      '听书',
      audioItems,
      offset: previous?.searchOffsets['听书'] ?? 0,
    );
    if (audio.value != null) {
      AppLog.d(
        'home',
        '全部听书兜底 offset=${previous?.searchOffsets['听书'] ?? 0} '
            'items=${audioItems.length} next=${audioProgress.nextOffset} '
            'hasMore=${audioProgress.hasMore}',
      );
    }
    final recommendationItems =
        recommendation.value?.items ?? const <MediaItem>[];
    final videoItems = video.value == null
        ? const <MediaItem>[]
        : _searchItems(video.value!, '短剧', 'video');
    final nonAudioGroups = <List<MediaItem>>[
      recommendationItems,
      videoItems,
      manjuItems,
      mangaItems,
    ];
    final groups = <List<MediaItem>>[...nonAudioGroups, audioItems];
    final recommendationPage = recommendation.value;
    final items = _interleave(groups);
    // 翻页时推荐源失败、其余兜底源也没产出，不能当成一页空「成功」——否则
    // loadMore 的成功状态会让流尾把加载失败谎报成「已显示全部内容」。
    if (!initial &&
        items.isEmpty &&
        recommendationPage == null &&
        !audioProgress.hasCursor) {
      throw recommendation.error ?? StateError('翻页失败');
    }
    final novelPage = recommendationPage?.searchPage ?? (initial ? 0 : null);
    return _FetchedFeed(
      items: items,
      nextOffset: recommendationPage?.nextOffset,
      sessionId: recommendationPage?.sessionId ?? previous?.sessionId,
      searchPage: (previous?.searchPage ?? 0) + 1,
      searchPages: {
        ...?previous?.searchPages,
        '小说': ?novelPage,
        if (video.value != null) '短剧': videoPage,
      },
      searchOffsets: {
        ...?previous?.searchOffsets,
        if (manjuGroup?.searchOffset != null) '漫剧': manjuGroup!.searchOffset!,
        if (mangaProgress.nextOffset != null) '漫画': mangaProgress.nextOffset!,
        if (audioProgress.nextOffset != null) '听书': audioProgress.nextOffset!,
      },
      searchCanAdvance:
          (manjuGroup?.searchCanAdvance ?? false) ||
          mangaProgress.hasCursor ||
          audioProgress.hasCursor,
      manjuSearchExhausted:
          (previous?.manjuSearchExhausted ?? false) ||
          (manjuGroup?.searchExhausted ?? false),
      mangaSearchExhausted:
          (previous?.mangaSearchExhausted ?? false) ||
          (manga.value != null && !mangaProgress.hasMore),
      audioSearchExhausted:
          (previous?.audioSearchExhausted ?? false) ||
          (audio.value != null && !audioProgress.hasMore),
      recommendExhausted:
          recommendationPage?.recommendExhausted ??
          (previous?.recommendExhausted ?? true),
      hasMore:
          nonAudioGroups.any((group) => group.isNotEmpty) ||
          recommendationPage?.nextOffset != null ||
          (manjuGroup?.hasMore ?? false) ||
          mangaProgress.hasMore ||
          audioProgress.hasMore,
    );
  }

  /// The manju group of the combined feed.
  ///
  /// Prefers the dedicated manju stream (`tab_type=24`) over search, for the
  /// same reason the 漫剧 tab already does: the upstream attaches cover badges
  /// to that stream's cards, while search cells carry mostly uncoloured genre
  /// labels. The stream has no page cursor, so search still serves the pages
  /// after the first.
  Future<_Attempt<_AllManjuGroup>> _loadAllManju() async {
    if (!DramaFeaturePreferences.visible) return const _Attempt.skipped();
    try {
      final page = await _fetchHomepage(tabType: tabTypes['漫剧']!);
      if (!DramaFeaturePreferences.visible) return const _Attempt.skipped();
      final items = _forceKind(page.items, 'manju');
      if (items.isNotEmpty) {
        return _Attempt<_AllManjuGroup>.value((
          items: items,
          // Search has not been consulted yet, so paging starts at its first
          // page and there is still a source to advance to.
          searchOffset: 0,
          searchCanAdvance: true,
          searchExhausted: false,
          hasMore: true,
        ));
      }
    } catch (_) {
      // Older backends may not expose the stream; fall through to search.
    }
    return _attemptDrama(() => _loadManjuSearch());
  }

  /// The manju group served by search alone: the pagination path, and the
  /// fallback when the dedicated stream has no cards.
  Future<_AllManjuGroup> _loadManjuSearch({int offset = 0}) async {
    final tabs = await _manjuSearchLoader(offset: offset);
    final items = _searchItems(tabs, '漫剧', 'manju');
    final progress = _searchProgress(tabs, '漫剧', items, offset: offset);
    return (
      items: items,
      searchOffset: progress.nextOffset,
      searchCanAdvance: progress.hasCursor,
      searchExhausted: !progress.hasMore,
      hasMore: progress.hasMore,
    );
  }

  /// 卡片种类的紧凑统计，给日志用（`book:12,audio:1`）。
  ///
  /// `_forceKind` 会把流转下来的卡片统一重标成本分类的种类，所以这一行是
  /// 「最终会被当成本分类画出来多少张、各是什么」——听书里冒出小说时，这里
  /// 能直接看到是不是搜索兜底追加进来的。
  static String _kindCounts(List<MediaItem> items) {
    if (items.isEmpty) return '-';
    final counts = <String, int>{};
    for (final item in items) {
      counts.update(item.kind, (n) => n + 1, ifAbsent: () => 1);
    }
    return counts.entries.map((e) => '${e.key}:${e.value}').join(',');
  }

  Future<_FetchedFeed> _loadNext(int tabIndex, _TabFeed feed) async {
    final identity = identityOf(tabIndex);
    final name = identity.name;
    if (name == '全部') return _loadAllNext(feed);

    final kind = identity.kind;
    if (kind == 'audio') return _loadAudioNext(feed);

    final searchName = identity.tabType == 2 ? '小说' : name;
    final tabType = identity.tabType;
    Object? loaderFailure;
    var latestSessionId = feed.sessionId;
    if (tabType != null && !feed.recommendExhausted) {
      try {
        var offset = feed.offset;
        var checkedPages = 0;
        while (true) {
          final page = await _fetchHomepage(
            tabType: tabType,
            offset: offset,
            sessionId: latestSessionId,
          );
          // 追加页同样要认领归属：拿回别的分类的下一页并追加进来，就是
          // 「听书」翻页后冒出一堆推荐/小说卡片的直接渠道。
          if (!_answersTab(page, tabType, kind)) {
            throw StateError('响应不属于 tab_type=$tabType');
          }

          latestSessionId = page.sessionId ?? latestSessionId;
          checkedPages++;
          final items = _forceKind(
            _markDramaCards(page.items, page.cells),
            kind,
          );
          final nextOffset = page.nextOffset;
          final canAdvance = nextOffset != null && nextOffset > offset;
          final filteredEmpty =
              usesLocalTabs &&
              (kind == 'video' || kind == 'manga') &&
              items.isEmpty;
          if (filteredEmpty &&
              canAdvance &&
              checkedPages < _maxFilteredVideoPages) {
            offset = nextOffset;
            continue;
          }
          if (filteredEmpty) break;

          // Duplicate or empty pages can still lead to fresh recommendations.
          // Only an advancing cursor is safe to request again.
          if (canAdvance || items.any((item) => _isUnseen(feed, item))) {
            return _FetchedFeed(
              items: items,
              nextOffset: canAdvance ? nextOffset : null,
              sessionId: latestSessionId,
              searchPage: feed.searchPage,
              recommendExhausted: !canAdvance,
              hasMore: true,
            );
          }
          break;
        }
      } catch (loaderError) {
        // Fall through to search. A recommendation outage should not make the
        // whole category stop paginating — unless the fallback is empty too,
        // in which case the original error surfaces (see below).
        AppLog.w(
          'home',
          'tab_type=$tabType 流翻页失败（offset=${feed.offset}），'
              '改走搜索兜底: $loaderError',
        );
        loaderFailure = loaderError;
      }
    }

    final pageNumber = feed.searchPage + 1;
    final searchOffset = feed.searchOffsets[searchName] ?? 0;
    final searchTabs = await _searchByType(
      searchName,
      page: pageNumber,
      offset: searchOffset,
    );
    final items = _searchItems(searchTabs, searchName, kind);
    AppLog.d(
      'home',
      'tab=$tabIndex 搜索兜底 query=$searchName page=$pageNumber '
          'buckets=${_searchBuckets(searchTabs)} 取到=${items.length}',
    );
    final progress = _searchProgress(
      searchTabs,
      searchName,
      items,
      offset: searchOffset,
    );
    final cursorAfterFailure = kind == 'manga' && progress.hasCursor;
    if (items.isEmpty && loaderFailure != null && !cursorAfterFailure) {
      throw loaderFailure;
    }
    return _FetchedFeed(
      items: items,
      nextOffset: null,
      sessionId: latestSessionId,
      searchPage: pageNumber,
      searchOffsets: {
        ...feed.searchOffsets,
        if (progress.nextOffset != null) searchName: progress.nextOffset!,
      },
      searchCanAdvance: progress.hasCursor,
      recommendExhausted: true,
      hasMore: progress.hasMore,
    );
  }

  /// 听书续页：继续走 `tab_type=5` 分类流，用 `next_offset` / `session_id`
  /// 游标，不再调用听书搜索接口。
  ///
  /// 请求/归属失败时直接抛错：`loadMore()` 会保留已加载内容并落成流尾重试态，
  /// `retryLoadMore()` 用同一个 `feed.offset` / `feed.sessionId` 重试，不会
  /// 退回首屏数据。
  Future<_FetchedFeed> _loadAudioNext(_TabFeed feed) async {
    const tabType = 5;
    final offset = feed.offset;
    final page = await _fetchHomepage(
      tabType: tabType,
      offset: offset,
      sessionId: feed.sessionId,
    );
    if (!_answersTab(page, tabType, 'audio')) {
      throw StateError('响应不属于 tab_type=$tabType');
    }
    final items = _forceKind(page.items, 'audio');
    final nextOffset = page.nextOffset;
    final canAdvance = nextOffset != null && nextOffset > offset;
    AppLog.d(
      'home',
      '听书续页 offset=$offset items=${items.length} '
          'next=${canAdvance ? nextOffset : null} '
          'session=${page.sessionId ?? feed.sessionId}',
    );
    return _FetchedFeed(
      items: items,
      nextOffset: canAdvance ? nextOffset : null,
      sessionId: page.sessionId ?? feed.sessionId,
      searchPage: feed.searchPage,
      recommendExhausted: !canAdvance,
      hasMore: canAdvance,
    );
  }

  Future<_FetchedFeed> _loadAllNext(_TabFeed feed) {
    // Novel recommendations and search have their own cursor. In particular,
    // the first fallback search must start at page one even if the other
    // categories have already loaded several pages.
    final bookFeed = _TabFeed()
      ..offset = feed.offset
      ..sessionId = feed.sessionId
      ..searchPage = feed.searchPages['小说'] ?? 0
      ..recommendExhausted = feed.recommendExhausted;
    bookFeed.seen.addAll(feed.seen);
    final videoPage = (feed.searchPages['短剧'] ?? 0) + 1;
    final manjuOffset = feed.searchOffsets['漫剧'] ?? 0;
    final mangaOffset = feed.searchOffsets['漫画'] ?? 0;
    final audioOffset = feed.searchOffsets['听书'] ?? 0;
    return _assembleAllSources(
      recommendationFuture: _attempt(_loadNext(1, bookFeed)),
      videoFuture: _attemptDrama(() => _searchLoader('短剧', page: videoPage)),
      manjuFuture: feed.manjuSearchExhausted
          ? Future.value(const _Attempt<_AllManjuGroup>.value(_emptyManjuGroup))
          : _attemptDrama(() => _loadManjuSearch(offset: manjuOffset)),
      mangaFuture: feed.mangaSearchExhausted
          ? Future.value(const _Attempt<List<SearchTab>>.value([]))
          : _attempt(_mangaSearchLoader(offset: mangaOffset)),
      audioFuture: feed.audioSearchExhausted
          ? Future.value(const _Attempt<List<SearchTab>>.value([]))
          : _attempt(_requestAudioSearch(offset: audioOffset)),
      previous: feed,
    );
  }

  void _applyFetched(
    _TabFeed feed,
    _FetchedFeed fetched, {
    required bool replace,
  }) {
    final fresh = <MediaItem>[];
    for (final item in fetched.items) {
      final key = '${item.kind}:${item.id}';
      if (item.id.isNotEmpty && feed.seen.add(key)) fresh.add(item);
    }
    feed
      ..items = replace ? fresh : [...feed.items, ...fresh]
      // 区块只在整页替换时跟着换：追加一页时上游给的是同一批块的续页，
      // 把新块接在后面会让标题重复出现。
      //
      // 但「续播」路径（replace=false）不一样：它保的是 items 不清空，区块
      // 本来就没有旧值可保——从落地缓存恢复时 feed.cells 是空的，若也跳过
      // 赋值，首页就永远拿不到区块，只能退回旧网格。真机冷启动必命中落地
      // 缓存，所以这条路径就是「真机上区块一个都不出现」的根因。
      ..cells = (replace || feed.cells.isEmpty) ? fetched.cells : feed.cells
      // 追加页由 cellsForView 放到所有原始区块之后。视频续播的第一页
      // 例外：resumedVid 在本方法返回后才清空，因此不会把首页书重复拼一遍。
      ..appendedStreamItems.addAll(
        (!replace &&
                feed.cells.any(
                  (cell) =>
                      cell.showType == kHomeCellMixedFeedShowType ||
                      cell.showType == kHomeCellDoubleRowFeedShowType,
                ) &&
                feed.resumedVid == null)
            ? fresh
            : const <MediaItem>[],
      )
      // 上面改了 cells / 追加列表，拼好的视图必须重算。
      .._viewCache = null
      ..tabs = fetched.tabs.isNotEmpty ? fetched.tabs : feed.tabs
      ..offset = fetched.nextOffset ?? feed.offset
      ..sessionId = fetched.sessionId ?? feed.sessionId
      ..searchPage = fetched.searchPage
      ..searchPages = fetched.searchPages
      ..searchOffsets = fetched.searchOffsets
      ..manjuSearchExhausted = fetched.manjuSearchExhausted
      ..mangaSearchExhausted = fetched.mangaSearchExhausted
      ..audioSearchExhausted = fetched.audioSearchExhausted
      ..recommendExhausted = fetched.recommendExhausted
      ..pagination = fetched.hasMore
          ? const HomePaginationReady()
          : const HomePaginationExhausted()
      ..loaded = true;

    // If a page contained only duplicates and no source has a known cursor,
    // stop cleanly instead of repeatedly requesting the same page.
    if (!replace &&
        fresh.isEmpty &&
        fetched.nextOffset == null &&
        !fetched.searchCanAdvance) {
      feed.pagination = const HomePaginationExhausted();
    }
  }

  /// 搜索兜底的桶摘要，给日志用（`听书:0,综合:10`）。
  static String _searchBuckets(List<SearchTab> tabs) => tabs.isEmpty
      ? '-'
      : tabs.map((tab) => '${tab.title}:${tab.items.length}').join(',');

  bool _isUnseen(_TabFeed feed, MediaItem item) =>
      item.id.isNotEmpty && !feed.seen.contains('${item.kind}:${item.id}');

  List<MediaItem> _searchItems(
    List<SearchTab> searchTabs,
    String label,
    String kind,
  ) {
    searchTabs = separateManjuSearchTabs(searchTabs);
    final matching = searchTabs.where(
      (tab) =>
          tab.title.isNotEmpty &&
          (tab.title.contains(label) || label.contains(tab.title)),
    );
    // 搜索结果是按「哪一条 tab」分桶的，而桶名就是分类身份。点名了本分类就
    // 只认那一条；一条都没点名时只能借**没有分类身份**的桶，而且只有书类
    // （小说/推荐）可以借「综合」这种混合桶——它装的就是一般小说。
    //
    // 之前「没点名就借所有桶」正是分类页冒出别人的内容的渠道：搜索第 2 页
    // 起只回综合/听书等固定几条，听书那条是空的，于是综合桶里的推荐/小说
    // 卡片被当成了听书的内容（再经 `_forceKind` 重标成听书）。
    final selected = matching.isNotEmpty
        ? matching
        : searchTabs
              .where((tab) {
                final namespace = _searchTabKind(tab.title);
                // 没点名分类的混合桶（综合…）只给书籍类：它装的就是一般小说。
                // 同一条内容轴上的桶可以互借（小说 ← 书籍），别的轴不借。
                return namespace == null ? kind == 'book' : namespace == kind;
              })
              .take(1);
    return selected
        .expand((tab) => tab.items)
        .where((item) => item.kind == kind)
        .toList(growable: false);
  }

  /// 搜索桶（tab）名字点名的分类。`null` = 混合桶（综合、搜索、无标题…）。
  static String? _searchTabKind(String title) {
    if (title.isEmpty) return null;
    for (final entry in const {
      '有声': 'audio',
      '听书': 'audio',
      '短剧': 'video',
      '看剧': 'video',
      '漫剧': 'manju',
      '漫画': 'manga',
      '书籍': 'book',
      '小说': 'book',
    }.entries) {
      if (title.contains(entry.key)) return entry.value;
    }
    return null;
  }

  // Note: 首页漫画与漫剧都保留 v1 搜索游标，重复页不等于结束；见
  // .agents/notes/implemented/bug-fix/2026-09-10-search-categories.md
  ({bool hasMore, int? nextOffset, bool hasCursor}) _searchProgress(
    List<SearchTab> tabs,
    String label,
    List<MediaItem> items, {
    required int offset,
  }) {
    if (label != '漫剧' && label != '漫画' && label != '听书') {
      return (hasMore: items.isNotEmpty, nextOffset: null, hasCursor: false);
    }
    for (final tab in separateManjuSearchTabs(tabs)) {
      final matchesLabel =
          tab.title == label || (label == '听书' && tab.title == '有声');
      if (!matchesLabel || (tab.hasMore == null && tab.nextOffset == null)) {
        continue;
      }
      final next = tab.nextOffset;
      final advances = tab.hasMore != false && next != null && next > offset;
      return (
        hasMore: advances,
        nextOffset: advances ? next : null,
        hasCursor: advances,
      );
    }
    // Compatibility with loaders lacking cursor metadata. The dedicated
    // category search requests ten results; known upstream cursors win above.
    return (
      hasMore: items.isNotEmpty,
      nextOffset: items.isEmpty ? null : offset + 10,
      hasCursor: false,
    );
  }

  /// 扁平列表和区块分别解析，续页又只保留扁平列表。先记录仅属于视频
  /// 区块的卡片，避免过滤区块后从兜底网格或追加流中重新露出。
  List<MediaItem> _markDramaCards(List<MediaItem> items, List<HomeCell> cells) {
    if (items.isEmpty || cells.isEmpty) return items;
    final drama = <(String, String)>{};
    final other = <(String, String)>{};
    void visit(HomeCell cell, bool parentIsDrama) {
      final hidden =
          parentIsDrama || DramaFeaturePreferences.isDramaLabel(cell.name);
      for (final item in cell.items) {
        (hidden ? drama : other).add((item.kind, item.id));
      }
      for (final child in cell.children) {
        visit(child, hidden);
      }
    }

    for (final cell in cells) {
      visit(cell, false);
    }
    drama.removeAll(other);
    if (drama.isEmpty) return items;
    return [
      for (final item in items)
        if (!item.fromDramaCell && drama.contains((item.kind, item.id)))
          item.copyWith(fromDramaCell: true)
        else
          item,
    ];
  }

  List<MediaItem> _forceKind(List<MediaItem> items, String kind) {
    if (kind == 'manga' && usesLocalTabs) {
      return items
          .where((item) => item.kind == 'manga')
          .toList(growable: false);
    }
    // copyWith rather than a hand-written rebuild: rebuilding by hand dropped
    // the cover badge (and would drop any future field) on every home tab.
    //
    // Short-drama feeds are recommendation streams, not a promise that every
    // card is playable by the video endpoint. Only retain cards that were
    // classified as video/manju; a book or audio card must never inherit the
    // video kind here or the player will request a stream for a non-video id.
    //
    // Only the local-tab product path is known to be a mixed recommendation
    // stream. Server-driven tabs keep their historical identity contract:
    // their tab_type already describes the response, and an empty filtered
    // page would also drop the server tab strip for subsequent selections.
    if (kind == 'video' && usesLocalTabs) {
      return items
          .where((item) => item.kind == 'video' || item.kind == 'manju')
          .map(
            (item) => item.copyWith(
              kind: keepManjuInVideoFeed && item.kind == 'manju'
                  ? 'manju'
                  : 'video',
            ),
          )
          .toList(growable: false);
    }
    // 书类分类（推荐/小说/经典…）只看书：上游的小说流里混着短剧、漫画和
    // 听书卡，过去这里把它们统统改标成「小说」再画出来，首页因此以混排为主。
    // 现在以书为主，别的媒介留在自己的分类，这里直接滤掉；过滤必须发生在
    // 重标之前，否则卡片一旦被改成 book，页面就再也分不出来了。
    return items
        .where((item) => item.kind != 'manju' || kind == 'manju')
        .where((item) => kind != 'book' || item.kind == 'book')
        .map((item) => item.copyWith(kind: kind))
        .toList(growable: false);
  }

  /// Round-robin groups so the combined feed does not show a solid block of
  /// one category before the next category begins.
  List<MediaItem> _interleave(List<List<MediaItem>> groups) {
    final result = <MediaItem>[];
    final maxLength = groups.fold<int>(
      0,
      (max, group) => group.length > max ? group.length : max,
    );
    for (var index = 0; index < maxLength; index++) {
      for (final group in groups) {
        if (index < group.length) result.add(group[index]);
      }
    }
    return result;
  }
}

final homeProvider = NotifierProvider<HomeNotifier, HomeState>(
  // 首页使用本地分类，包含独立短篇流；服务端分类表没有对应的短剧/漫剧组合。
  () => HomeNotifier(usesLocalTabs: true),
);

// Note: 底部导航的短剧目的地用第二个 HomeNotifier 实例而不是复用 homeProvider，
// 理由与被否掉的方案见
// .agents/notes/implemented/feature/2026-09-20-bottom-short-drama-tab.md

/// Index of 短剧 inside [HomeNotifier.tabs].
final dramaTabIndex = HomeNotifier.tabs.indexOf('短剧');

/// The bottom navigation's 短剧 destination.
///
/// It is a second instance of the same notifier rather than a category of
/// [homeProvider]: two tabs watching one provider would move together, so
/// switching the home page to 听书 would replace the 短剧 tab's feed as well.
final dramaProvider = NotifierProvider<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: dramaTabIndex,
    usesLocalTabs: true,
    resumeVideoFeed: true,
    keepManjuInVideoFeed: true,
  ),
);
