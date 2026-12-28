import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/media_item.dart';
import '../models/real_drama_feed.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';

/// 真人剧榜单流加载器签名，默认指向 [ApiClient.realDramaFeed]，测试可注入替身。
typedef RealDramaPageLoader =
    Future<RealDramaPageResult> Function({
      required String boardId,
      String? panelSelectedItem,
      required int offset,
      String? sessionId,
      required List<String> filterIds,
    });

@immutable
class RealDramaState {
  const RealDramaState({
    this.boards = kDefaultRealDramaBoards,
    this.selectedBoardId = kDefaultRealDramaBoardId,
    this.selectedCategoryId = '',
    this.items = const [],
    this.rawCount = 0,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = true,
    this.serverFiltered = false,
    this.error,
    this.initialized = false,
  });

  final List<RealDramaBoard> boards;
  final String selectedBoardId;
  final String selectedCategoryId;
  final List<MediaItem> items;
  final int rawCount;
  final bool loading;
  final bool loadingMore;
  final bool hasMore;
  final bool serverFiltered;
  final String? error;
  final bool initialized;

  RealDramaBoard get activeBoard {
    for (final board in boards) {
      if (board.id == selectedBoardId) return board;
    }
    return boards.isNotEmpty ? boards.first : kDefaultRealDramaBoards.first;
  }

  List<RealDramaCategoryOption> get categoryOptions => activeBoard.flatOptions;

  RealDramaCategoryOption? get activeCategory =>
      activeBoard.findOption(selectedCategoryId);

  RealDramaState copyWith({
    List<RealDramaBoard>? boards,
    String? selectedBoardId,
    String? selectedCategoryId,
    List<MediaItem>? items,
    int? rawCount,
    bool? loading,
    bool? loadingMore,
    bool? hasMore,
    bool? serverFiltered,
    String? error,
    bool clearError = false,
    bool? initialized,
  }) => RealDramaState(
    boards: boards ?? this.boards,
    selectedBoardId: selectedBoardId ?? this.selectedBoardId,
    selectedCategoryId: selectedCategoryId ?? this.selectedCategoryId,
    items: items ?? this.items,
    rawCount: rawCount ?? this.rawCount,
    loading: loading ?? this.loading,
    loadingMore: loadingMore ?? this.loadingMore,
    hasMore: hasMore ?? this.hasMore,
    serverFiltered: serverFiltered ?? this.serverFiltered,
    error: clearError ? null : (error ?? this.error),
    initialized: initialized ?? this.initialized,
  );
}

class _BoardStreamCache {
  final List<MediaItem> items = [];
  final Map<String, RealDramaCategoryMeta> meta = {};
  final Set<String> seenIds = {};
  int? nextOffset;
  String? sessionId;
  bool hasMore = true;
  int emptyPageStreak = 0;

  void reset() {
    items.clear();
    meta.clear();
    seenIds.clear();
    nextOffset = null;
    sessionId = null;
    hasMore = true;
    emptyPageStreak = 0;
  }

  /// 合并一页新数据，返回本页实际新增的真人剧数量。
  int mergePage(RealDramaPageResult page) {
    var added = 0;
    for (final item in page.items) {
      if (!item.isLiveActionDrama) continue;
      if (seenIds.add(item.id)) {
        items.add(item);
        added++;
      }
      final m = page.itemMeta[item.id];
      if (m != null) {
        meta[item.id] = m;
      }
    }
    if (page.sessionId != null && page.sessionId!.isNotEmpty) {
      sessionId = page.sessionId;
    }
    nextOffset = page.nextOffset;
    if (added == 0) {
      emptyPageStreak++;
    } else {
      emptyPageStreak = 0;
    }
    hasMore = page.hasMore && page.nextOffset != null && emptyPageStreak < 2;
    return added;
  }
}

