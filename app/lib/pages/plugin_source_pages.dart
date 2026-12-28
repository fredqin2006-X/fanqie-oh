import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_style_tokens.dart';
import '../services/drama_feature_preferences.dart';
import '../services/legado_source_store.dart';
import '../services/plugin_manager.dart';
import '../services/plugin_media_router.dart';
import '../widgets/book_source_error.dart';
import '../widgets/book_source_switcher.dart';
import '../widgets/category/category_dim_rail.dart';
import '../widgets/home/classic_home_rank_rail.dart';
import '../widgets/home/home_archive.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/home/home_skeleton.dart';
import '../widgets/home/home_tab_bar.dart';
import '../widgets/plugin_capability_degraded.dart';
import 'drama_page.dart';
import 'legado_book_pages.dart';
import 'plugin_novel_pages.dart';
import 'search_page.dart';

bool get usingDefaultBookSource =>
    LegadoSourceStore.instance.activeSource == null &&
    PluginManager.instance.activePlugin == null;

Future<void> openBookSourceSearch(
  BuildContext context, {
  String initialQuery = '',
  NavigatorState? navigator,
  bool replace = false,
}) async {
  final nav = navigator ?? Navigator.of(context);
  Future<void> navigate(Route<void> route) async {
    if (replace) {
      await nav.pushReplacement(route);
    } else {
      await nav.push(route);
    }
  }

  final activeLegado = LegadoSourceStore.instance.activeSource;
  if (activeLegado != null) {
    await navigate(
      MaterialPageRoute<void>(
        builder: (_) => LegadoSearchPage(
          initialSource: activeLegado,
          initialQuery: initialQuery,
        ),
      ),
    );
    return;
  }
  final active = PluginManager.instance.activePlugin;
  if (active != null) {
    await navigate(
      MaterialPageRoute<void>(
        builder: (_) => active.supportsSearch
            ? PluginNovelSearchPage(plugin: active, initialQuery: initialQuery)
            : PluginSourceSearchDegradedPage(plugin: active),
      ),
    );
    return;
  }
  final route = SearchRoute.open<void>(
    context,
    builder: (_) =>
        SearchPage(initialQuery: initialQuery.isEmpty ? null : initialQuery),
  );
  await navigate(route);
}

/// Media channels supported across first-class plugin book sources.
class PluginMediaChannel {
  const PluginMediaChannel({
    required this.id,
    required this.label,
    required this.icon,
  });

  final String id;
  final String label;
  final IconData icon;

  bool get visible =>
      DramaFeaturePreferences.allowsKind(pluginChannelToKind(id));

  bool isSupportedBy(InstalledPlugin plugin) {
    return switch (id) {
      'recommend' => plugin.hasCapability('home'),
      'novel' => plugin.supportsHome || plugin.supportsNovelFullChain,
      'short_story' => plugin.hasCapability('short_story'),
      'audio' => plugin.supportsAudio,
      'drama' => plugin.supportsDrama || plugin.supportsDiscover,
      'motion_comic' => plugin.supportsMotionComic,
      'comic' => plugin.supportsComic,
      _ => plugin.supportsHome,
    };
  }
}

const List<PluginMediaChannel> kPluginMediaChannels = [
  PluginMediaChannel(
    id: 'recommend',
    label: '推荐',
    icon: Icons.auto_awesome_outlined,
  ),
  PluginMediaChannel(id: 'novel', label: '小说', icon: Icons.menu_book_outlined),
  PluginMediaChannel(
    id: 'drama',
    label: '短剧',
    icon: Icons.smart_display_outlined,
  ),
  PluginMediaChannel(
    id: 'motion_comic',
    label: '漫剧',
    icon: Icons.movie_filter_outlined,
  ),
  PluginMediaChannel(
    id: 'comic',
    label: '漫画',
    icon: Icons.auto_stories_outlined,
  ),
  PluginMediaChannel(id: 'audio', label: '听书', icon: Icons.headphones_outlined),
  PluginMediaChannel(
    id: 'short_story',
    label: '短篇',
    icon: Icons.article_outlined,
  ),
];

const List<({String label, String rankId})> _kPluginHomeRankBoards = [
  (label: '推荐榜', rankId: 'default'),
  (label: '完本榜', rankId: 'completed'),
  (label: '巅峰榜', rankId: 'peak'),
  (label: '口碑榜', rankId: 'score'),
];

/// Home feed body rendered when a first-class WASM plugin book source is active.
/// Reuses the built-in [HomeMediaCard] + [homeShelfDelegate] grid layout so
/// covers, authors, heat/scores, and tags match the built-in store seamlessly.
class PluginSourceHomeBody extends StatefulWidget {
  const PluginSourceHomeBody({
    super.key,
    required this.plugin,
    this.loader,
    this.rankingsLoader,
    this.initialChannelId,
    this.showChannelStrip = true,
    this.hasHomeToolbar = false,
  });

  final InstalledPlugin plugin;

  /// Optional initial channel (e.g. `'drama'` when hosted in the bottom Drama tab).
  final String? initialChannelId;

