import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../widgets/app_popup_menu.dart';
import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../services/api_client.dart';
import '../services/app_style_tokens.dart';
import '../services/app_theme_style.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download.dart';
import '../services/chapter_text_formatter.dart';
import '../services/library_store.dart';
import '../services/reader_chapter_order.dart';
import '../services/reader_history.dart';
import '../services/reading_progress.dart';
import '../services/shelf_store.dart';
import '../services/shelf_toggle.dart';
import '../services/shuqi_reader_source.dart';
import '../services/user_facing_error.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/app_ui/content_anchor.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/copyable_text.dart';
import '../widgets/detail/classic_detail_read_bar.dart';
import '../widgets/detail/detail_archive.dart';
import '../widgets/detail/detail_description.dart';
import '../widgets/detail/detail_directory_sheet.dart';
import '../widgets/detail/detail_download_confirm_dialog.dart';
import '../widgets/detail/detail_id_row.dart';
import '../widgets/detail/detail_states.dart';
import '../widgets/detail/detail_style.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/theme_backdrop.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'ai_reading/settings/ai_book_settings_page.dart';
import 'cached_library_page.dart';
import 'detail_page.dart' show openBookDetail;
import 'reader_page.dart';
import 'search_shuqi.dart';

part 'detail/shuqi_detail_classic.dart';
part 'detail/shuqi_detail_actions.dart';

/// 书旗书籍详情 + 目录。
///
/// 档案主题沿用上游 `DetailPage`（revision ebcd7f1）：磨砂头栏、档案分区、
/// 行内目录和底部玻璃操作坞；经典主题走 `detail/shuqi_detail_classic.dart`
/// 的旧版式（Material AppBar、封面头部、简介与目录行），两者共用同一个
/// `_ShuqiDetailPageState` 和同一批 loader。书旗只读取上游内容，支持加入本机
/// 书架、阅读进度和离线下载。阅读器以 `localOnly: true`
/// 打开，使用书旗正文加载器，并以 `shuqi:` 作用域复用磁盘章节缓存；
/// 本机历史使用相同作用域，阅读时长仍不计入统计。
///
/// 书旗 bookId 与番茄同为纯数字，所以在阅读器里加 `shuqi:` 前缀，避免两套 id
/// 在同一条进度/缓存键上相撞。
class ShuqiDetailPage extends StatefulWidget {
  final String bookId;

  /// 搜索结果带过来的标题/封面，只用于首屏占位，加载完成后以详情为准。
  final String initialTitle;
  final String initialCover;

  /// 注入点：留空走后端，与 SearchPage 的 loader 约定一致。
  final Future<Map<String, dynamic>> Function(String bookId)? bookLoader;
  final Future<Map<String, dynamic>> Function(String bookId)? tocLoader;
  final ShuqiSearchLoader? searchLoader;
  final ChapterCache? chapterCache;
  final ReaderStore? readerStore;
  final ChapterTextLoader? chapterLoader;
  final bool autoOpenReader;

  const ShuqiDetailPage({
    super.key,
    required this.bookId,
    this.initialTitle = '',
    this.initialCover = '',
    this.bookLoader,
    this.tocLoader,
    this.searchLoader,
    this.chapterCache,
    this.readerStore,
    this.chapterLoader,
    this.autoOpenReader = false,
  });

  @override
  State<ShuqiDetailPage> createState() => _ShuqiDetailPageState();
}

class _ShuqiDetailPageState extends State<ShuqiDetailPage> {
  ShuqiBook? _book;
  ShuqiToc? _toc;
  bool _loading = true;
  String? _error;

  /// 目录的加载/错误状态独立于详情：目录失败时详情照常展示。
  bool _tocLoading = true;
  String? _tocError;
  Map<String, dynamic>? _savedHistory;
  bool _autoOpened = false;
  bool _opening = false;
  bool _reversed = false;
  bool _expanded = false;
  List<Chapter> _chapters = const [];
  int _bookRequest = 0;
  int _tocRequest = 0;
  int _historyRequest = 0;