class RealDramaNotifier extends Notifier<RealDramaState> {
  RealDramaNotifier({RealDramaPageLoader? loader})
    : _loader = loader ?? _defaultLoader;

  static Future<RealDramaPageResult> _defaultLoader({
    required String boardId,
    String? panelSelectedItem,
    required int offset,
    String? sessionId,
    required List<String> filterIds,
  }) => ApiClient.instance.realDramaFeed(
    boardId: boardId,
    panelSelectedItem: panelSelectedItem,
    offset: offset,
    sessionId: sessionId,
    filterIds: filterIds,
  );

  static const int _minFilteredTarget = 6;
  static const int _maxAutoTopUpPages = 4;
  static const int _maxLoadMoreScanPages = 3;

  final RealDramaPageLoader _loader;
  final Map<String, _BoardStreamCache> _caches = {};

  /// 检测当前运行的核心是否已透传 `panel_selected_items`：
  /// - `null`：尚未探测（首次选择具体题材时探测一次）
  /// - `true`：服务端已生效，后续题材筛选走独立服务端分页流
  /// - `false`：当前核心未转发该参数，直接复用本榜缓存并做精准本地筛选+自动补页
  bool? _coreSupportsPanelFilter;
  int _generation = 0;

  @override
  RealDramaState build() => const RealDramaState();

  /// 切入「真人剧」频道时触发首屏加载；若已初始化且无错则直接复用状态。
  Future<void> ensureLoaded() async {
    if (state.loading) return;
    if (state.initialized && state.items.isNotEmpty) return;
    await _loadInitial(
      boardId: state.selectedBoardId,
      categoryId: state.selectedCategoryId,
      forceRefresh: false,
    );
  }

  /// 下拉刷新或错误重试：清空当前流缓存并重新拉取首屏。
  Future<void> refresh() async {
    await _loadInitial(
      boardId: state.selectedBoardId,
      categoryId: state.selectedCategoryId,
      forceRefresh: true,
    );
  }

  /// 切换二级榜单（推荐榜 / 热播榜 / 新剧榜 / 热搜榜 / 必看榜 / 收藏榜）。
  Future<void> selectBoard(String boardId) async {
    if (boardId.isEmpty) return;
    if (boardId == state.selectedBoardId &&
        state.selectedCategoryId.isEmpty &&
        state.initialized &&
        state.error == null) {
      return;
    }
    await _loadInitial(boardId: boardId, categoryId: '', forceRefresh: false);
  }

  /// 切换三级题材/男女频筛选。
  Future<void> selectCategory(String categoryId) async {
    if (categoryId == state.selectedCategoryId && state.error == null) return;
    final boardId = state.selectedBoardId;
    if (categoryId.isEmpty) {
      _generation++;
      final cache = _cacheFor(boardId);
      if (cache.items.isNotEmpty) {
        state = state.copyWith(
          selectedCategoryId: '',
          items: List.unmodifiable(cache.items),
          rawCount: cache.items.length,
          hasMore: cache.hasMore,
          loading: false,
          loadingMore: false,
          serverFiltered: false,
          clearError: true,
          initialized: true,
        );
        return;
      }
      await _loadInitial(boardId: boardId, categoryId: '', forceRefresh: false);
      return;
    }

    // 已经确认当前核心走服务端筛选时，按 (board, category) 独立缓存并拉流。
    if (_coreSupportsPanelFilter == true) {
      await _loadInitial(
        boardId: boardId,
        categoryId: categoryId,
        forceRefresh: false,
      );
      return;
    }

    // 首次选择题材：尝试携带 panel_selected_items 发一次首屏请求，探测核心是否透传。
    if (_coreSupportsPanelFilter == null) {
      await _probeOrFilterCategory(boardId: boardId, categoryId: categoryId);
      return;
    }

    // 核心暂未转发 panel_selected_items：立即基于本榜缓存做本地精准筛选，
    // 若命中条数不足再自动续拉少量页补足。
    await _applyLocalCategoryFilter(boardId: boardId, categoryId: categoryId);
  }