  /// Whether to show the channel selector strip at the top.
  final bool showChannelStrip;
  final bool hasHomeToolbar;

  /// Optional test loader to inject synthetic/partial items without FFI.
  final Future<List<PluginDiscoverItem>> Function(
    InstalledPlugin plugin,
    String channel,
  )?
  loader;

  final Future<List<PluginRankItem>> Function(
    InstalledPlugin plugin,
    String rankId,
  )?
  rankingsLoader;

  @override
  State<PluginSourceHomeBody> createState() => _PluginSourceHomeBodyState();
}

class _PluginSourceHomeBodyState extends State<PluginSourceHomeBody> {
  static final Map<String, List<PluginDiscoverItem>> _memoryFeedCache = {};
  static const String _diskCachePrefix = 'fq_plugin_home_cache_v1_';

  List<PluginDiscoverItem> _items = const [];
  final _rankBoards = <int, List<PluginRankItem>>{};
  bool _loading = false;
  int? _pendingBoard;
  Object? _error;
  int _channelIndex = 0;
  int _rankBoardIndex = 0;
  int _loadSeq = 0;
  int _rankLoadSeq = 0;

  PluginMediaChannel get _channel => kPluginMediaChannels[_channelIndex];

  bool get _isRecommendation => _channel.id == 'recommend';
  bool get _hasRankRail => _isRecommendation && widget.plugin.supportsRankings;

  String _cacheKey(InstalledPlugin plugin, String channelId) =>
      '${plugin.id}@${plugin.version}::$channelId';

  String _diskCacheKey(InstalledPlugin plugin, String channelId) =>
      '$_diskCachePrefix${plugin.id}_${plugin.version}_$channelId';

  Future<List<PluginDiscoverItem>?> _readDiskCache(
    InstalledPlugin plugin,
    String channelId,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_diskCacheKey(plugin, channelId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final items = decoded
          .whereType<Map>()
          .map((e) => PluginDiscoverItem.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.bookId.isNotEmpty)
          .toList(growable: false);
      return items.isEmpty ? null : items;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDiskCache(
    InstalledPlugin plugin,
    String channelId,
    List<PluginDiscoverItem> items,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final trimmed = items.take(20).map((e) => e.toJson()).toList();
      await prefs.setString(
        _diskCacheKey(plugin, channelId),
        jsonEncode(trimmed),
      );
    } catch (_) {
      // Best-effort first-screen cache.
    }
  }

  @override
  void initState() {
    super.initState();
    DramaFeaturePreferences.visibility.addListener(_onDramaChanged);
    _channelIndex = _defaultChannelIndex(widget.plugin);
    if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
      _loadFromCacheOrFetch();
    }
  }

  @override
  void dispose() {
    DramaFeaturePreferences.visibility.removeListener(_onDramaChanged);
    super.dispose();
  }

  void _onDramaChanged() {
    // 底部短剧页由壳层直接卸载，只有首页需要换到可用频道。
    if (!widget.showChannelStrip) return;
    if (!_channel.visible) {
      _selectChannel(_defaultChannelIndex(widget.plugin));
    } else {
      setState(() {});
    }
  }

  int _defaultChannelIndex(InstalledPlugin plugin) {
    final preferred = widget.initialChannelId;
    if (preferred != null && preferred.isNotEmpty) {
      final idx = kPluginMediaChannels.indexWhere(
        (c) => c.id == preferred && c.visible,
      );
      if (idx >= 0) return idx;
    }
    for (var i = 0; i < kPluginMediaChannels.length; i++) {
      final channel = kPluginMediaChannels[i];
      if (channel.visible && channel.isSupportedBy(plugin)) return i;
    }
    return 0;
  }

