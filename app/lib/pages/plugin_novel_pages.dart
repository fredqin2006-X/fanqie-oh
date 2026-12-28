import 'dart:async';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/media_item.dart';
import '../models/search_discovery.dart';
import '../services/drama_feature_preferences.dart';
import '../services/library_store.dart';
import '../services/plugin_manager.dart';
import '../services/plugin_media_router.dart';
import '../services/reader_history.dart';
import '../services/reading_progress.dart';
import '../services/search_history_store.dart';
import '../services/shelf_store.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/book_source_error.dart';
import '../widgets/book_source_switcher.dart';
import '../widgets/detail/classic_detail_directory_section.dart';
import '../widgets/detail/classic_detail_read_bar.dart';
import '../widgets/detail/detail_description.dart';
import '../widgets/detail/detail_directory_sheet.dart';
import '../widgets/detail/detail_hero.dart';
import '../widgets/detail/detail_id_row.dart';
import '../widgets/detail/detail_reviews.dart';
import '../widgets/detail/detail_states.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/search/classic_search_discovery.dart';
import '../widgets/search/classic_search_result_row.dart';
import '../widgets/theme_backdrop.dart';
import 'ai_reading/settings/ai_book_settings_page.dart';
import 'legado_book_pages.dart';
import 'plugin_source_pages.dart';
import 'reader_page.dart';

/// Search page for an active WASM book source plugin, aligned with the
/// v1.0.207 classic SearchPage visual layout (40dp capsule search bar inside
/// AppBar, search history discovery, flat editorial result rows + grid toggle)
/// while preserving auto-focus, multi-source aggregated search entry, source
/// switching, and user-facing error retry.
class PluginNovelSearchPage extends StatefulWidget {
  const PluginNovelSearchPage({
    super.key,
    required this.plugin,
    this.initialQuery = '',
    this.searchLoader,
  });

  final InstalledPlugin plugin;
  final String initialQuery;
  final Future<List<PluginDiscoverItem>> Function(
    InstalledPlugin plugin,
    String query,
  )?
  searchLoader;

  @override
  State<PluginNovelSearchPage> createState() => _PluginNovelSearchPageState();
}