  /// 触底加载下一页，保持不断流且零 AI 混入。
  Future<void> loadMore() async {
    if (state.loading || state.loadingMore || !state.hasMore) return;
    final boardId = state.selectedBoardId;
    final categoryId = state.selectedCategoryId;
    final useServerFilter =
        categoryId.isNotEmpty && _coreSupportsPanelFilter == true;
    final cache = _cacheFor(
      useServerFilter ? '$boardId::$categoryId' : boardId,
    );
    if (!cache.hasMore || cache.nextOffset == null) {
      state = state.copyWith(hasMore: false);
      return;
    }

    final gen = _generation;
    state = state.copyWith(loadingMore: true, clearError: true);

    try {
      final option = state.activeBoard.findOption(categoryId);
      final beforeVisible = state.items.length;
      final maxPages = (!useServerFilter && categoryId.isNotEmpty)
          ? _maxLoadMoreScanPages
          : 1;
      for (var step = 0; step < maxPages; step++) {
        if (gen != _generation) return;
        final offset = cache.nextOffset;
        if (!cache.hasMore || offset == null) break;
        final page = await _loader(
          boardId: boardId,
          panelSelectedItem: useServerFilter ? categoryId : null,
          offset: offset,
          sessionId: cache.sessionId,
          filterIds: cache.seenIds.toList(growable: false),
        );
        if (gen != _generation) return;
        cache.mergePage(page);
        final visible = _visibleForCache(
          cache,
          option: useServerFilter ? null : option,
        );
        if (visible.length > beforeVisible) break;
      }
      if (gen != _generation) return;
      final visible = _visibleForCache(
        cache,
        option: useServerFilter ? null : option,
      );
      state = state.copyWith(
        items: visible,
        rawCount: cache.items.length,
        hasMore: cache.hasMore,
        loadingMore: false,
      );
    } catch (error) {
      if (gen != _generation) return;
      AppLog.w('real-drama', '翻页加载失败 ($boardId): $error');
      state = state.copyWith(loadingMore: false);
    }
  }