  @override
  void didUpdateWidget(covariant PluginSourceHomeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plugin.id != widget.plugin.id ||
        oldWidget.plugin.version != widget.plugin.version ||
        oldWidget.initialChannelId != widget.initialChannelId) {
      _loadSeq++;
      _rankLoadSeq++;
      _items = const [];
      _rankBoards.clear();
      _pendingBoard = null;
      _error = null;
      _rankBoardIndex = 0;
      _channelIndex = _defaultChannelIndex(widget.plugin);
      if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
        _loadFromCacheOrFetch();
      }
    }
  }

  Future<void> _loadRankBoard(int boardIndex, {bool force = false}) async {
    final seq = ++_rankLoadSeq;
    if (!force && _rankBoards.containsKey(boardIndex)) {
      setState(() {
        _rankBoardIndex = boardIndex;
        _pendingBoard = null;
      });
      return;
    }
    final plugin = widget.plugin;
    final board = _kPluginHomeRankBoards[boardIndex];
    setState(() => _pendingBoard = boardIndex);
    List<PluginRankItem> books;
    try {
      books = widget.rankingsLoader != null
          ? await widget.rankingsLoader!(plugin, board.rankId)
          : await PluginManager.instance.rankings(plugin, rankId: board.rankId);
    } catch (_) {
      books = const [];
    }
    if (!mounted || seq != _rankLoadSeq) return;
    setState(() {
      _pendingBoard = null;
      if (books.isNotEmpty) {
        _rankBoards[boardIndex] = books;
        _rankBoardIndex = boardIndex;
      }
    });
    if (books.isEmpty && _hasRankRail && _rankBoards.isNotEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${board.label}暂时无法加载')));
    }
  }

  void _loadFromCacheOrFetch() {
    if (_hasRankRail && _pendingBoard == null && _rankBoards.isEmpty) {
      unawaited(_loadRankBoard(_rankBoardIndex));
    }
    if (widget.loader == null) {
      final cached = _memoryFeedCache[_cacheKey(widget.plugin, _channel.id)];
      if (cached != null && cached.isNotEmpty) {
        _items = cached;
        _loading = false;
        _error = null;
        return;
      }
      unawaited(_loadWithDiskWarmup());
      return;
    }
    _load();
  }

  Future<void> _loadWithDiskWarmup() async {
    final seq = ++_loadSeq;
    final plugin = widget.plugin;
    final channelId = _channel.id;
    setState(() {
      _loading = true;
      _error = null;
    });
    final cached = await _readDiskCache(plugin, channelId);
    if (!mounted || seq != _loadSeq) return;
    if (cached != null && cached.isNotEmpty) {
      _memoryFeedCache[_cacheKey(plugin, channelId)] = cached;
      setState(() {
        _items = cached;
        _loading = false;
      });
    }
    await _load(
      silentIfNonEmpty: cached != null && cached.isNotEmpty,
      seq: seq,
    );
  }

  void _selectChannel(int index) {
    if (_channelIndex == index || !kPluginMediaChannels[index].visible) return;
    _loadSeq++;
    setState(() {
      _channelIndex = index;
      _items = const [];
      _error = null;
    });
    if (_channel.isSupportedBy(widget.plugin) && widget.plugin.supportsHome) {
      _loadFromCacheOrFetch();
    }
  }

  Future<void> _refresh() async {
    await Future.wait([
      _load(silentIfNonEmpty: true),
      if (_hasRankRail)
        _loadRankBoard(_pendingBoard ?? _rankBoardIndex, force: true),
    ]);
  }

  Future<void> _load({bool silentIfNonEmpty = false, int? seq}) async {
    final activeSeq = seq ?? ++_loadSeq;
    final plugin = widget.plugin;
    final channelId = _channel.id;
    if (!silentIfNonEmpty || _items.isEmpty) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = widget.loader != null
          ? await widget.loader!(plugin, channelId)
          : await PluginManager.instance.home(plugin, channel: channelId);
      if (widget.loader == null && list.isNotEmpty) {
        _memoryFeedCache[_cacheKey(plugin, channelId)] = list;
        unawaited(_writeDiskCache(plugin, channelId, list));
      }
      if (!mounted || activeSeq != _loadSeq) return;
      setState(() {
        _items = list;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || activeSeq != _loadSeq) return;
      setState(() {
        if (_items.isEmpty) {
          _error = e;
        }
        _loading = false;
      });
    }
  }

  Widget _buildChannelStrip() {
    // 渲染下标随开关变化，缓存和请求始终指向原频道。
    final indexes = [
      for (final (index, channel) in kPluginMediaChannels.indexed)
        if (channel.visible) index,
    ];
    return HomeTabBar(
      selectedIndex: indexes.indexOf(_channelIndex),
      onSelect: (index) => _selectChannel(indexes[index]),
      categories: [
        for (final i in indexes) HomeCategory(kPluginMediaChannels[i].label),
      ],
      tabKeys: [
        for (final i in indexes)
          ValueKey('plugin_media_channel_${kPluginMediaChannels[i].id}'),
      ],
    );
  }

  Widget? _buildRankRail() {
    if (!_hasRankRail) return null;
    final plugin = widget.plugin;
    final selected = _pendingBoard ?? _rankBoardIndex;
    final entries = visiblePluginRanks(
      _rankBoards[selected] ?? const <PluginRankItem>[],
    );
    if (entries.isEmpty && _pendingBoard == null) return null;
    return ClassicHomeRankRail(
      title: '排行榜',
      names: [for (final board in _kPluginHomeRankBoards) board.label],
      selectedIndex: selected,
      books: [
        for (final entry in entries)
          entry.toDiscoverItem().toMediaItem(source: plugin.id),
      ],
      loading: entries.isEmpty && _pendingBoard != null,
      onSelect: (index) {
        if (index != selected) unawaited(_loadRankBoard(index));
      },
      onOpen: (item) => openPluginMediaCard(
        context,
        plugin: plugin,
        item: entries
            .firstWhere((entry) => entry.bookId == item.id)
            .toDiscoverItem(),
        channelId: 'novel',
      ),
      onMore: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => PluginSourceRankPage(plugin: plugin),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channelSupported = _channel.isSupportedBy(widget.plugin);
    Widget content;
    if (!widget.plugin.supportsHome) {
      content = PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '首页',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      );
    } else if (!channelSupported) {
      content = PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '${_channel.label}频道',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      );
    } else if (_loading && _items.isEmpty) {
      content = SingleChildScrollView(
        padding: EdgeInsets.only(bottom: homeBottomClearance(context)),
        child: const HomeSkeleton(),
      );
    } else if (_error != null && _items.isEmpty) {
      content = BookSourceError(
        title: '${_channel.label}频道暂时无法打开',
        error: _error!,
        onRetry: _refresh,
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
        bottomInset: homeBottomClearance(context),
      );
    } else {
      final kind = pluginChannelToKind(_channel.id);
      final items = visiblePluginItems(_items);
      final tokens = AppStyleTokens.of(context);
      final classic = tokens.isClassic;
      final radius = classic ? 12.0 : tokens.coverRadius;
      final rankRail = _buildRankRail();
      content = LayoutBuilder(
        builder: (context, constraints) {
          final gridWidth = (constraints.maxWidth - homeGutter * 2).clamp(
            200.0,
            double.infinity,
          );
          final cardWidth = homeShelfCardWidth(context, gridWidth);
          return RefreshIndicator(
            onRefresh: _refresh,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (rankRail != null)
                  SliverToBoxAdapter(child: rankRail)
                else if (!widget.hasHomeToolbar)
                  SliverPadding(
                    padding: widget.hasHomeToolbar
                        ? const EdgeInsets.fromLTRB(
                            homeGutter,
                            4,
                            homeGutter,
                            6,
                          )
                        : const EdgeInsets.fromLTRB(
                            homeGutter,
                            8,
                            homeGutter,
                            12,
                          ),
                    sliver: SliverToBoxAdapter(
                      child: _PluginSourceBanner(
                        plugin: widget.plugin,
                        hasHomeToolbar: widget.hasHomeToolbar,
                      ),
                    ),
                  ),
                if (_isRecommendation)
                  const SliverToBoxAdapter(
                    child: HomeSectionHeader(title: '为你推荐'),
                  ),
                if (items.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: Text('当前频道暂无内容')),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      homeGutter,
                      widget.hasHomeToolbar ? 8 : 0,
                      homeGutter,
                      0,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: homeShelfDelegate(context, gridWidth),
                      delegate: SliverChildBuilderDelegate((context, index) {
                        final raw = items[index];
                        final media = raw.toMediaItem(
                          kind: kind,
                          source: widget.plugin.id,
                        );
                        return HomeMediaCard(
                          item: media,
                          coverWidth: cardWidth,
                          radius: radius,
                          titleSize: classic ? 15 : homeCardTitleSize,
                          archiveCode: classic ? null : homeFileCode(media),
                          onTap: () => openPluginMediaCard(
                            context,
                            plugin: widget.plugin,
                            item: raw,
                            channelId: _isRecommendation
                                ? 'novel'
                                : _channel.id,
                          ),
                        );
                      }, childCount: items.length),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(height: homeBottomClearance(context)),
                ),
              ],
            ),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showChannelStrip) _buildChannelStrip(),
        Expanded(child: content),
      ],
    );
  }
}