  String get _readerId => shuqiReaderId(widget.bookId);
  int _sourceIndex(int displayed) =>
      _reversed ? _chapters.length - 1 - displayed : displayed;

  void _changeExpanded(bool expanded) => setState(() => _expanded = expanded);

  void _toggleOrder() => setState(() => _reversed = !_reversed);

  ReaderStore get _readerStore => widget.readerStore ?? LibraryStore.instance;

  int? _resumeIndex;
  void _updateResume() {
    _resumeIndex = ReaderChapterOrder.instance.resolveResumeSourceIndex(
      _readerId,
      _chapters,
      _savedHistory,
    );
  }

  String get _readLabel => _resumeIndex == null ? '开始阅读' : '继续阅读';

  /// Both layouts read the same chapter list, so one controller serves the
  /// classic and the archive body.
  final _scroll = ScrollController();

  /// 经典 ⇄ 档案换的是两棵不同的树：ScrollPosition 会重建，必须按内容 ID
  /// 恢复位置，而不是靠同一个 controller 的初始偏移。深章节在切换后通常还
  /// 没被懒列表构建，靠 [_anchorIndexOf] 先定位到它附近，再按 ID 精确对齐。
  late final _anchors = ContentAnchorKeeper(
    _scroll,
    indexOf: _anchorIndexOf,
    visibleTopInset: _anchorTopInset,
  );

  /// 档案 的滚动区延伸到浮动玻璃头栏下方，经典是 AppBar 之后的正文；
  /// 锚点的“可见顶部”必须按当前布局算，否则内容会落在页头后面。
  double _anchorTopInset(BuildContext context, AppThemeStyle style) =>
      style != AppThemeStyle.archive ? 0 : archiveChromeInset(context);

  /// 目录行的数据下标；分区锚点（header/directory）没有下标。
  int? _anchorIndexOf(String anchorId) {
    const prefix = 'directory/chapter:';
    if (!anchorId.startsWith(prefix)) return null;
    final id = anchorId.substring(prefix.length);
    final chapters = _toc?.chapters ?? const <ShuqiChapter>[];
    final index = chapters.indexWhere((chapter) => chapter.chapterId == id);
    return index < 0 ? null : _sourceIndex(index);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _anchors.attach(AppUiScope.maybeOf(context)?.notifier, context);
  }