  Future<void> _loadInitial({
    required String boardId,
    required String categoryId,
    required bool forceRefresh,
  }) async {
    final gen = ++_generation;
    final useServerFilter =
        categoryId.isNotEmpty && _coreSupportsPanelFilter == true;
    final cacheKey = useServerFilter ? '$boardId::$categoryId' : boardId;
    final cache = _cacheFor(cacheKey);

    if (forceRefresh) {
      cache.reset();
    }

    if (!forceRefresh && cache.items.isNotEmpty) {
      final board = _findBoard(state.boards, boardId);
      final option = board?.findOption(categoryId);
      final visible = _visibleForCache(
        cache,
        option: useServerFilter ? null : option,
      );
      state = state.copyWith(
        selectedBoardId: boardId,
        selectedCategoryId: categoryId,
        items: visible,
        rawCount: cache.items.length,
        hasMore: cache.hasMore,
        loading: false,
        loadingMore: false,
        serverFiltered: useServerFilter,
        clearError: true,
        initialized: true,
      );
      if (!useServerFilter &&
          categoryId.isNotEmpty &&
          visible.length < _minFilteredTarget &&
          cache.hasMore) {
        await _topUpLocalFilter(
          gen: gen,
          boardId: boardId,
          categoryId: categoryId,
          cache: cache,
        );
      }
      return;
    }

    state = state.copyWith(
      selectedBoardId: boardId,
      selectedCategoryId: categoryId,
      items: const [],
      rawCount: 0,
      loading: true,
      loadingMore: false,
      hasMore: true,
      serverFiltered: useServerFilter,
      clearError: true,
    );

    try {
      final page = await _loader(
        boardId: boardId,
        panelSelectedItem: categoryId.isNotEmpty ? categoryId : null,
        offset: 0,
        sessionId: null,
        filterIds: const [],
      );
      if (gen != _generation) return;

      final boards = page.boards.isNotEmpty ? page.boards : state.boards;
      if (categoryId.isNotEmpty && _coreSupportsPanelFilter == null) {
        _coreSupportsPanelFilter = page.serverAppliedPanelId == categoryId;
      }

      final effectiveServerFilter =
          categoryId.isNotEmpty && _coreSupportsPanelFilter == true;
      final targetCache = _cacheFor(
        effectiveServerFilter ? '$boardId::$categoryId' : boardId,
      );
      if (forceRefresh) targetCache.reset();
      targetCache.mergePage(page);

      final board = _findBoard(boards, boardId);
      final option = board?.findOption(categoryId);
      final visible = _visibleForCache(
        targetCache,
        option: effectiveServerFilter ? null : option,
      );

      state = state.copyWith(
        boards: boards,
        selectedBoardId: boardId,
        selectedCategoryId: categoryId,
        items: visible,
        rawCount: targetCache.items.length,
        hasMore: targetCache.hasMore,
        loading: false,
        loadingMore: false,
        serverFiltered: effectiveServerFilter,
        clearError: true,
        initialized: true,
      );

      if (!effectiveServerFilter &&
          categoryId.isNotEmpty &&
          visible.length < _minFilteredTarget &&
          targetCache.hasMore) {
        await _topUpLocalFilter(
          gen: gen,
          boardId: boardId,
          categoryId: categoryId,
          cache: targetCache,
        );
      }
    } catch (error) {
      if (gen != _generation) return;
      AppLog.w('real-drama', '真人剧榜单加载失败 ($boardId): $error');
      state = state.copyWith(
        loading: false,
        loadingMore: false,
        error: '真人剧榜单暂时不可用，请稍后重试',
        initialized: true,
      );
    }
  }

  Future<void> _probeOrFilterCategory({
    required String boardId,
    required String categoryId,
  }) async {
    final gen = ++_generation;
    final boardCache = _cacheFor(boardId);
    final option = state.activeBoard.findOption(categoryId);
    final immediate = _visibleForCache(boardCache, option: option);

    // 先即时展示本地缓存命中的结果，同时探测一次服务端是否支持 panel_selected_items。
    state = state.copyWith(
      selectedCategoryId: categoryId,
      items: immediate,
      rawCount: boardCache.items.length,
      loading: immediate.isEmpty,
      loadingMore: immediate.isNotEmpty,
      clearError: true,
    );

    try {
      final page = await _loader(
        boardId: boardId,
        panelSelectedItem: categoryId,
        offset: 0,
        sessionId: null,
        filterIds: const [],
      );
      if (gen != _generation) return;

      final boards = page.boards.isNotEmpty ? page.boards : state.boards;
      final honored = page.serverAppliedPanelId == categoryId;
      _coreSupportsPanelFilter = honored;

      if (honored) {
        final serverCache = _cacheFor('$boardId::$categoryId')..reset();
        serverCache.mergePage(page);
        state = state.copyWith(
          boards: boards,
          selectedCategoryId: categoryId,
          items: List.unmodifiable(serverCache.items),
          rawCount: serverCache.items.length,
          hasMore: serverCache.hasMore,
          loading: false,
          loadingMore: false,
          serverFiltered: true,
          clearError: true,
          initialized: true,
        );
        return;
      }

      // 核心未转发 panel_selected_items：若本榜尚未缓存则并入首屏结果；
      // 若本榜已有更深页的缓存，只补齐缺失的题材元数据，避免把 nextOffset 回退到第 1 页。
      if (boardCache.items.isEmpty) {
        boardCache.mergePage(page);
      } else {
        for (final entry in page.itemMeta.entries) {
          boardCache.meta.putIfAbsent(entry.key, () => entry.value);
        }
      }
      final board = _findBoard(boards, boardId);
      final resolvedOption = board?.findOption(categoryId) ?? option;
      final visible = _visibleForCache(boardCache, option: resolvedOption);
      state = state.copyWith(
        boards: boards,
        selectedCategoryId: categoryId,
        items: visible,
        rawCount: boardCache.items.length,
        hasMore: boardCache.hasMore,
        loading: false,
        loadingMore: false,
        serverFiltered: false,
        clearError: true,
        initialized: true,
      );

      if (visible.length < _minFilteredTarget && boardCache.hasMore) {
        await _topUpLocalFilter(
          gen: gen,
          boardId: boardId,
          categoryId: categoryId,
          cache: boardCache,
        );
      }
    } catch (error) {
      if (gen != _generation) return;
      AppLog.w('real-drama', '题材筛选探测失败 ($boardId/$categoryId): $error');
      // 探测失败仍保留本地筛选结果，不把已有内容清空。
      state = state.copyWith(
        items: immediate,
        loading: false,
        loadingMore: false,
      );
    }
  }

