import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../services/legado_book_service.dart';
import '../services/legado_reader_bridge.dart';
import '../services/legado_source_store.dart';
import '../services/legado_webview_client.dart';
import '../services/aggregated_novel_search.dart';
import '../services/drama_feature_preferences.dart';
import '../services/plugin_media_router.dart';
import '../services/shelf_store.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/book_source_switcher.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_shelf.dart';
import 'legado_source_manager_page.dart';
import 'plugin_novel_pages.dart';
import 'shuqi_detail_page.dart';

/// Home body displayed when a Legado JSON book source is selected as the active
/// first-class book source. Shows explore channels (`exploreUrl`), quick search,
/// and explicit degradation when explore is unsupported or the source fails.
class LegadoSourceHomeBody extends StatefulWidget {
  const LegadoSourceHomeBody({super.key, required this.source});

  final LegadoBookSource source;

  @override
  State<LegadoSourceHomeBody> createState() => _LegadoSourceHomeBodyState();
}

class _LegadoSourceHomeBodyState extends State<LegadoSourceHomeBody> {
  List<LegadoExploreChannel> _channels = const [];
  int _selectedChannel = 0;
  List<LegadoBookItem> _books = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initExplore();
  }

  @override
  void didUpdateWidget(covariant LegadoSourceHomeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.bookSourceUrl != widget.source.bookSourceUrl) {
      _channels = const [];
      _selectedChannel = 0;
      _books = const [];
      _error = null;
      _initExplore();
    }
  }

  Future<void> _initExplore() async {
    if (!widget.source.supportsExplore) {
      setState(() {
        _channels = const [];
        _books = const [];
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ch = await LegadoBookService.instance.parseExploreChannels(
        widget.source,
      );
      if (!mounted) return;
      _channels = ch;
      if (ch.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      await _loadChannel(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadChannel(int index) async {
    if (index < 0 || index >= _channels.length) return;
    setState(() {
      _selectedChannel = index;
      _loading = true;
      _error = null;
    });
    try {
      final list = await LegadoBookService.instance.explore(
        widget.source,
        _channels[index].url,
      );
      if (!mounted) return;
      setState(() {
        _books = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final src = widget.source;
    final check = LegadoSourceStore.instance.checkResultOf(src.bookSourceUrl);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: cs.secondaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.code, size: 18, color: cs.secondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Legado 书源：${src.bookSourceName}'
                        '${src.bookSourceGroup.isEmpty ? '' : ' · ${src.bookSourceGroup}'}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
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
                      avatar: const Icon(Icons.search, size: 16),
                      label: Text(src.supportsSearch ? '搜索本书源' : '搜索(未支持)'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                LegadoSearchPage(initialSource: src),
                          ),
                        );
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.manage_search, size: 16),
                      label: const Text('聚合搜索'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSearchPage(),
                          ),
                        );
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.public, size: 16),
                      label: const Text('WebView 验证'),
                      onPressed: () async {
                        try {
                          await LegadoWebViewClient.fetch(
                            source: src,
                            url: src.bookSourceUrl,
                            title: '${src.bookSourceName} · 网页验证',
                            interactive: true,
                          );
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '「${src.bookSourceName}」WebView 验证与独立 Cookie 已同步',
                              ),
                            ),
                          );
                          if (src.supportsExplore) _initExplore();
                        } catch (e) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(
                            context,
                          ).showSnackBar(SnackBar(content: Text('$e')));
                        }
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.tune, size: 16),
                      label: const Text('书源管理'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => const LegadoSourceManagerPage(),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (check != null && !check.ok)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '该书源最近校验失效（${check.stage}）：${check.message}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_channels.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _channels.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) => ChoiceChip(
                label: Text(_channels[i].title),
                selected: _selectedChannel == i,
                onSelected: (_) => _loadChannel(i),
              ),
            ),
          ),
        Expanded(child: _buildBody(context, src)),
      ],
    );
  }

  Widget _buildBody(BuildContext context, LegadoBookSource src) {
    final cs = Theme.of(context).colorScheme;
    if (!src.supportsExplore ||
        (_channels.isEmpty && !_loading && _error == null)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.explore_off_outlined,
                size: 46,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                '当前 Legado 书源未配置「发现」频道',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                '「${src.bookSourceName}」仅声明了${src.supportsSearch ? '搜索/目录/正文' : '部分'}规则，已明确降级。可直接使用关键词搜索或切换其他书源。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (src.supportsSearch)
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                LegadoSearchPage(initialSource: src),
                          ),
                        );
                      },
                      icon: const Icon(Icons.search),
                      label: const Text('搜索本书源'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        LegadoSourceStore.instance.setActiveSource(null),
                    icon: const Icon(Icons.restore),
                    label: const Text('切回默认书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_loading && _books.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _books.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off, size: 44, color: Colors.red.shade400),
              const SizedBox(height: 10),
              Text(
                '书源「${src.bookSourceName}」加载失败（已降级）',
                style: Theme.of(context).textTheme.titleSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                _error!,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.tonal(
                    onPressed: () => _loadChannel(_selectedChannel),
                    child: const Text('重试'),
                  ),
                  OutlinedButton(
                    onPressed: () =>
                        LegadoSourceStore.instance.setActiveSource(null),
                    child: const Text('切回默认书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadChannel(_selectedChannel),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        itemCount: _books.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (ctx, i) {
          final b = _books[i];
          return Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              title: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (b.author.isNotEmpty) b.author,
                  if (b.kind.isNotEmpty) b.kind,
                  if (b.lastChapter.isNotEmpty) b.lastChapter,
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  ctx,
                  MaterialPageRoute<void>(
                    builder: (_) => LegadoBookDetailPage(source: src, book: b),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Search page for a specific Legado book source or aggregated search across
/// all enabled Legado sources, displaying explicit degradation notices for any
/// failing/invalid sources.
class LegadoSearchPage extends StatefulWidget {
  const LegadoSearchPage({
    super.key,
    this.initialSource,
    this.initialQuery = '',
    this.searchService,
  });

  final LegadoBookSource? initialSource;
  final String initialQuery;
  final AggregatedNovelSearchService? searchService;

  @override
  State<LegadoSearchPage> createState() => _LegadoSearchPageState();
}

class _LegadoSearchPageState extends State<LegadoSearchPage> {
  late final _ctrl = TextEditingController(text: widget.initialQuery);
  List<AggregatedNovelSearchEntry> _results = const [];
  final List<String> _degradedSources = [];
  AggregatedNovelSearchCancellation? _cancellation;
  int _searchGeneration = 0;
  String _searchedQuery = '';
  bool _exactOnly = false;
  bool _searching = false;
  bool _hasSearched = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _doSearch());
    }
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    // Results belong to the committed query, never to the text currently in
    // the field. Invalidate the generation before a provider can complete.
    _cancellation?.cancel();
    _cancellation = null;
    ++_searchGeneration;
    setState(() {
      _searching = false;
      _hasSearched = false;
      _searchedQuery = '';
      _results = const [];
      _degradedSources.clear();
    });
  }

  Future<void> _doSearch() async {
    final kw = _ctrl.text.trim();
    if (kw.isEmpty) return;
    _cancellation?.cancel();
    final cancellation = AggregatedNovelSearchCancellation();
    _cancellation = cancellation;
    final generation = ++_searchGeneration;

    setState(() {
      _searching = true;
      _hasSearched = true;
      _searchedQuery = kw;
      _results = const [];
      _degradedSources.clear();
    });

    try {
      final AggregatedNovelSearchResponse response;
      if (widget.initialSource case final source?) {
        if (!source.supportsSearch) {
          throw StateError('未配置搜索规则');
        }
        final books = await LegadoBookService.instance
            .search(source, kw)
            .timeout(const Duration(seconds: 15));
        response = AggregatedNovelSearchResponse(
          entries: [
            for (final book in books)
              AggregatedNovelSearchEntry.fromLegado(source: source, book: book),
          ],
          failures: const [],
        );
      } else {
        response =
            await (widget.searchService ?? AggregatedNovelSearchService())
                .search(kw, cancellation: cancellation);
      }

      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _results = _sortNovelSearchEntries(response.entries, kw);
        _degradedSources.addAll(response.failures.map((failure) => '$failure'));
        _searching = false;
      });
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _degradedSources.add(
          '${widget.initialSource?.bookSourceName ?? '搜索'}：$error',
        );
        _searching = false;
      });
    }
  }

  void _cancelSearch() {
    if (!_searching) return;
    _cancellation?.cancel();
    ++_searchGeneration;
    setState(() {
      _searching = false;
      _degradedSources.add('已取消当前搜索；已完成的来源结果不会覆盖后续搜索。');
    });
  }

  void _openResult(BuildContext context, AggregatedNovelSearchEntry entry) {
    switch (entry.kind) {
      case AggregatedNovelSourceKind.officialPlugin:
      case AggregatedNovelSourceKind.thirdPartyPlugin:
        final plugin = entry.plugin!;
        final book = entry.pluginBook!;
        if (!allowsPluginMedia(book.category, book.tags)) return;
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => PluginNovelDetailPage(
              plugin: plugin,
              bookId: book.bookId,
              initialTitle: book.title,
              initialItem: book,
            ),
          ),
        );
        break;
      case AggregatedNovelSourceKind.shuqi:
        final item = entry.mediaItem!;
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => ShuqiDetailPage(
              bookId: item.id,
              initialTitle: item.title,
              initialCover: item.cover,
            ),
          ),
        );
        break;
      case AggregatedNovelSourceKind.legado:
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => LegadoBookDetailPage(
              source: entry.legadoSource!,
              book: entry.legadoBook!,
            ),
          ),
        );
        break;
    }
  }

  MediaItem _shelfItemFor(AggregatedNovelSearchEntry entry) =>
      switch (entry.kind) {
        AggregatedNovelSourceKind.officialPlugin ||
        AggregatedNovelSourceKind.thirdPartyPlugin =>
          entry.pluginBook!.toMediaItem(
            kind: pluginChannelToKind('novel'),
            source: entry.plugin!.id,
          ),
        AggregatedNovelSourceKind.shuqi => entry.mediaItem!,
        AggregatedNovelSourceKind.legado => LegadoReaderBridge.toShelfMediaItem(
          entry.legadoSource!,
          entry.legadoBook!,
        ),
      };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    builder: (context, _, _) => _buildResults(context),
  );

  Widget _buildResults(BuildContext context) {
    final palette = HomePalette.of(context);
    // 分组前过滤，避免同名候选仍可从来源选择菜单打开。
    final visibleResults = _results
        .where((entry) {
          final book = entry.pluginBook;
          if (book != null && !allowsPluginMedia(book.category, book.tags)) {
            return false;
          }
          return !_exactOnly || entry.exactMatchField(_searchedQuery) != null;
        })
        .toList(growable: false);
    final candidateGroups = groupNovelSearchCandidates(visibleResults);

    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        toolbarHeight: 56,
        leadingWidth: 48,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.maybePop(context),
          icon: Icon(LucideIcons.chevron_left, size: 22, color: palette.ink),
        ),
        titleSpacing: 0,
        title: Container(
          constraints: const BoxConstraints(minHeight: 40),
          margin: const EdgeInsets.only(right: homeGutter),
          decoration: BoxDecoration(
            color: palette.searchBar,
            borderRadius: BorderRadius.circular(20),
          ),
          child: TextField(
            key: const Key('search-input'),
            controller: _ctrl,
            autofocus: widget.initialQuery.trim().isEmpty,
            textInputAction: TextInputAction.search,
            onChanged: (_) => _onQueryChanged(),
            onSubmitted: (_) => _doSearch(),
            style: TextStyle(fontSize: 14, color: palette.ink),
            decoration: InputDecoration(
              isDense: true,
              hintText: widget.initialSource != null
                  ? '在「${widget.initialSource!.bookSourceName}」中搜索'
                  : '多源聚合搜索：书名或作者',
              hintStyle: TextStyle(fontSize: 13.5, color: palette.muted),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              suffixIconConstraints: const BoxConstraints(minWidth: 48),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _ctrl,
                builder: (context, value, _) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (value.text.isNotEmpty)
                      IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _ctrl.clear();
                          _onQueryChanged();
                        },
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 36,
                          height: 36,
                        ),
                        icon: Icon(
                          LucideIcons.x,
                          size: 16,
                          color: palette.muted,
                        ),
                      ),
                    TextButton(
                      onPressed: _searching ? _cancelSearch : _doSearch,
                      style: TextButton.styleFrom(
                        foregroundColor: palette.accentText,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: const Size(48, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        _searching ? '取消' : '搜索',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      body: Column(
        children: [
          SwitchListTile.adaptive(
            key: const Key('novel-search-exact-only-mode'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            dense: true,
            title: const Text('精确模式：仅标题或作者完全匹配'),
            subtitle: const Text('只显示书名或作者与搜索词完全一致的结果'),
            value: _exactOnly,
            onChanged: (enabled) => setState(() => _exactOnly = enabled),
          ),
          if (_searching) const LinearProgressIndicator(),
          if (_degradedSources.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade700),
              ),
              child: Text(
                '部分书源失效或不可达（已跳过降级）：\n${_degradedSources.join('\n')}',
                style: const TextStyle(fontSize: 12),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Expanded(
            child: candidateGroups.isEmpty
                ? Center(
                    child: Text(
                      !_hasSearched
                          ? (_ctrl.text.trim().isEmpty
                                ? '输入关键词开始搜索多个小说书源'
                                : '搜索词已变化，请重新搜索')
                          : (_searching
                                ? '正在搜索多个书源…'
                                : (_exactOnly
                                      ? '没有标题或作者与搜索词完全一致的结果'
                                      : '未搜索到匹配书籍')),
                    ),
                  )
                : ValueListenableBuilder<int>(
                    valueListenable: ShelfStore.instance.listenable,
                    builder: (context, _, _) => ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: candidateGroups.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final group = candidateGroups[i];
                        return Card(
                          margin: EdgeInsets.zero,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  16,
                                  8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      group.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleMedium,
                                    ),
                                    if (group.author.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        group.author,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              for (final entry in group.candidates)
                                _NovelSearchCandidateRow(
                                  entry: entry,
                                  exactField: entry.exactMatchField(
                                    _searchedQuery,
                                  ),
                                  inShelf: ShelfStore.instance.containsItem(
                                    _shelfItemFor(entry),
                                  ),
                                  onTap: () => _openResult(ctx, entry),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _NovelSearchCandidateRow extends StatelessWidget {
  const _NovelSearchCandidateRow({
    required this.entry,
    required this.exactField,
    required this.inShelf,
    required this.onTap,
  });

  final AggregatedNovelSearchEntry entry;
  final AggregatedNovelExactMatchField? exactField;
  final bool inShelf;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _NovelSearchSourceBadge(
                  text: entry.sourceLabel,
                  maxWidth: (constraints.maxWidth - 32) * 0.66,
                ),
                if (exactField case final field?)
                  _NovelSearchExactBadge(field: field),
                if (inShelf) const _NovelSearchShelfBadge(),
              ],
            ),
            const SizedBox(height: 4),
            if (entry.category.isNotEmpty || entry.latestChapter.isNotEmpty)
              Text(
                [
                  if (entry.category.isNotEmpty) entry.category,
                  if (entry.latestChapter.isNotEmpty) entry.latestChapter,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            Text(
              '来源 ID：${entry.sourceId}  ·  条目 ID：${entry.candidateId}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    ),
  );
}

List<AggregatedNovelSearchEntry> _sortNovelSearchEntries(
  List<AggregatedNovelSearchEntry> entries,
  String query,
) {
  final indexed = <(int, AggregatedNovelSearchEntry)>[
    for (var i = 0; i < entries.length; i++) (i, entries[i]),
  ];
  indexed.sort((a, b) {
    final matchRank = a.$2
        .exactMatchRank(query)
        .compareTo(b.$2.exactMatchRank(query));
    if (matchRank != 0) return matchRank;
    return a.$1.compareTo(b.$1);
  });
  return List.unmodifiable(indexed.map((entry) => entry.$2));
}

class _NovelSearchSourceBadge extends StatelessWidget {
  const _NovelSearchSourceBadge({required this.text, required this.maxWidth});

  final String text;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: DecoratedBox(
      key: ValueKey('novel-search-source-${text.hashCode}'),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );
}

class _NovelSearchExactBadge extends StatelessWidget {
  const _NovelSearchExactBadge({required this.field});

  final AggregatedNovelExactMatchField field;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('novel-search-exact-badge'),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.primaryContainer,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text(field.label, style: const TextStyle(fontSize: 10)),
    ),
  );
}

class _NovelSearchShelfBadge extends StatelessWidget {
  const _NovelSearchShelfBadge();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const ValueKey('novel-search-in-shelf-badge'),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.tertiaryContainer,
      borderRadius: BorderRadius.circular(5),
    ),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Text('已在书架', style: TextStyle(fontSize: 10)),
    ),
  );
}

/// Book detail & paginated TOC page for a Legado book, wired directly into
/// main `ReaderPage`, `ShelfStore`, `LibraryStore` history, and chapter cache.
class LegadoBookDetailPage extends StatefulWidget {
  const LegadoBookDetailPage({
    super.key,
    required this.source,
    required this.book,
    this.autoOpenReader = false,
    this.service,
  });

  final LegadoBookSource source;
  final LegadoBookItem book;
  final bool autoOpenReader;
  final LegadoBookService? service;

  @override
  State<LegadoBookDetailPage> createState() => _LegadoBookDetailPageState();
}

class _LegadoBookDetailPageState extends State<LegadoBookDetailPage> {
  late LegadoBookItem _book;
  List<LegadoChapterItem> _chapters = const [];
  bool _loading = true;
  bool _inShelf = false;
  bool _openingExport = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _book = widget.book;
    _inShelf = LegadoReaderBridge.isInShelf(widget.source, _book);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = widget.service ?? LegadoBookService.instance;
      final info = await service.bookInfo(widget.source, _book);
      final ch = await service.toc(widget.source, info);
      if (!mounted) return;
      if (widget.autoOpenReader && ch.isNotEmpty) {
        await LegadoReaderBridge.openInMainReader(
          context,
          source: widget.source,
          book: info,
          chapters: ch,
          resume: true,
        );
      } else {
        await LegadoReaderBridge.rememberBook(widget.source, info);
      }
      if (!mounted) return;
      setState(() {
        _book = info;
        _chapters = ch;
        _inShelf = LegadoReaderBridge.isInShelf(widget.source, info);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _toggleShelf() async {
    final added = await LegadoReaderBridge.toggleShelf(widget.source, _book);
    if (!mounted) return;
    setState(() => _inShelf = added);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(added ? '已加入书架（支持离线重开）' : '已移出书架')));
  }

  Future<void> _openChapter(int index) async {
    await LegadoReaderBridge.openInMainReader(
      context,
      source: widget.source,
      book: _book,
      chapters: _chapters,
      startIndex: index,
    );
    if (mounted) {
      setState(() {
        _inShelf = LegadoReaderBridge.isInShelf(widget.source, _book);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_book.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _chapters.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('加载详情与目录失败：$_error', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _load,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _book.name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          '书源：${widget.source.bookSourceName}',
                          if (_book.author.isNotEmpty) '作者：${_book.author}',
                          if (_book.kind.isNotEmpty) _book.kind,
                          '共 ${_chapters.length} 章',
                        ].join(' · '),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (_book.intro.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          _book.intro,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: [
                          if (_chapters.isNotEmpty)
                            FilledButton.icon(
                              onPressed: () => _openChapter(0),
                              icon: const Icon(Icons.menu_book),
                              label: const Text('开始阅读'),
                            ),
                          OutlinedButton.icon(
                            onPressed: _toggleShelf,
                            icon: Icon(
                              _inShelf ? Icons.bookmark : Icons.bookmark_border,
                            ),
                            label: Text(_inShelf ? '已在书架' : '加入书架'),
                          ),
                          if (_chapters.isNotEmpty)
                            OutlinedButton.icon(
                              key: const Key('detail_action_export'),
                              onPressed: _openingExport
                                  ? null
                                  : () async {
                                      setState(() => _openingExport = true);
                                      try {
                                        await LegadoReaderBridge.rememberBook(
                                          widget.source,
                                          _book,
                                        );
                                        if (!context.mounted) return;
                                        await showBookExportFlow(
                                          context,
                                          item:
                                              LegadoReaderBridge.toShelfMediaItem(
                                                widget.source,
                                                _book,
                                              ),
                                          authorOverride: _book.author,
                                          coverOverride: _book.coverUrl,
                                          initialChapters: [
                                            for (final ch in _chapters)
                                              Chapter(
                                                itemId: ch.chapterId,
                                                title: ch.title,
                                                volumeName: '',
                                              ),
                                          ],
                                        );
                                      } finally {
                                        if (mounted) {
                                          setState(
                                            () => _openingExport = false,
                                          );
                                        }
                                      }
                                    },
                              icon: const Icon(
                                LucideIcons.hard_drive_download,
                                size: 16,
                              ),
                              label: const Text('导出'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _chapters.length,
                    itemBuilder: (_, i) {
                      final ch = _chapters[i];
                      return ListTile(
                        dense: true,
                        title: Text(
                          ch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _openChapter(i),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