class _PluginSourceBanner extends StatelessWidget {
  const _PluginSourceBanner({
    required this.plugin,
    required this.hasHomeToolbar,
  });

  final InstalledPlugin plugin;
  final bool hasHomeToolbar;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final rankings = TextButton.icon(
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => PluginSourceRankPage(plugin: plugin),
        ),
      ),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(
        plugin.supportsRankings ? Icons.leaderboard_outlined : Icons.block,
        size: 16,
      ),
      label: Text(plugin.supportsRankings ? '榜单' : '不支持榜单'),
    );
    if (hasHomeToolbar) {
      return const SizedBox.shrink();
    }
    final caps = plugin.capabilityLabels.join(' / ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                plugin.isOfficial
                    ? Icons.verified_outlined
                    : Icons.extension_outlined,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '当前书源：${plugin.name}（v${plugin.version}）· $caps',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: palette.ink),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => showBookSourceSwitcherSheet(context),
                child: const Text('切换'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ActionChip(
                avatar: Icon(
                  plugin.supportsSearch ? Icons.search : Icons.block,
                  size: 16,
                ),
                label: Text(plugin.supportsSearch ? '搜索' : '搜索(未支持)'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => plugin.supportsSearch
                          ? PluginNovelSearchPage(plugin: plugin)
                          : PluginSourceSearchDegradedPage(plugin: plugin),
                    ),
                  );
                },
              ),
              ActionChip(
                avatar: Icon(
                  plugin.supportsCategories
                      ? Icons.category_outlined
                      : Icons.block,
                  size: 16,
                ),
                label: Text(plugin.supportsCategories ? '分类' : '分类(未支持)'),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => PluginSourceCategoryPage(plugin: plugin),
                    ),
                  );
                },
              ),
              rankings,
            ],
          ),
        ],
      ),
    );
  }
}