  @override
  void dispose() {
    _anchors.detach();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _book == null;
      _toc = null;
      _chapters = const [];
      _resumeIndex = null;
      _error = null;
      _tocLoading = true;
      _tocError = null;
    });
    // 详情与目录互不依赖，并行发出：目录首次可能是一次整本 H5 页。
    await Future.wait([_loadBook(), _loadToc(), _loadHistory()]);
    _maybeAutoOpenReader();
  }

  void _maybeAutoOpenReader() {
    if (!mounted || !widget.autoOpenReader || _autoOpened) return;
    final book = _book;
    final toc = _toc;
    if (book == null || toc == null || toc.chapters.isEmpty) return;
    _autoOpened = true;
    final chapters = _chapters;
    final startIndex =
        _resumeIndex ??
        ReaderChapterOrder.instance.defaultStartIndex(_readerId, chapters);
    unawaited(_openChapter(startIndex, replace: true));
  }

  Future<void> _loadHistory() async {
    final request = ++_historyRequest;
    Map<String, dynamic>? saved;
    try {
      // Even a stable ID needs the reading order for progress and downloads.
      await ReaderChapterOrder.instance.load();
      saved = await ReaderHistory(_readerStore).load(_readerId);
      if (saved?['kind'] != null && saved?['kind'] != 'book') saved = null;
    } catch (_) {
      // An unavailable history store must not prevent online reading.
    }
    if (mounted && request == _historyRequest) {
      setState(() {
        _savedHistory = saved;
        _updateResume();
      });
    }
  }

  Future<void> _openReading({bool listen = false}) async {
    if (_opening || _chapters.isEmpty) return;
    setState(() => _opening = true);
    final chapters = _chapters;
    try {
      // Wait for the previous reader's saves, including an exit immediately
      // followed by reopening. Explicit catalogue choices bypass this index.
      await _loadHistory();
      if (!mounted || !identical(chapters, _chapters)) return;
      final resumed = _resumeIndex;
      if (resumed != null) {
        await _openChapter(resumed, listen: listen);
        return;
      }
      final fallback = ReaderChapterOrder.instance.defaultStartIndex(
        _readerId,
        chapters,
      );
      await _openChapter(fallback, listen: listen);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _loadBook() async {
    final request = ++_bookRequest;
    try {
      final loader = widget.bookLoader ?? ApiClient.instance.shuqiBook;
      final payload = await loader(widget.bookId);
      if (!mounted || request != _bookRequest) return;
      final detail = payload['data'];
      setState(() {
        if (detail is Map && detail['intro'] != _book?.intro) _expanded = false;
        _book = detail is Map
            ? ShuqiBook.fromJson({
                ...Map<String, dynamic>.from(detail),
                'bookId': widget.bookId,
              })
            : null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _bookRequest) return;
      setState(() {
        _error = userFacingError(error);
        _loading = false;
      });
    }
  }

  Future<void> _loadToc() async {
    final request = ++_tocRequest;
    setState(() {
      _tocLoading = true;
      _tocError = null;
    });
    try {
      final loader = widget.tocLoader ?? ApiClient.instance.shuqiToc;
      final payload = await loader(widget.bookId);
      if (!mounted || request != _tocRequest) return;
      final toc = payload['data'];
      setState(() {
        _toc = ShuqiToc.fromJson(
          toc is Map ? Map<String, dynamic>.from(toc) : null,
        );
        _chapters = _toc!.toReaderChapters();
        _updateResume();
        _tocLoading = false;
      });
    } catch (error) {
      if (!mounted || request != _tocRequest) return;
      setState(() {
        _tocError = userFacingError(error);
        _tocLoading = false;
      });
    }
  }

  Future<void> _openChapter(
    int index, {
    bool replace = false,
    bool listen = false,
  }) async {
    final book = _book;
    final toc = _toc;
    if (book == null || toc == null || toc.chapters.isEmpty) return;
    final start = index < 0 ? 0 : (index >= toc.chapters.length ? 0 : index);
    if (ModalRoute.isCurrentOf(context) != true) return;
    final page = ReaderPage(
      bookId: _readerId,
      title: book.name,
      cover: book.coverUrl,
      shelfItem: book.toMediaItem(),
      chapters: _chapters,
      listenOnOpen: listen,
      startIndex: start,
      localOnly: true,
      canRefreshChapter: true,
      // `localOnly` 关闭番茄在线功能，不禁止书旗独立作用域的自动缓存。
      readerStore: _readerStore,
      chapterCache: widget.chapterCache,
      chapterLoader: _chapterLoader,
    );
    final route = MaterialPageRoute<void>(builder: (_) => page);
    if (replace) {
      await Navigator.pushReplacement(context, route);
      return;
    }
    await Navigator.push(context, route);
    if (mounted) await _loadHistory();
  }

  String get _title => _book?.name.isNotEmpty == true
      ? _book!.name
      : (widget.initialTitle.isEmpty ? '书旗' : widget.initialTitle);

  Future<void> _openExportDialog() async {
    final book = _book;
    final toc = _toc;
    if (book == null || toc == null || toc.chapters.isEmpty) return;
    await showBookExportFlow(
      context,
      item: book.toMediaItem(),
      authorOverride: book.author,
      coverOverride: book.coverUrl,
      initialChapters: _chapters,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final style = AppUiScope.of(context);
    _anchors.noteLayoutStyle(style);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width =
            constraints.maxWidth - MediaQuery.paddingOf(context).horizontal;
        if (style != AppThemeStyle.archive) {
          return _buildClassicPage(context, palette, width);
        }
        return _buildArchivePage(context, width);
      },
    );
  }

  Widget _buildArchivePage(BuildContext context, double width) {
    final showActions = _book != null && _error == null && _chapters.isNotEmpty;
    return WenkuPage(
      header: ArchiveHeaderBar(
        leading: GlassIconButton(
          icon: CupertinoIcons.back,
          label: '返回',
          onPressed: () => Navigator.maybePop(context),
        ),
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: const AppText(
            '书籍详情',
            style: TextStyle(
              fontSize: 18,
              height: 1.2,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        actions: [
          if (showActions) ...[
            GlassIconButton(
              key: const Key('detail_action_听书'),
              icon: CupertinoIcons.headphones,
              label: '听书',
              onPressed: () => _openReading(listen: true),
            ),
            if (width >= 400) _archiveDownloadButton(),
            _moreActions(includeDownload: width < 400),
          ],
        ],
      ),
      child: Builder(
        builder: (context) => ThemeContainerSurface(
          slot: 'detail',
          surfaceColor: Theme.of(context).scaffoldBackgroundColor,
          child: _body(context),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final edge = MediaQuery.sizeOf(context).width >= 700 ? 40.0 : 24.0;
    final horizontal = edge + safe.left;
    if (_loading) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          safe.top + FrostedHeader.toolbarHeight + 24,
          edge + safe.right,
          140,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(
              height: 240,
              width: double.infinity,
              child: LoadingSkeleton(
                layout: SkeletonLayout.detail,
                label: '正在加载书旗书籍',
              ),
            ),
            const SizedBox(height: 18),
            const AppText('正在加载书籍与目录'),
          ],
        ),
      );
    }
    final error = _error;
    if (error != null) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          safe.top + FrostedHeader.toolbarHeight + 40,
          edge + safe.right,
          140,
        ),
        child: DetailInlineError(message: error, onRetry: _load),
      );
    }
    final book = _book;
    if (book == null) {
      return Center(child: AppText('没有取到书籍数据'));
    }
    final toc = _toc;
    final chapters = toc?.chapters ?? const <ShuqiChapter>[];
    final geometry = glassActionDockGeometry(
      context,
      primary: chapters.isEmpty ? '暂无章节' : _readLabel,
      secondary: '加入书架',
    );
    // 单行目录按字号确定行高，跨数千章定位时无需逐行布局。
    final showingChapters = _tocError == null && !_tocLoading;
    return Stack(
      children: [
        Positioned.fill(
          child: RefreshIndicator(
            onRefresh: _load,
            edgeOffset: safe.top + FrostedHeader.toolbarHeight,
            child: CustomScrollView(
              key: const Key('shuqi-detail-scroll'),
              controller: _scroll,
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontal,
                    safe.top + FrostedHeader.toolbarHeight + 24,
                    edge + safe.right,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        KeyedSubtree(
                          key: contentAnchorKey('header'),
                          child: _identity(context, book),
                        ),
                        if (book.intro.isNotEmpty) ...[
                          const SizedBox(height: 28),
                          DetailArchiveSynopsis(
                            text: book.intro,
                            expanded: _expanded,
                            onExpandedChanged: _changeExpanded,
                          ),
                        ],
                        DetailIdRow(id: widget.bookId),
                        KeyedSubtree(
                          key: contentAnchorKey('directory'),
                          child: _contentsHeading(context, toc, chapters),
                        ),
                        if (_chapters.isNotEmpty) _directoryTools(),
                        if (_tocError != null)
                          DetailInlineError(
                            message: _tocError!,
                            onRetry: () => unawaited(_loadToc()),
                          )
                        else if (_tocLoading)
                          const SizedBox(
                            height: 40,
                            child: LoadingSkeleton(
                              layout: SkeletonLayout.inline,
                              label: '正在加载目录',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (showingChapters)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontal,
                      0,
                      edge + safe.right,
                      0,
                    ),
                    sliver: SliverFixedExtentList.builder(
                      itemExtent:
                          34 + MediaQuery.textScalerOf(context).scale(14) * 1.5,
                      itemCount: chapters.length,
                      itemBuilder: (context, index) => _chapterRow(
                        context,
                        chapters[_sourceIndex(index)],
                        _sourceIndex(index),
                      ),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(height: geometry.extent + 20),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: DetailArchiveDockUnderlay(height: geometry.extent),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              DockLayout.actionSideInset + safe.left,
              0,
              DockLayout.actionSideInset + safe.right,
              DockLayout.bottomPaddingOf(context, viewPadding: true),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DockLayout.actionMaxWidth,
              ),
              child: ValueListenableBuilder<int>(
                valueListenable: ShelfStore.instance.listenable,
                builder: (context, _, _) {
                  final item = book.toMediaItem();
                  final added = inShelf(item);
                  return DetailArchiveDock(
                    secondaryLabel: added ? '已加书架' : '加入书架',
                    secondaryIcon: added
                        ? CupertinoIcons.bookmark_fill
                        : CupertinoIcons.bookmark,
                    onSecondary: () => toggleShelf(context, item),
                    primaryLabel: chapters.isEmpty ? '暂无章节' : _readLabel,
                    primaryIcon: CupertinoIcons.play_fill,
                    onPrimary: chapters.isEmpty ? null : _openReading,
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _identity(BuildContext context, ShuqiBook book) {
    final scheme = Theme.of(context).colorScheme;
    final cover = book.coverUrl.trim();
    final meta = [
      book.status,
      book.wordCount,
      book.kind,
      '书旗小说',
    ].where((part) => part.isNotEmpty).join(' · ');
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 650;
        final coverWidth = wide ? 150.0 : 118.0;
        final art = ClipRRect(
          borderRadius: BorderRadius.circular(
            AppStyleTokens.of(context).coverRadius,
          ),
          child: SizedBox(
            width: coverWidth,
            height: coverWidth * 1.4,
            child: cover.isEmpty
                ? ColoredBox(color: scheme.surfaceContainerHighest)
                : Image.network(
                    cover,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        ColoredBox(color: scheme.surfaceContainerHighest),
                  ),
          ),
        );
        final info = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppText(
              book.name.isEmpty ? _title : book.name,
              key: const Key('shuqi-book-title'),
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: wide ? 28 : 24,
                height: 1.25,
                letterSpacing: -.5,
              ),
            ),
            const SizedBox(height: 8),
            if (book.author.isNotEmpty)
              _authorLink(
                book.author,
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 9),
              AppText(
                meta,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
            ],
            if (AppStyleTokens.of(context).showDecorativeCodes) ...[
              const SizedBox(height: 12),
              ArchiveCode(detailArchiveFileCode(book.bookId), inverse: true),
            ],
          ],
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            art,
            SizedBox(width: wide ? 28 : 20),
            Expanded(child: info),
          ],
        );
      },
    );
  }

  Widget _contentsHeading(
    BuildContext context,
    ShuqiToc? toc,
    List<ShuqiChapter> chapters,
  ) {
    return Row(
      children: [
        Expanded(
          child: ArchiveSection(
            title: '目录',
            code: '02 / CONTENTS',
            subtitle: toc == null ? '目录未加载' : '共 ${chapters.length} 章',
          ),
        ),
        if (toc != null && !toc.hasRealTitles)
          AppText(
            '（章名为占位）',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
      ],
    );
  }

  Widget _chapterRow(BuildContext context, ShuqiChapter chapter, int index) {
    final scheme = Theme.of(context).colorScheme;
    return KeyedSubtree(
      key: contentAnchorKey('directory/chapter:${chapter.chapterId}'),
      child: _archiveChapterRow(context, chapter, index, scheme),
    );
  }

  Widget _archiveChapterRow(
    BuildContext context,
    ShuqiChapter chapter,
    int index,
    ColorScheme scheme,
  ) {
    return JellyTapSurface(
      key: ValueKey('shuqi-chapter-$index'),
      onTap: () => unawaited(_openChapter(index)),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: Theme.of(context).dividerColor,
              width: .7,
            ),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: AppText(
                  (index + 1).toString().padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(
              child: AppText(
                chapter.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
            ),
            if (index == _resumeIndex) _currentBadge(),
            if (chapter.isVip) ...[
              const SizedBox(width: 10),
              AppText(
                'VIP',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(width: 12),
            const ArchiveIcon(CupertinoIcons.chevron_right, size: 13),
          ],
        ),
      ),
    );
  }
}