class _PluginNovelSearchPageState extends State<PluginNovelSearchPage> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialQuery,
  );
  List<PluginDiscoverItem> _results = const [];
  List<String> _history = const [];
  bool _historyLoading = true;
  bool _loading = false;
  bool _listView = true;
  Object? _error;
  String? _query;
  int _searchRevision = 0;

  void _onQueryChanged(String value) {
    if (_query == null || value.trim() == _query) return;
    setState(() {
      _searchRevision++;
      _query = null;
      _loading = false;
      _error = null;
      _results = const [];
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _doSearch();
      });
    }
  }

  Future<void> _loadHistory() async {
    try {
      final loaded = await SearchHistoryStore.instance.load();
      if (!mounted) return;
      setState(() {
        _history = loaded;
        _historyLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _historyLoading = false);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _searchText(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    _ctrl.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    await _doSearch();
  }

  Future<void> _doSearch() async {
    final query = _ctrl.text.trim();
    if (query.isEmpty || _loading) return;
    final revision = _searchRevision;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _query = query;
    });
    unawaited(() async {
      try {
        final next = await SearchHistoryStore.instance.add(query);
        if (mounted) setState(() => _history = next);
      } catch (_) {}
    }());
    try {
      final items = widget.searchLoader != null
          ? await widget.searchLoader!(widget.plugin, query)
          : await PluginManager.instance.search(widget.plugin, query);
      if (!mounted || _searchRevision != revision) return;
      setState(() {
        _results = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || _searchRevision != revision) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _clearHistory() async {
    try {
      await SearchHistoryStore.instance.clear();
      if (mounted) setState(() => _history = const []);
    } catch (_) {}
  }

  Future<void> _removeHistory(String q) async {
    try {
      final next = await SearchHistoryStore.instance.remove(q);
      if (mounted) setState(() => _history = next);
    } catch (_) {}
  }

  void _openAggregatedSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LegadoSearchPage(initialQuery: _ctrl.text.trim()),
      ),
    );
  }

  void _openDetail(PluginDiscoverItem item) {
    if (!allowsPluginMedia(item.category, item.tags)) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PluginNovelDetailPage(
          plugin: widget.plugin,
          bookId: item.bookId,
          initialTitle: item.title,
          initialItem: item,
        ),
      ),
    );
  }

  Widget _buildSearchField(HomePalette palette) => Container(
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
      onChanged: _onQueryChanged,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => _doSearch(),
      style: TextStyle(fontSize: 14, color: palette.ink),
      decoration: InputDecoration(
        isDense: true,
        hintText: '搜索书名或作者',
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
          builder: (context, value, _) {
            final hasText = value.text.trim().isNotEmpty;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (value.text.isNotEmpty)
                  IconButton(
                    tooltip: '清空',
                    onPressed: () {
                      _ctrl.clear();
                      _onQueryChanged('');
                    },
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 36,
                    ),
                    icon: Icon(LucideIcons.x, size: 16, color: palette.muted),
                  ),
                TextButton(
                  key: const Key('search-submit'),
                  onPressed: _loading || !hasText ? null : _doSearch,
                  style: TextButton.styleFrom(
                    foregroundColor: palette.accentText,
                    disabledForegroundColor: palette.muted.withValues(
                      alpha: 0.45,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(48, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '搜索',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    builder: (context, _, _) => _buildSearch(context),
  );

  Widget _buildSearch(BuildContext context) {
    final palette = HomePalette.of(context);
    final results = visiblePluginItems(_results);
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
        title: _buildSearchField(palette),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(homeGutter, 2, homeGutter, 6),
            child: Row(
              children: [
                HomePressable(
                  onTap: () => showBookSourceSwitcherSheet(context),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: palette.soft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.plugin.name,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.ink,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          LucideIcons.chevron_down,
                          size: 13,
                          color: palette.muted,
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                HomePressable(
                  key: const Key('plugin_search_aggregated_entry'),
                  onTap: _openAggregatedSearch,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.layers,
                          size: 14,
                          color: palette.accentText,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '多源聚合',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.accentText,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (results.isNotEmpty)
                  IconButton(
                    tooltip: _listView ? '切换网格' : '切换列表',
                    onPressed: () => setState(() => _listView = !_listView),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    icon: Icon(
                      _listView ? LucideIcons.layout_grid : LucideIcons.list,
                      size: 17,
                      color: palette.muted,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? BookSourceError(
                    title: '未能搜索「$_query」',
                    error: _error!,
                    onRetry: _doSearch,
                  )
                : _query == null
                ? (_history.isNotEmpty
                      ? ClassicSearchDiscoveryView(
                          hot: HotSearch.empty,
                          history: _history,
                          historyLoading: _historyLoading,
                          filter: _ctrl.text.trim().toLowerCase(),
                          onSearch: (q) => unawaited(_searchText(q)),
                          onClearHistory: () => unawaited(_clearHistory()),
                          onRemoveHistory: (q) => unawaited(_removeHistory(q)),
                        )
                      : Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(homeGutter),
                            child: Text(
                              '在「${widget.plugin.name}」中找书',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: palette.muted),
                            ),
                          ),
                        ))
                : results.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(homeGutter),
                      child: Text(
                        '未找到「$_query」\n试试更短的书名或作者名',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.muted),
                      ),
                    ),
                  )
                : _listView
                ? ListView.builder(
                    padding: const EdgeInsets.fromLTRB(
                      homeGutter,
                      0,
                      homeGutter,
                      24,
                    ),
                    itemCount: results.length,
                    itemBuilder: (_, i) {
                      final item = results[i];
                      final media = item.toMediaItem(source: widget.plugin.id);
                      return ClassicSearchResultRow(
                        key: ValueKey(('plugin-search-row', item.bookId)),
                        item: media,
                        onTap: () => _openDetail(item),
                      );
                    },
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final width = (constraints.maxWidth - homeGutter * 2)
                          .clamp(200.0, double.infinity);
                      return GridView.builder(
                        padding: const EdgeInsets.fromLTRB(
                          homeGutter,
                          8,
                          homeGutter,
                          24,
                        ),
                        gridDelegate: homeShelfDelegate(context, width),
                        itemCount: results.length,
                        itemBuilder: (_, i) {
                          final item = results[i];
                          final media = item.toMediaItem(
                            source: widget.plugin.id,
                          );
                          return HomeMediaCard(
                            key: ValueKey(('plugin-search-grid', item.bookId)),
                            item: media,
                            coverWidth: homeShelfCardWidth(context, width),
                            showLength: true,
                            titleSize: 15,
                            onTap: () => _openDetail(item),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Plugin detail page aligned with the v1.0.207 classic DetailPage layout:
/// flat Material AppBar with AI + capsule shelf pill, flat DetailHero masthead,
/// collapsible DetailDescription, ClassicDetailDirectorySection preview with
/// searchable directory sheet, flat DetailReviews preview + comments sheet,
/// DetailIdRow, and fixed bottom ClassicDetailReadBar — while preserving all
/// plugin-source metadata, capability degradation, and error retry flows.
class PluginNovelDetailPage extends StatefulWidget {
  const PluginNovelDetailPage({
    super.key,
    required this.plugin,
    required this.bookId,
    required this.initialTitle,
    this.initialItem,
    this.channelId = 'novel',
    this.detailLoader,
    this.chaptersLoader,
    this.commentsLoader,
    this.autoOpenReader = false,
  });

  final InstalledPlugin plugin;
  final String bookId;
  final String initialTitle;
  final bool autoOpenReader;
  final PluginDiscoverItem? initialItem;
  final String channelId;
  final Future<PluginBookDetail> Function(
    InstalledPlugin plugin,
    String bookId,
  )?
  detailLoader;
  final Future<List<PluginChapterItem>> Function(
    InstalledPlugin plugin,
    String bookId,
  )?
  chaptersLoader;
  final Future<List<PluginCommentItem>> Function(
    InstalledPlugin plugin,
    String bookId,
  )?
  commentsLoader;

  @override
  State<PluginNovelDetailPage> createState() => _PluginNovelDetailPageState();
}

class _PluginNovelDetailPageState extends State<PluginNovelDetailPage> {
  static const int _previewChapterCount = 3;

  PluginBookDetail? _detail;
  List<PluginChapterItem> _chapters = const [];
  List<PluginCommentItem> _comments = const [];
  bool _loading = true;
  bool _inShelf = false;
  bool _expandIntro = false;
  int? _resumeIndex;
  Map<String, dynamic>? _resumeHistory;
  Object? _error;

  String get _scopedBookId =>
      historyStorageKeyFor(widget.bookId, 'book', source: widget.plugin.id);

  String get _kind => pluginChannelToKind(widget.channelId);

  String get _pageTitle => switch (_kind) {
    'audio' => '听书详情',
    'video' => '短剧详情',
    'manju' => '漫剧详情',
    'manga' => '漫画详情',
    _ => '小说详情',
  };

  String get _chapterUnit => switch (_kind) {
    'video' || 'manju' => '集',
    'manga' => '话',
    _ => '章',
  };

  String get _coverUrl {
    final fromDetail = _detail?.coverUrl.trim() ?? '';
    if (fromDetail.isNotEmpty) return fromDetail;
    return widget.initialItem?.coverUrl.trim() ?? '';
  }

  List<Chapter> get _readerChapters => _chapters
      .map(
        (c) =>
            Chapter(itemId: c.chapterId, title: c.title, volumeName: c.volume),
      )
      .toList(growable: false);

  MediaItem _buildShelfItem() {
    final d = _detail;
    final init = widget.initialItem;
    return MediaItem(
      id: widget.bookId,
      title: (d != null && d.title.isNotEmpty) ? d.title : widget.initialTitle,
      cover: _coverUrl,
      author: (d != null && d.author.isNotEmpty)
          ? d.author
          : (init?.author ?? ''),
      badge: (d != null && d.category.isNotEmpty)
          ? d.category
          : (init?.category ?? widget.plugin.name),
      ep: (d != null && d.latestChapter.isNotEmpty)
          ? d.latestChapter
          : (init?.latestChapter ?? ''),
      kind: _kind,
      source: widget.plugin.id,
    );
  }

  int _creationStatusOf(String raw) {
    final s = raw.trim().toLowerCase();
    if (s == 'completed' || s == '完结' || s == '已完结') return 0;
    if (s == 'ongoing' || s == '连载' || s == '连载中') return 1;
    if (s == 'stopped' || s == '停更') return 4;
    return -1;
  }

  BookDetail _buildBookDetail({
    required String title,
    required String author,
    required String category,
    required String intro,
    required String rawStatus,
    required int wordCount,
    required String rawScore,
    required List<String> tags,
    required String latestChapter,
  }) {
    final trimmedScore = rawScore.trim();
    final numericScore = trimmedScore.endsWith('分')
        ? trimmedScore.substring(0, trimmedScore.length - 1).trim()
        : trimmedScore;
    final parsedScore = double.tryParse(numericScore);
    final score = (parsedScore != null && parsedScore > 0 && parsedScore <= 10)
        ? numericScore
        : '';
    final subInfo = score.isEmpty ? trimmedScore : '';
    final mergedTags = <String>[
      ...tags.where((t) => t.trim().isNotEmpty),
      if (!tags.contains(widget.plugin.name)) widget.plugin.name,
    ];
    return BookDetail(
      bookId: widget.bookId,
      title: title,
      author: BookAuthor(name: author),
      abstract: intro,
      cover: _coverUrl,
      category: category,
      creationStatus: _creationStatusOf(rawStatus),
      wordNumber: wordCount,
      serialCount: _chapters.length,
      score: score,
      subInfo: subInfo,
      tags: mergedTags,
      lastChapterTitle: latestChapter,
      source: widget.plugin.name,
    );
  }

  @override
  void initState() {
    super.initState();
    _inShelf = ShelfStore.instance.contains(
      _kind,
      widget.bookId,
      source: widget.plugin.id,
    );
    _load();
  }

  Future<void> _loadResume() async {
    if (_kind != 'book' || _chapters.isEmpty) return;
    try {
      final resume = await ReaderHistory(
        LibraryStore.instance,
      ).bookResume(_scopedBookId, _readerChapters);
      if (!mounted) return;
      setState(() {
        _resumeIndex = resume?.index;
        _resumeHistory = resume?.history;
      });
    } catch (_) {
      // Optional history must not block detail page rendering.
    }
  }

  Future<void> _loadComments() async {
    if (!widget.plugin.supportsBookReviews) return;
    // Skip live WASM comment fetch when test seams replace detail/chapters
    // without also providing a commentsLoader.
    if (widget.commentsLoader == null &&
        (widget.detailLoader != null || widget.chaptersLoader != null)) {
      return;
    }
    try {
      final list = widget.commentsLoader != null
          ? await widget.commentsLoader!(widget.plugin, widget.bookId)
          : await PluginManager.instance.bookComments(
              widget.plugin,
              widget.bookId,
              limit: 20,
            );
      if (!mounted) return;
      setState(() => _comments = list);
    } catch (_) {
      // Comments are optional preview content; the sheet has its own retry.
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = widget.detailLoader != null
          ? await widget.detailLoader!(widget.plugin, widget.bookId)
          : await PluginManager.instance.detail(widget.plugin, widget.bookId);
      final ch = widget.chaptersLoader != null
          ? await widget.chaptersLoader!(widget.plugin, widget.bookId)
          : (widget.plugin.supportsChapters
                ? await PluginManager.instance.chapters(
                    widget.plugin,
                    widget.bookId,
                  )
                : const <PluginChapterItem>[]);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _chapters = ch;
      });
      unawaited(_loadComments());
      if (widget.autoOpenReader && _kind == 'book') {
        // Keep the loading state until history resolves, so an explicit
        // directory selection never races an automatic replacement.
        await _loadResume();
        if (!mounted) return;
        final index = _resumeIndex;
        if (index != null &&
            widget.plugin.supportsContent &&
            ModalRoute.isCurrentOf(context) == true) {
          unawaited(_openInMainReader(index, replace: true));
          return;
        }
      } else {
        unawaited(_loadResume());
      }
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _toggleShelf() async {
    final added = await ShelfStore.instance.toggle(_buildShelfItem());
    if (!mounted) return;
    setState(() => _inShelf = added);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(added ? '已加入书架' : '已移出书架')));
  }

  Future<void> _openInMainReader(int index, {bool replace = false}) async {
    if (!widget.plugin.supportsContent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('「${widget.plugin.name}」不提供正文，请切换书源后再找这本书')),
      );
      return;
    }
    final route = MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: _scopedBookId,
        title: _detail?.title ?? widget.initialTitle,
        cover: _coverUrl,
        chapters: _readerChapters,
        startIndex: index,
        localOnly: true,
        canRefreshChapter: true,
        shelfItem: _buildShelfItem(),
        chapterLoader: (chapter) async {
          final res = await PluginManager.instance.content(
            widget.plugin,
            widget.bookId,
            chapter.itemId,
          );
          return res.paragraphs.join('\n');
        },
      ),
    );
    if (replace) {
      await Navigator.of(context).pushReplacement(route);
      return;
    }
    await Navigator.of(context).push(route);
    if (mounted) unawaited(_loadResume());
  }

  Future<void> _openDirectory() async {
    final chapters = _readerChapters;
    if (chapters.isEmpty) return;
    final picked = await showDetailDirectory(
      context,
      chapters: chapters,
      chapterUnit: _chapterUnit,
      currentIndex: _resumeIndex,
    );
    if (picked == null || !mounted) return;
    final idx = chapters.indexWhere((c) => c.itemId == picked.itemId);
    if (idx >= 0) {
      unawaited(_openChapterAt(idx));
    }
  }

  Future<void> _openChapterAt(int index) async {
    if (_kind == 'book') {
      await _openInMainReader(index);
      return;
    }
    final d = _detail;
    final init = widget.initialItem;
    await openPluginMediaCard(
      context,
      plugin: widget.plugin,
      item:
          init ??
          PluginDiscoverItem(
            bookId: widget.bookId,
            title: (d != null && d.title.isNotEmpty)
                ? d.title
                : widget.initialTitle,
            author: d?.author ?? '',
            category: d?.category ?? '',
            intro: d?.intro ?? '',
            latestChapter: d?.latestChapter ?? '',
            status: d?.status ?? '',
            tags: d?.tags ?? const [],
            coverUrl: _coverUrl,
            hot: d?.score ?? '',
            wordCount: d?.wordCount ?? 0,
          ),
      channelId: widget.channelId,
    );
  }

  void _openCommentsSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          child: PluginBookCommentsSection(
            plugin: widget.plugin,
            bookId: widget.bookId,
          ),
        ),
      ),
    );
  }

  List<Chapter> _previewChapters(List<Chapter> chapters) {
    if (chapters.isEmpty) return const [];
    final resume = _resumeIndex;
    if (resume == null) {
      return chapters.take(_previewChapterCount).toList(growable: false);
    }
    final last = chapters.length - 1;
    final start = (resume.clamp(0, last) - 1).clamp(
      0,
      (chapters.length - _previewChapterCount).clamp(0, last),
    );
    final end = (start + _previewChapterCount).clamp(0, chapters.length);
    return chapters.sublist(start, end);
  }

  int? _previewCurrentIndex(List<Chapter> preview, List<Chapter> all) {
    final current = _resumeIndex;
    if (current == null || all.isEmpty) return null;
    final id = all[current.clamp(0, all.length - 1)].itemId;
    final index = preview.indexWhere((c) => c.itemId == id);
    return index < 0 ? null : index;
  }

  String get _primaryActionLabel {
    if (_kind == 'book' &&
        _resumeIndex != null &&
        _resumeIndex! >= 0 &&
        _resumeIndex! < _chapters.length) {
      return '继续阅读 · 第${_resumeIndex! + 1}章';
    }
    return switch (_kind) {
      'audio' => '立即听书',
      'video' || 'manju' => '立即观看',
      'manga' => '开始看漫',
      _ => '开始阅读',
    };
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final d = _detail;
    final init = widget.initialItem;
    final title = (d != null && d.title.isNotEmpty)
        ? d.title
        : widget.initialTitle;
    final author = (d != null && d.author.isNotEmpty)
        ? d.author
        : (init?.author ?? '');
    final category = (d != null && d.category.isNotEmpty)
        ? d.category
        : (init?.category ?? '');
    final intro = (d != null && d.intro.isNotEmpty)
        ? d.intro
        : (init?.intro ?? '');
    final rawStatus = (d != null && d.status.isNotEmpty)
        ? d.status
        : (init?.status ?? '');
    final wordCount = d?.wordCount ?? init?.wordCount ?? 0;
    final score = (d != null && d.score.isNotEmpty)
        ? d.score
        : (init?.hot ?? '');
    final tags = (d != null && d.tags.isNotEmpty)
        ? d.tags
        : (init?.tags ?? const <String>[]);
    final latestChapter = (d != null && d.latestChapter.isNotEmpty)
        ? d.latestChapter
        : (init?.latestChapter ?? '');
    final media = _buildShelfItem();
    final bookDetail = _buildBookDetail(
      title: title,
      author: author,
      category: category,
      intro: intro,
      rawStatus: rawStatus,
      wordCount: wordCount,
      rawScore: score,
      tags: tags,
      latestChapter: latestChapter,
    );
    final chapters = _readerChapters;
    final preview = _previewChapters(chapters);
    final statusText = bookDetail.statusLabel;
    final directoryStatus = chapters.isEmpty
        ? ''
        : '${statusText.isEmpty ? '' : '$statusText '}共${chapters.length}$_chapterUnit';
    final commentPage = BookCommentPage(
      totalCount: _comments.length,
      comments: _comments
          .map(
            (c) => BookComment(
              id: c.commentId,
              text: c.content,
              diggCount: c.likes,
              userName: c.author,
              dateSuffixText: c.createdAt,
            ),
          )
          .toList(growable: false),
    );

    return Scaffold(
      key: const Key('detail_classic_page'),
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        toolbarHeight: 52,
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Center(
            child: IconButton(
              key: const Key('detail_classic_back'),
              tooltip: '返回',
              onPressed: () => Navigator.maybePop(context),
              style: IconButton.styleFrom(
                foregroundColor: palette.ink,
                fixedSize: const Size(36, 36),
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
              ),
              icon: const Icon(LucideIcons.chevron_left, size: 20),
            ),
          ),
        ),
        titleSpacing: 0,
        title: Text(
          _pageTitle,
          key: const Key('detail_page_title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.ink,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          if (_kind == 'book' && chapters.isNotEmpty)
            IconButton(
              key: const Key('detail_action_export'),
              tooltip: '导出书籍',
              onPressed: () => unawaited(
                showBookExportFlow(
                  context,
                  item: media,
                  authorOverride: author,
                  coverOverride: media.cover,
                  initialChapters: chapters,
                ),
              ),
              icon: const Icon(LucideIcons.hard_drive_download, size: 20),
            ),
          if (_kind == 'book' && chapters.isNotEmpty)
            IconButton(
              key: const Key('detail_action_ai'),
              tooltip: '本书 AI 阅读优化',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => AiBookSettingsPage(
                    bookId: _scopedBookId,
                    title: title,
                    chapters: chapters,
                  ),
                ),
              ),
              icon: const Icon(LucideIcons.sparkles, size: 20),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: ShelfStore.instance.listenable,
                builder: (context, _, _) {
                  final liveInShelf =
                      _inShelf ||
                      ShelfStore.instance.contains(
                        _kind,
                        widget.bookId,
                        source: widget.plugin.id,
                      );
                  return DetailShelfPill(
                    inShelf: liveInShelf,
                    enabled: !_loading,
                    onTap: _toggleShelf,
                  );
                },
              ),
            ),
          ),
        ],
      ),
      body: ThemeBackdrop(
        child: ThemeContainerSurface(
          slot: 'detail',
          surfaceColor: palette.canvas,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _detail == null && init == null
              ? BookSourceError(
                  title: '未能打开作品详情',
                  error: _error!,
                  onRetry: _load,
                )
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: DefaultTextStyle.merge(
                      style: const TextStyle(letterSpacing: 0),
                      child: RefreshIndicator(
                        onRefresh: _load,
                        color: palette.eink
                            ? palette.ink
                            : HomePalette.accentOf(context),
                        backgroundColor: palette.surface,
                        child: CustomScrollView(
                          key: const Key('detail_scroll'),
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          slivers: [
                            SliverToBoxAdapter(
                              child: DetailHero(
                                item: media,
                                detail: bookDetail,
                                lastChapterTitle: latestChapter,
                                tagsBelowCover:
                                    MediaQuery.sizeOf(context).width < 600,
                              ),
                            ),
                            if (_error != null)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    homeGutter,
                                    12,
                                    homeGutter,
                                    0,
                                  ),
                                  child: BookSourceError(
                                    title: '未能加载完整详情和目录',
                                    error: _error!,
                                    onRetry: _load,
                                  ),
                                ),
                              ),
                            SliverToBoxAdapter(
                              child: DetailDescription(
                                text: intro,
                                expanded: _expandIntro,
                                onExpandedChanged: (v) =>
                                    setState(() => _expandIntro = v),
                              ),
                            ),
                            if (_error == null)
                              SliverToBoxAdapter(
                                child: ClassicDetailDirectorySection(
                                  statusLabel: directoryStatus,
                                  catalogueComplete: true,
                                  preview: preview,
                                  currentIndex: _previewCurrentIndex(
                                    preview,
                                    chapters,
                                  ),
                                  resumeIndex: _resumeIndex,
                                  chapterCount: chapters.length,
                                  kind: _kind,
                                  progressPercent:
                                      _resumeIndex != null &&
                                          chapters.isNotEmpty
                                      ? computeReadingProgress(
                                          kind: _kind,
                                          history: _resumeHistory,
                                          episodeOverride: _resumeIndex,
                                          totalUnits: chapters.length,
                                        ).percent
                                      : null,
                                  emptyMessage: widget.plugin.supportsChapters
                                      ? '暂无章节目录'
                                      : '当前书源不提供章节目录',
                                  onOpenAll: () => unawaited(_openDirectory()),
                                  onRetry: () => unawaited(_load()),
                                  onOpenChapter: (chapter) {
                                    final idx = chapters.indexWhere(
                                      (c) => c.itemId == chapter.itemId,
                                    );
                                    if (idx >= 0) {
                                      unawaited(_openChapterAt(idx));
                                    }
                                  },
                                ),
                              ),
                            SliverToBoxAdapter(
                              child: commentPage.comments.isNotEmpty
                                  ? DetailReviews(
                                      page: commentPage,
                                      detail: bookDetail,
                                      bookId: widget.bookId,
                                      onOpenAll: _openCommentsSheet,
                                    )
                                  : Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        homeGutter,
                                        homeSectionGap,
                                        homeGutter,
                                        0,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '书评',
                                              style: TextStyle(
                                                fontSize: 15,
                                                height: 1.5,
                                                fontWeight: FontWeight.w700,
                                                color: palette.ink,
                                              ),
                                            ),
                                          ),
                                          HomePressable(
                                            key: const Key(
                                              'detail_reviews_more',
                                            ),
                                            semanticLabel: '查看书评',
                                            onTap: _openCommentsSheet,
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 6,
                                                  ),
                                              child: Text(
                                                widget
                                                        .plugin
                                                        .supportsBookReviews
                                                    ? '查看评论 ›'
                                                    : '书源评论说明 ›',
                                                style: TextStyle(
                                                  color: palette.muted,
                                                  fontSize: 12,
                                                  height: 1.5,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: homeGutter,
                                ),
                                child: DetailIdRow(id: widget.bookId),
                              ),
                            ),
                            const SliverToBoxAdapter(
                              child: SizedBox(height: 24),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ),
      bottomNavigationBar: ClassicDetailReadBar(
        label: _primaryActionLabel,
        opening: false,
        enabled: !_loading && chapters.isNotEmpty,
        actionsEnabled: false,
        onRead: () => unawaited(_openChapterAt(_resumeIndex ?? 0)),
      ),
    );
  }
}