const _pluginCategoryTabs = <({String label, int value})>[
  (label: '男生', value: 1),
  (label: '女生', value: 2),
  (label: '有声书', value: 3),
  (label: '出版', value: 4),
  (label: '短剧', value: 6),
  (label: '漫画', value: 5),
];

const _pluginCategoryDimensions = ['热门标签', '主题', '角色', '情节'];
const _pluginCategoryCollapsedCount = 30;
const _pluginCategoryTargetChipWidth = 170.0;

int _pluginCategoryColumnsFor(double contentWidth) =>
    (contentWidth / _pluginCategoryTargetChipWidth).floor().clamp(3, 10);

class _PluginCategorySection {
  const _PluginCategorySection(this.title, this.items);

  final String title;
  final List<PluginCategoryItem> items;
}

/// Category page routed from HomePage when a plugin book source is active.
/// The plugin data path remains intact while its surface follows v1.0.207.
class PluginSourceCategoryPage extends StatefulWidget {
  const PluginSourceCategoryPage({
    super.key,
    required this.plugin,
    this.loader,
    this.searchLoader,
  });

  final InstalledPlugin plugin;
  final Future<List<PluginCategoryItem>> Function(
    InstalledPlugin plugin,
    int tab,
  )?
  loader;
  final Future<List<PluginDiscoverItem>> Function(
    InstalledPlugin plugin,
    String query,
  )?
  searchLoader;

  @override
  State<PluginSourceCategoryPage> createState() =>
      _PluginSourceCategoryPageState();
}

class _PluginSourceCategoryPageState extends State<PluginSourceCategoryPage> {
  static final Map<String, List<PluginCategoryItem>> _categoryCache = {};

  List<PluginCategoryItem> _rawCategories = const [];
  List<_PluginCategorySection> _sections = const [];
  bool _loading = false;
  Object? _error;
  int _tabValue = 1;
  int _selected = 0;
  int _columns = 3;
  int _loadGeneration = 0;
  bool _programmaticScroll = false;
  final Set<int> _expanded = <int>{};
  final ScrollController _scroll = ScrollController();

  String _cacheKey(int tab) =>
      '${widget.plugin.id}@${widget.plugin.version}::$tab';