  Future<void> _applyLocalCategoryFilter({
    required String boardId,
    required String categoryId,
  }) async {
    final gen = ++_generation;
    final cache = _cacheFor(boardId);
    final option = state.activeBoard.findOption(categoryId);
    final visible = _visibleForCache(cache, option: option);

    state = state.copyWith(
      selectedCategoryId: categoryId,
      items: visible,
      rawCount: cache.items.length,
      hasMore: cache.hasMore,
      loading: false,
      loadingMore: false,
      serverFiltered: false,
      clearError: true,
    );

    if (visible.length < _minFilteredTarget && cache.hasMore) {
      await _topUpLocalFilter(
        gen: gen,
        boardId: boardId,
        categoryId: categoryId,
        cache: cache,
      );
    }
  }

  Future<void> _topUpLocalFilter({
    required int gen,
    required String boardId,
    required String categoryId,
    required _BoardStreamCache cache,
  }) async {
    final option = state.activeBoard.findOption(categoryId);
    if (option == null || option.isAll) return;

    state = state.copyWith(loadingMore: true);
    try {
      for (var step = 0; step < _maxAutoTopUpPages; step++) {
        if (gen != _generation) return;
        final offset = cache.nextOffset;
        if (!cache.hasMore || offset == null) break;
        final page = await _loader(
          boardId: boardId,
          panelSelectedItem: null,
          offset: offset,
          sessionId: cache.sessionId,
          filterIds: cache.seenIds.toList(growable: false),
        );
        if (gen != _generation) return;
        cache.mergePage(page);
        final visible = _visibleForCache(cache, option: option);
        state = state.copyWith(
          items: visible,
          rawCount: cache.items.length,
          hasMore: cache.hasMore,
        );
        if (visible.length >= _minFilteredTarget) break;
      }
    } catch (error) {
      if (gen != _generation) return;
      AppLog.w('real-drama', '题材补页失败 ($boardId/$categoryId): $error');
    } finally {
      if (gen == _generation) {
        state = state.copyWith(loadingMore: false);
      }
    }
  }

  _BoardStreamCache _cacheFor(String key) =>
      _caches.putIfAbsent(key, _BoardStreamCache.new);

  List<MediaItem> _visibleForCache(
    _BoardStreamCache cache, {
    required RealDramaCategoryOption? option,
  }) {
    if (option == null || option.isAll) {
      return List.unmodifiable(cache.items);
    }
    return List.unmodifiable(
      cache.items.where(
        (item) => matchesRealDramaCategory(item, cache.meta[item.id], option),
      ),
    );
  }

  RealDramaBoard? _findBoard(List<RealDramaBoard> boards, String id) {
    for (final board in boards) {
      if (board.id == id) return board;
    }
    return null;
  }
}

final realDramaProvider = NotifierProvider<RealDramaNotifier, RealDramaState>(
  RealDramaNotifier.new,
);