  @override
  void initState() {
    super.initState();
    DramaFeaturePreferences.visibility.addListener(_onDramaChanged);
    _scroll.addListener(_onScroll);
    if (widget.plugin.supportsCategories) {
      final cached = _categoryCache[_cacheKey(_tabValue)];
      if (cached != null && cached.isNotEmpty) {
        _setCategories(cached);
      } else {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    DramaFeaturePreferences.visibility.removeListener(_onDramaChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onDramaChanged() {
    if (!DramaFeaturePreferences.visible && _tabValue == 6) {
      _selectTab(_pluginCategoryTabs.first.value);
    } else {
      setState(() => _setCategories(_rawCategories));
    }
  }

  void _setCategories(List<PluginCategoryItem> items) {
    _rawCategories = items;
    _sections = _sectionsFor(items);
    _selected = 0;
    _expanded.clear();
  }

  static List<_PluginCategorySection> _sectionsFor(
    List<PluginCategoryItem> raw,
  ) {
    final items = raw
        .where((item) => DramaFeaturePreferences.allowsLabel(item.name))
        .toList(growable: false);
    if (items.isEmpty) return const [];
    final sections = <_PluginCategorySection>[
      _PluginCategorySection('热门标签', items),
    ];
    for (final dimension in _pluginCategoryDimensions.skip(1)) {
      final matching = items
          .where((item) => _matchesDimension(item.group, dimension))
          .toList(growable: false);
      if (matching.isNotEmpty) {
        sections.add(_PluginCategorySection(dimension, matching));
      }
    }
    return sections;
  }

  static bool _matchesDimension(String group, String dimension) {
    final value = group.trim().toLowerCase();
    if (value.isEmpty) return false;
    final aliases = switch (dimension) {
      '主题' => const {'主题', 'theme', '1048576'},
      '角色' => const {'角色', 'role', '3145728'},
      '情节' => const {'情节', 'plot'},
      _ => const <String>{},
    };
    return aliases.contains(value);
  }

  Future<void> _load() async {
    final target = _tabValue;
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = widget.loader != null
          ? await widget.loader!(widget.plugin, target)
          : await PluginManager.instance.categories(widget.plugin, tab: target);
      if (!mounted || generation != _loadGeneration) return;
      if (list.isNotEmpty) {
        _categoryCache[_cacheKey(target)] = list;
      }
      setState(() {
        _setCategories(list);
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _selectTab(int tab) {
    if (_tabValue == tab || (tab == 6 && !DramaFeaturePreferences.visible)) {
      return;
    }
    _tabValue = tab;
    _loadGeneration++;
    final cached = _categoryCache[_cacheKey(tab)];
    if (cached != null && cached.isNotEmpty) {
      setState(() {
        _setCategories(cached);
        _loading = false;
        _error = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
      return;
    }
    unawaited(_load());
  }

  double _sectionHeight(int index) {
    final section = _sections[index];
    final visible = _expanded.contains(index)
        ? section.items.length
        : section.items.length.clamp(0, _pluginCategoryCollapsedCount);
    final rows = (visible / _columns).ceil();
    return 16 + 24 + rows * 40.0;
  }

  double _sectionOffset(int index) {
    var offset = 0.0;
    for (var sectionIndex = 0; sectionIndex < index; sectionIndex++) {
      offset += _sectionHeight(sectionIndex);
    }
    return offset;
  }

  void _onScroll() {
    if (_programmaticScroll || _sections.isEmpty) return;
    var selected = 0;
    for (
      var sectionIndex = 0;
      sectionIndex < _sections.length;
      sectionIndex++
    ) {
      if (_sectionOffset(sectionIndex) <= _scroll.offset + 1) {
        selected = sectionIndex;
      }
    }
    if (selected != _selected) setState(() => _selected = selected);
  }

  void _scrollToSection(int index) {
    if (!_scroll.hasClients || index >= _sections.length) return;
    setState(() => _selected = index);
    final target = _sectionOffset(
      index,
    ).clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
    _programmaticScroll = true;
    _scroll
        .animateTo(
          target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.ease,
        )
        .whenComplete(() {
          _programmaticScroll = false;
          if (mounted && _selected != index) setState(() => _selected = index);
        });
  }

  void _toggleSection(int index) {
    setState(() {
      if (!_expanded.remove(index)) _expanded.add(index);
    });
  }

  void _openSearch({String query = ''}) {
    if (!widget.plugin.supportsSearch) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('当前书源「${widget.plugin.name}」未声明「搜索」能力')),
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PluginNovelSearchPage(
          plugin: widget.plugin,
          initialQuery: query,
          searchLoader: widget.searchLoader,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Scaffold(
      backgroundColor: palette.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _PluginCategoryTopBar(
              selected: _tabValue,
              onSelect: _selectTab,
              onBack: () => Navigator.maybePop(context),
              onSearch: _openSearch,
            ),
            if (!widget.plugin.supportsCategories)
              Expanded(
                child: PluginCapabilityDegradedView(
                  plugin: widget.plugin,
                  capabilityLabel: '分类',
                  onSwitchSource: () => showBookSourceSwitcherSheet(context),
                ),
              )
            else if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Expanded(
                child: BookSourceError(
                  title: '未能打开分类',
                  error: _error!,
                  onRetry: _load,
                ),
              )
            else if (_sections.isEmpty)
              const Expanded(child: Center(child: Text('暂无可显示的分类')))
            else
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    _columns = _pluginCategoryColumnsFor(
                      constraints.maxWidth - categoryDimRailWidth - 32,
                    );
                    return Row(
                      children: [
                        CategoryDimRail(
                          titles: [
                            for (final section in _sections) section.title,
                          ],
                          selectedIndex: _selected,
                          onSelect: _scrollToSection,
                        ),
                        Expanded(
                          child: _PluginCategorySectionList(
                            sections: _sections,
                            columns: _columns,
                            controller: _scroll,
                            expanded: _expanded,
                            onToggle: _toggleSection,
                            onTap: (item) => _openSearch(query: item.name),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PluginCategoryTopBar extends StatelessWidget {
  const _PluginCategoryTopBar({
    required this.selected,
    required this.onSelect,
    required this.onBack,
    required this.onSearch,
  });

  final int selected;
  final ValueChanged<int> onSelect;
  final VoidCallback onBack;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final tabs = [
      for (final tab in _pluginCategoryTabs)
        if (DramaFeaturePreferences.allowsLabel(tab.label)) tab,
    ];
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          IconButton(
            key: const Key('plugin_category_back'),
            icon: Icon(Icons.chevron_left, color: palette.ink),
            onPressed: onBack,
          ),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 8),
              itemCount: tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 24),
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final isSelected = tab.value == selected;
                return GestureDetector(
                  key: ValueKey('plugin_category_tab_${tab.value}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(tab.value),
                  child: Center(
                    child: Text(
                      tab.label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: isSelected
                            ? FontWeight.w700
                            : FontWeight.w400,
                        color: isSelected
                            ? palette.ink
                            : (palette.eink
                                  ? palette.ink
                                  : const Color(0xFF8C8C8C)),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            key: const Key('plugin_category_search'),
            icon: Icon(Icons.search, size: 20, color: palette.ink),
            tooltip: '搜索',
            onPressed: onSearch,
          ),
        ],
      ),
    );
  }
}

class _PluginCategorySectionList extends StatelessWidget {
  const _PluginCategorySectionList({
    required this.sections,
    required this.columns,
    required this.controller,
    required this.expanded,
    required this.onToggle,
    required this.onTap,
  });

  final List<_PluginCategorySection> sections;
  final int columns;
  final ScrollController controller;
  final Set<int> expanded;
  final ValueChanged<int> onToggle;
  final ValueChanged<PluginCategoryItem> onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      decoration: BoxDecoration(
        color: palette.canvas,
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: sections.isEmpty
          ? Center(
              child: Text('分类暂时没有内容', style: TextStyle(color: palette.muted)),
            )
          : ListView.builder(
              key: const ValueKey('plugin_category_tile_list'),
              controller: controller,
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                16 + MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: sections.length,
              itemBuilder: (context, index) => _PluginCategorySectionView(
                section: sections[index],
                sectionIndex: index,
                columns: columns,
                isExpanded: expanded.contains(index),
                onToggle: () => onToggle(index),
                onTap: onTap,
              ),
            ),
    );
  }
}

class _PluginCategorySectionView extends StatelessWidget {
  const _PluginCategorySectionView({
    required this.section,
    required this.sectionIndex,
    required this.columns,
    required this.isExpanded,
    required this.onToggle,
    required this.onTap,
  });

  final _PluginCategorySection section;
  final int sectionIndex;
  final int columns;
  final bool isExpanded;
  final VoidCallback onToggle;
  final ValueChanged<PluginCategoryItem> onTap;

  @override
  Widget build(BuildContext context) {
    final collapsible = section.items.length > _pluginCategoryCollapsedCount;
    final visible = collapsible && !isExpanded
        ? section.items.take(_pluginCategoryCollapsedCount).toList()
        : section.items;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: SizedBox(
            height: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  section.title,
                  style: TextStyle(
                    fontSize: 12,
                    color: HomePalette.of(context).muted,
                  ),
                ),
                if (collapsible)
                  GestureDetector(
                    key: ValueKey('plugin_category_expand_$sectionIndex'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onToggle,
                    child: Text(
                      isExpanded ? '收起' : '展开',
                      style: TextStyle(
                        fontSize: 12,
                        color: HomePalette.of(context).muted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        for (var start = 0; start < visible.length; start += columns)
          _PluginCategoryChipRow(
            items: visible.sublist(
              start,
              (start + columns).clamp(0, visible.length),
            ),
            columns: columns,
            onTap: onTap,
          ),
      ],
    );
  }
}

class _PluginCategoryChipRow extends StatelessWidget {
  const _PluginCategoryChipRow({
    required this.items,
    required this.columns,
    required this.onTap,
  });

  final List<PluginCategoryItem> items;
  final int columns;
  final ValueChanged<PluginCategoryItem> onTap;

  @override
  Widget build(BuildContext context) {
    final cells = <Widget>[];
    for (var index = 0; index < columns; index++) {
      if (index > 0) cells.add(const SizedBox(width: 7));
      cells.add(
        Expanded(
          child: index < items.length
              ? _PluginCategoryChip(
                  item: items[index],
                  onTap: () => onTap(items[index]),
                )
              : const SizedBox(),
        ),
      );
    }
    return Row(children: cells);
  }
}

class _PluginCategoryChip extends StatelessWidget {
  const _PluginCategoryChip({required this.item, required this.onTap});

  final PluginCategoryItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: HomePressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        semanticLabel: '搜索${item.name}分类',
        child: Container(
          key: ValueKey('plugin_category_tile_${item.id}_${item.name}'),
          height: 30,
          decoration: BoxDecoration(
            color: palette.eink
                ? Colors.white
                : (palette.dark ? palette.soft : const Color(0xFFECECEC)),
            borderRadius: BorderRadius.circular(6),
            border: palette.eink ? Border.all(color: palette.line) : null,
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: palette.ink),
                ),
              ),
              if (item.count > 0) ...[
                const SizedBox(width: 4),
                Text(
                  '${item.count} 本',
                  style: TextStyle(fontSize: 11, color: palette.muted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Rankings page routed from HomePage when a plugin book source is active.
/// Renders built-in-style rank cards with cover artwork, rank medal, author,
/// heat/score, category/tag pills, and synopsis excerpt.
class PluginSourceRankPage extends StatefulWidget {
  const PluginSourceRankPage({super.key, required this.plugin, this.loader});

  final InstalledPlugin plugin;
  final Future<List<PluginRankItem>> Function(InstalledPlugin plugin)? loader;

  @override
  State<PluginSourceRankPage> createState() => _PluginSourceRankPageState();
}

class _PluginSourceRankPageState extends State<PluginSourceRankPage> {
  static final Map<String, List<PluginRankItem>> _rankCache = {};

  List<PluginRankItem> _items = const [];
  bool _loading = false;
  Object? _error;

  String get _cacheKey => '${widget.plugin.id}@${widget.plugin.version}';

  @override
  void initState() {
    super.initState();
    if (widget.plugin.supportsRankings) {
      if (widget.loader == null) {
        final cached = _rankCache[_cacheKey];
        if (cached != null && cached.isNotEmpty) {
          _items = cached;
          return;
        }
      }
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = widget.loader != null
          ? await widget.loader!(widget.plugin)
          : await PluginManager.instance.rankings(widget.plugin);
      if (widget.loader == null && list.isNotEmpty) {
        _rankCache[_cacheKey] = list;
      }
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Color _rankBadgeColor(int rank, HomePalette palette) => switch (rank) {
    1 => const Color(0xFFD93829),
    2 => const Color(0xFFE67E22),
    3 => const Color(0xFFD4A017),
    _ => palette.muted.withValues(alpha: 0.72),
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    builder: (context, _, _) => _buildRankPage(context),
  );

  Widget _buildRankPage(BuildContext context) {
    final palette = HomePalette.of(context);
    final items = visiblePluginRanks(_items);
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(title: Text('${widget.plugin.name} · 榜单')),
      body: !widget.plugin.supportsRankings
          ? PluginCapabilityDegradedView(
              plugin: widget.plugin,
              capabilityLabel: '榜单',
              onSwitchSource: () => showBookSourceSwitcherSheet(context),
            )
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? BookSourceError(title: '未能打开榜单', error: _error!, onRetry: _load)
          : items.isEmpty
          ? const Center(child: Text('暂无可显示的榜单内容'))
          : ListView.separated(
              padding: const EdgeInsets.all(homeGutter),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, index) {
                final item = items[index];
                final discover = item.toDiscoverItem();
                final media = discover.toMediaItem(source: widget.plugin.id);
                final badgeColor = _rankBadgeColor(item.rank, palette);
                return Material(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      if (!widget.plugin.supportsDetail ||
                          !allowsPluginMedia(item.category, item.tags)) {
                        return;
                      }
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => PluginNovelDetailPage(
                            plugin: widget.plugin,
                            bookId: item.bookId,
                            initialTitle: item.title,
                            initialItem: discover,
                          ),
                        ),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: palette.line),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: SizedBox(
                                  width: 68,
                                  height: 92,
                                  child: StoryCover(
                                    item: media,
                                    cacheWidth: 204,
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 0,
                                left: 0,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeColor,
                                    borderRadius: const BorderRadius.only(
                                      topLeft: Radius.circular(8),
                                      bottomRight: Radius.circular(8),
                                    ),
                                  ),
                                  child: Text(
                                    '${item.rank}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: palette.ink,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    if (item.author.isNotEmpty) item.author,
                                    if (item.category.isNotEmpty) item.category,
                                    if (item.score.isNotEmpty) item.score,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.muted,
                                  ),
                                ),
                                if (item.intro.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    item.intro,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      height: 1.35,
                                      color: palette.muted,
                                    ),
                                  ),
                                ],
                                if (item.tags.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    children: [
                                      for (final tag in item.tags.take(3))
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.canvas,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                            border: Border.all(
                                              color: palette.line,
                                            ),
                                          ),
                                          child: Text(
                                            tag,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: palette.muted,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class PluginDramaTabPage extends StatelessWidget {
  const PluginDramaTabPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PluginManager.instance,
        LegadoSourceStore.instance,
      ]),
      builder: (context, _) {
        final legado = LegadoSourceStore.instance.activeSource;
        final plugin = PluginManager.instance.activePlugin;
        if (legado == null && plugin == null) return const DramaPage();
        return Scaffold(
          backgroundColor: HomePalette.of(context).canvas,
          body: SafeArea(
            bottom: false,
            child: legado != null
                ? LegadoSourceHomeBody(source: legado)
                : PluginSourceHomeBody(
                    plugin: plugin!,
                    initialChannelId: 'drama',
                    showChannelStrip: false,
                  ),
          ),
        );
      },
    );
  }
}

/// Degraded search page shown when the active plugin does not declare `search`.
class PluginSourceSearchDegradedPage extends StatelessWidget {
  const PluginSourceSearchDegradedPage({super.key, required this.plugin});

  final InstalledPlugin plugin;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${plugin.name} · 搜索')),
      body: PluginCapabilityDegradedView(
        plugin: plugin,
        capabilityLabel: '搜索',
        onSwitchSource: () => showBookSourceSwitcherSheet(context),
      ),
    );
  }
}

/// Book comments section embedded in `PluginNovelDetailPage`.
class PluginBookCommentsSection extends StatefulWidget {
  const PluginBookCommentsSection({
    super.key,
    required this.plugin,
    required this.bookId,
  });

  final InstalledPlugin plugin;
  final String bookId;

  @override
  State<PluginBookCommentsSection> createState() =>
      _PluginBookCommentsSectionState();
}

class _PluginBookCommentsSectionState extends State<PluginBookCommentsSection> {
  List<PluginCommentItem> _comments = const [];
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    if (widget.plugin.supportsBookReviews) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await PluginManager.instance.bookComments(
        widget.plugin,
        widget.bookId,
      );
      if (!mounted) return;
      setState(() {
        _comments = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.plugin.supportsBookReviews) {
      return PluginCapabilityDegradedView(
        plugin: widget.plugin,
        capabilityLabel: '评论',
        compact: true,
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return BookSourceError(title: '未能打开评论', error: _error!, onRetry: _load);
    }
    if (_comments.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text('暂无书评'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            '书评（${_comments.length}）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final c in _comments.take(10))
          ListTile(
            dense: true,
            title: Text(c.author),
            subtitle: Text(
              c.content,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: c.likes > 0 ? Text('👍 ${c.likes}') : null,
          ),
      ],
    );
  }
}
