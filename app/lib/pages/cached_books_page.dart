// Upstream source: Wenku8_Flutter rev ebcd7f1
//   lib/offline_widgets.dart (OfflineCachePage: ArchiveFeaturePage shell,
//     ArchiveSection '本地存储', cached-byte caption, ContentPanel book rows,
//     empty-copy placement, GlassIconButton clear action)
//   lib/local_maintenance_page.dart (ContentPanel row rhythm and typography)
// Mechanical substitutions:
// - fqapp's ChapterCacheStore / BookTxtExport / openCachedBook stay untouched;
//   only the presentation scaffold changes.
// - The upstream OfflineBookMenu (GlassMenuAnchor) is not part of the shared
//   slice; the two explicit row actions (export TXT, delete cache) keep their
//   keys and tooltips.
// - `formatCacheBytes`, `AppText`, `ContentPanel`, `ArchiveFeaturePage`,
//   `ArchiveSection` and `GlassIconButton` are re-used as-is. E-ink delete
//   colour still follows `HomePalette.eink`.
// - The classic style keeps the original SettingsScaffold shell, summary card
//   and SettingsGroupCard rows; both presentations share this page's State.
//   Both presentations show separate chapter text and illustration sizes.
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/media_item.dart';
import '../models/text_replacement_rule.dart';
import '../services/book_txt_export.dart';
import '../services/book_epub_export.dart';
import '../services/export_directory_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download_source.dart';
import '../services/chapter_text_formatter.dart';
import '../services/library_store.dart';
import '../services/book_updates.dart';
import '../services/plugin_manager.dart';
import '../services/reader_chapter_order.dart';
import '../services/shuqi_reader_source.dart';
import '../services/text_replacement_engine.dart';
import '../services/text_replacement_store.dart';
import '../services/txt_text_pipeline.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/cache/cache_list_anchor.dart';
import '../widgets/cache/cache_page_widgets.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/shelf/shelf_design.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'cached_book_reader.dart';

class CachedBooksPage extends StatefulWidget {
  final ChapterCacheStore? cacheStore;
  final ReaderStore? readerStore;

  /// 导出时重取的目录、缓存缺章时的正文加载器与落点；
  /// 注入后测试可完全离线（与详情页的 loader 注入同一套路）。
  final Future<List<Chapter>> Function(String bookId)? exportDirectoryLoader;
  final Future<String> Function(Chapter chapter)? exportChapterLoader;

  /// Shuqi exports have separate loaders so a missing override can never
  /// dispatch a source-qualified cache ID through the Fanqie endpoints.
  final Future<Map<String, dynamic>> Function(String bookId)?
  exportShuqiTocLoader;
  final Future<Map<String, dynamic>> Function(String bookId, String chapterId)?
  exportShuqiChapterLoader;
  final TxtSink? exportSink;
  final EpubSink? exportEpubSink;
  final Future<ChapterContent> Function(Chapter chapter, String rawText)?
  exportReadingBodyTransformer;

  const CachedBooksPage({
    super.key,
    this.cacheStore,
    this.readerStore,
    this.exportDirectoryLoader,
    this.exportChapterLoader,
    this.exportShuqiTocLoader,
    this.exportShuqiChapterLoader,
    this.exportSink,
    this.exportEpubSink,
    this.exportReadingBodyTransformer,
  });

  @override
  State<CachedBooksPage> createState() => _CachedBooksPageState();
}

class _CachedBooksPageState extends State<CachedBooksPage> {
  late final ChapterCacheStore _store =
      widget.cacheStore ?? ChapterCacheStore.instance;
  List<CachedBookSummary> _books = [];
  Map<String, int>? _illustrationBytes;
  bool _loading = true;
  bool _openingBook = false;
  String? _error;
  int _generation = 0;
  BookTxtExport? _export;
  String? _exportBookId;
  BookEpubExport? _epubExport;
  String? _epubExportBookId;

  /// Owned above the shell branch so switching the presentation style moves
  /// the same content element (and its scroll/export state) between the
  /// classic AppBar shell and the archive header.
  final _contentKey = GlobalKey(debugLabel: 'cached-books-content');
  final _anchor = CacheListAnchor(debugLabel: 'cached-books');
  bool? _layoutClassic;
  bool? _appliedClassic;
  bool _startingEpubExport = false;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    _store.offlineImageChanges.addListener(_reload);
    unawaited(ExportDirectoryPreferences.instance.load());
    _reload();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final classic = AppUiScope.isClassic(context);
    final previous = _layoutClassic;
    _layoutClassic = classic;
    if (previous == null || previous == classic) return;
    // Capture the old row before this build replaces the list. Restoring waits
    // for the new layout, when row heights and maxScrollExtent are known.
    final content = _contentKey.currentContext;
    if (content != null) {
      _anchor.capture(content, _books.map((item) => 'book:${item.book.id}'));
    }
    _restoreAnchorAfterLayout();
  }

  /// The scope notifies before the page rebuilds, so the first post-frame
  /// callback can still see the old list. Wait until this page has actually
  /// built the target style, then restore into the new ScrollPosition.
  void _restoreAnchorAfterLayout() {
    final target = _layoutClassic;
    if (target == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layoutClassic != target) return;
      if (_appliedClassic != target) {
        _restoreAnchorAfterLayout();
        return;
      }
      final content = _contentKey.currentContext;
      if (content != null) _anchor.restore(content);
    });
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    _store.offlineImageChanges.removeListener(_reload);
    _anchor.dispose();
    // 取文阶段离开页面会中止导出；写入阶段由 PopScope 留在页面等待结果。
    _export?.removeListener(_onExportChanged);
    _export?.dispose();
    _export = null;
    _epubExport?.removeListener(_onEpubExportChanged);
    _epubExport?.dispose();
    _epubExport = null;
    super.dispose();
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    try {
      final books = await _store.books();
      if (!mounted || generation != _generation) return;
      Map<String, int>? illustrationBytes;
      try {
        illustrationBytes = await _store.offlineIllustrationBytes(
          books.map((item) => item.book.id),
        );
      } catch (_) {
        // An unreadable illustration store must not hide cached chapters.
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _books = books;
        _illustrationBytes = illustrationBytes;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _error = '无法读取缓存';
        });
      }
    }
  }

  Future<void> _clear([CachedBook? book]) async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: book == null ? '清空全部章节缓存' : '删除这本书的缓存',
      message: '清理缓存正文、插图和目录。阅读历史和排版设置会保留。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _store.clear(bookId: book?.id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('清理失败，请重试')));
      }
    }
  }

  Future<void> _open(CachedBook book) async {
    if (_openingBook) return;
    _openingBook = true;
    try {
      final opened = await openCachedBook(
        context,
        book: book,
        cache: _store,
        readerStore: widget.readerStore,
      );
      // 目录与章节对不上（章节已被逐出）时刷新列表，别让一行点不动又没反馈。
      if (!opened && mounted) await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法打开缓存，请重试')));
      }
    } finally {
      _openingBook = false;
    }
  }

  Future<List<Chapter>> _loadExportDirectory(String bookId) async {
    final identity = bookIdentityFromReaderId(bookId);
    return loadBookDirectory(identity.id, source: identity.source);
  }

  Future<String> _loadExportChapter(
    CachedBook book,
    Chapter chapter, {
    String? shuqiId,
    required bool Function() isActive,
    bool forEpub = false,
  }) async {
    if (!isActive()) throw StateError('导出已取消');
    String? cachedBody;
    try {
      final cached = await _store.read(
        bookId: book.id,
        chapterId: chapter.itemId,
      );
      if (cached != null &&
          (forEpub
              ? _hasEpubChapterContent(cached)
              : exportChapterBody(cached, chapterTitle: chapter.title) !=
                    null)) {
        cachedBody = cached;
      }
    } catch (_) {
      // Damaged or unavailable cache falls back only to its original source.
    }
    // Cache reads may outlive cancellation. Do not start a missing chapter's
    // network request after this export has been cancelled or replaced.
    if (!isActive()) throw StateError('导出已取消');
    if (cachedBody != null) return cachedBody;
    if (shuqiId == null) {
      if (widget.exportChapterLoader != null) {
        return widget.exportChapterLoader!(chapter);
      }
      final identity = bookIdentityFromReaderId(book.id);
      if (!PluginManager.instance.usesCore(identity.source)) {
        final plugin = PluginManager.instance.resolvePluginForItemSource(
          identity.source,
        );
        if (plugin == null || !plugin.supportsContent) {
          throw StateError('此章节未缓存，请检查原书源插件');
        }
        final res = await PluginManager.instance.content(
          plugin,
          identity.id,
          chapter.itemId,
        );
        return res.paragraphs.join('\n');
      }
      return loadChapterForDownload(chapter);
    }
    return loadShuqiChapter(
      shuqiId,
      chapter,
      loader: widget.exportShuqiChapterLoader,
    );
  }

  bool _hasEpubChapterContent(String text) {
    try {
      final content = ChapterContent.fromCacheText(text);
      return content.blocks.isNotEmpty || content.legacyText.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Starts one whole-book export at a time. Its row can cancel fetching, but
  /// must wait for the platform result once saving begins.
  void _startExport(CachedBook book) {
    unawaited(_configureAndStartExport(book));
  }

  Future<void> _configureAndStartExport(CachedBook book) async {
    if (_export != null || _epubExport != null) return;
    final options = await _chooseExportOptions();
    if (!mounted) return;
    if (options == null) {
      _snack('已取消导出设置，未写入文件');
      return;
    }
    if (_export != null || _epubExport != null) return;
    await ExportDirectoryPreferences.instance.load();
    if (!mounted || _export != null || _epubExport != null) return;
    final shuqiId = shuqiBookIdFromReaderId(book.id);
    if (book.id.startsWith('shuqi:') && shuqiId == null) {
      _snack('书旗缓存标识无效，请删除后重新缓存');
      return;
    }
    late final BookTxtExport export;
    export = BookTxtExport(
      directoryLoader: (bookId) async {
        final source = await (shuqiId == null
            ? (widget.exportDirectoryLoader ?? _loadExportDirectory)(bookId)
            : loadShuqiDirectory(shuqiId, loader: widget.exportShuqiTocLoader));
        await ReaderChapterOrder.instance.load();
        return ReaderChapterOrder.instance.chapters(bookId, source);
      },
      // Both sources reuse only their own readable cache; a fresh TOC includes
      // new chapters, whose requests still pass through ApiClient's funnel.
      chapterLoader: (chapter) => _loadExportChapter(
        book,
        chapter,
        shuqiId: shuqiId,
        isActive: () => identical(_export, export) && export.value.running,
      ),
      readingBodyTransformer: (chapter, rawText) async {
        final injected = widget.exportReadingBodyTransformer;
        if (injected != null) return injected(chapter, rawText);
        await TextReplacementStore.instance.load();
        final source = ChapterContent.fromCacheText(rawText);
        final result = await TextReplacementEngine.instance.transform(
          source: source,
          chapterTitle: chapter.title,
          snapshot: TextReplacementStore.instance.snapshot,
          context: TextReplacementContext(
            bookId: book.id,
            bookTitle: book.title,
          ),
        );
        if (result.error case final err?) throw StateError(err);
        return result.content;
      },
      sink:
          widget.exportSink ??
          PlatformTxtSink(
            directoryUri: ExportDirectoryPreferences.instance.value.uri,
          ),
    );
    export.addListener(_onExportChanged);
    _export = export;
    _exportBookId = book.id;
    setState(() {});
    export.start(bookId: book.id, title: book.title, options: options);
  }

  Future<TxtExportOptions?> _chooseExportOptions() {
    var encoding = TxtEncoding.utf8;
    var body = TxtExportBody.original;
    return showDialog<TxtExportOptions>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          key: const ValueKey('book-txt-export-options'),
          title: const Text('导出 TXT'),
          content: SizedBox(
            width: 390,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('保存编码'),
                  RadioGroup<TxtEncoding>(
                    groupValue: encoding,
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => encoding = value);
                      }
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final choice in TxtEncoding.values)
                          RadioListTile<TxtEncoding>(
                            key: ValueKey('txt-export-encoding-${choice.name}'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(choice.label),
                            value: choice,
                          ),
                      ],
                    ),
                  ),
                  const Divider(),
                  const Text('导出正文'),
                  RadioGroup<TxtExportBody>(
                    groupValue: body,
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => body = value);
                      }
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final choice in TxtExportBody.values)
                          RadioListTile<TxtExportBody>(
                            key: ValueKey('txt-export-body-${choice.name}'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              choice == TxtExportBody.original
                                  ? '原文（不应用阅读替换）'
                                  : '阅读正文（应用替换与净化）',
                            ),
                            value: choice,
                          ),
                      ],
                    ),
                  ),
                  const Text(
                    'GBK 无法表示的字符会明确报错，文件不会以替代字符保存。',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('txt-export-confirm'),
              onPressed: () => Navigator.pop(
                dialogContext,
                TxtExportOptions(encoding: encoding, body: body),
              ),
              child: const Text('继续'),
            ),
          ],
        ),
      ),
    );
  }

  void _cancelExport() => _export?.cancel();

  Future<void> _startEpubExport(CachedBook book) async {
    if (_export != null || _epubExport != null || _startingEpubExport) return;
    _startingEpubExport = true;
    try {
      await ExportDirectoryPreferences.instance.load();
      if (!mounted || _export != null || _epubExport != null) return;
      final shuqiId = shuqiBookIdFromReaderId(book.id);
      if (book.id.startsWith('shuqi:') && shuqiId == null) {
        _snack('书旗缓存标识无效，请删除后重新缓存');
        return;
      }
      late final BookEpubExport export;
      export = BookEpubExport(
        sink:
            widget.exportEpubSink ??
            PlatformEpubSink(
              directoryUri: ExportDirectoryPreferences.instance.value.uri,
            ),
      );
      export.addListener(_onEpubExportChanged);
      _epubExport = export;
      _epubExportBookId = book.id;
      setState(() {});
      export.start(
        bookId: book.id,
        title: book.title,
        directoryLoader: (bookId) async {
          final source = await (shuqiId == null
              ? (widget.exportDirectoryLoader ?? _loadExportDirectory)(bookId)
              : loadShuqiDirectory(
                  shuqiId,
                  loader: widget.exportShuqiTocLoader,
                ));
          await ReaderChapterOrder.instance.load();
          return ReaderChapterOrder.instance.chapters(bookId, source);
        },
        chapterLoader: (chapter) => _loadExportChapter(
          book,
          chapter,
          shuqiId: shuqiId,
          isActive: () =>
              identical(_epubExport, export) && export.value.running,
          forEpub: true,
        ),
        imageLoader: (chapterId, url) =>
            _store.offlineIllustration(book.id, chapterId, url),
      );
    } finally {
      _startingEpubExport = false;
    }
  }

  void _cancelEpubExport() => _epubExport?.cancel();

  void _onExportChanged() {
    final export = _export;
    if (export == null) return;
    final state = export.value;
    if (!state.running) {
      export.removeListener(_onExportChanged);
      _export = null;
      _exportBookId = null;
      // 不能在自己的 notifyListeners 调用栈里 dispose：那一刻通知列表正在被遍历。
      final message = state.message;
      Future<void>.microtask(export.dispose);
      if (message != null) _snack(message);
    }
    if (mounted) setState(() {});
  }

  void _onEpubExportChanged() {
    final export = _epubExport;
    if (export == null) return;
    final state = export.value;
    if (!state.running) {
      export.removeListener(_onEpubExportChanged);
      _epubExport = null;
      _epubExportBookId = null;
      final message = state.message;
      Future<void>.microtask(export.dispose);
      if (message != null) _snack(message);
    }
    if (mounted) setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  String _sourceLabel(CachedBook book) =>
      book.id.startsWith('shuqi:') ? '书旗' : '番茄';

  String _cacheSizes(int textBytes, int? imageBytes) {
    final images = imageBytes == null
        ? '插图大小暂不可用'
        : '插图 ${formatCacheBytes(imageBytes)}';
    return '正文 ${formatCacheBytes(textBytes)} · $images';
  }

  String _bookCacheSummary(CachedBookSummary item) {
    final images = _illustrationBytes;
    final imageBytes = images == null ? null : images[item.book.id] ?? 0;
    return '${_sourceLabel(item.book)} · '
        '${item.stats.chapterCount}/${item.book.chapters.length} 章\n'
        '${_cacheSizes(item.stats.byteCount, imageBytes)}';
  }

  Color _deleteColor(BuildContext context) =>
      HomePalette.of(context).eink ? Colors.black : ShelfTokens.deleteRed;

  /// Export/delete actions shared by both presentations. Only colours, not
  /// behaviour, differ: the export button keeps its key and shows progress,
  /// with cancellation available until saving starts.
  Widget _bookActions(
    CachedBookSummary item, {
    required Color muted,
    required Color deleteColor,
  }) {
    final bookId = item.book.id;
    final progress = _exportBookId == bookId ? _export?.value : null;
    final epubProgress = _epubExportBookId == bookId
        ? _epubExport?.value
        : null;
    final busy = _export != null || _epubExport != null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (progress != null)
          IconButton(
            key: Key('cached_book_export_$bookId'),
            tooltip: progress.writing ? '正在保存文件' : '取消导出',
            onPressed: progress.canCancel ? _cancelExport : null,
            icon: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                value: progress.total == 0 || progress.writing
                    ? null
                    : progress.fraction,
                strokeWidth: 2,
              ),
            ),
          )
        else
          IconButton(
            key: Key('cached_book_export_$bookId'),
            tooltip: '导出 TXT 文件',
            onPressed: busy ? null : () => _startExport(item.book),
            icon: Icon(LucideIcons.download, size: 20, color: muted),
          ),
        if (epubProgress != null)
          IconButton(
            key: Key('cached_book_epub_export_$bookId'),
            tooltip: epubProgress.building
                ? '正在生成 EPUB'
                : epubProgress.writing
                ? '正在保存 EPUB'
                : '取消 EPUB 导出',
            onPressed: epubProgress.canCancel ? _cancelEpubExport : null,
            icon: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                value:
                    epubProgress.total == 0 ||
                        epubProgress.building ||
                        epubProgress.writing
                    ? null
                    : epubProgress.fraction,
                strokeWidth: 2,
              ),
            ),
          )
        else
          IconButton(
            key: Key('cached_book_epub_export_$bookId'),
            tooltip: '导出 EPUB 文件',
            onPressed: busy ? null : () => _startEpubExport(item.book),
            icon: Icon(LucideIcons.book_open, size: 20, color: muted),
          ),
        IconButton(
          tooltip: '删除《${item.book.title}》缓存',
          onPressed: () => _clear(item.book),
          icon: Icon(LucideIcons.trash, size: 20, color: deleteColor),
        ),
      ],
    );
  }

  Widget? _exportProgress(
    CachedBookSummary item, {
    required bool classic,
    required Color color,
  }) {
    final bookId = item.book.id;
    final progress = _exportBookId == bookId ? _export?.value : null;
    final epubProgress = _epubExportBookId == bookId
        ? _epubExport?.value
        : null;
    if (progress == null && epubProgress == null) return null;
    final key = Key(
      epubProgress == null
          ? 'cached_book_export_progress_$bookId'
          : 'cached_book_epub_export_progress_$bookId',
    );
    final total = epubProgress?.total ?? progress!.total;
    final completed = epubProgress?.completed ?? progress!.completed;
    final building = epubProgress?.building ?? false;
    final writing = epubProgress?.writing ?? progress?.writing ?? false;
    final label = building
        ? '正在生成 EPUB…'
        : writing
        ? '正在保存文件…'
        : total == 0
        ? '导出中…'
        : '导出 $completed/$total 章';
    if (classic) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            label,
            key: key,
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          label,
          key: key,
          style: TextStyle(fontSize: 12, color: color),
        ),
      ),
    );
  }

  /// Archive row: ContentPanel with the upstream archive row rhythm.
  Widget _archiveBookCard(
    CachedBookSummary item,
    ColorScheme scheme,
    Color deleteColor,
  ) {
    final progress = _exportProgress(
      item,
      classic: false,
      color: scheme.primary,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ContentPanel(
        onTap: () => _open(item.book),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ArchiveIcon(LucideIcons.book_open, size: 21),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        item.book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 7),
                      AppText(
                        _bookCacheSummary(item),
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                _bookActions(
                  item,
                  muted: scheme.onSurfaceVariant,
                  deleteColor: deleteColor,
                ),
              ],
            ),
            ?progress,
          ],
        ),
      ),
    );
  }

  Widget _anchoredBook(CachedBookSummary item, Widget child) => KeyedSubtree(
    key: _anchor.itemKey('book:${item.book.id}', title: item.book.title),
    child: KeyedSubtree(
      key: ValueKey('cached-book-row-${item.book.id}'),
      child: child,
    ),
  );

  /// Classic row: the original canvas settings card (38dp icon tile, 15sp
  /// title, 12.5sp subtitle) with the same open/export/delete behaviour.
  Widget _classicBookCard(CachedBookSummary item, HomePalette palette) {
    final progress = _exportProgress(
      item,
      classic: true,
      color: palette.accentText,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SettingsGroupCard(
        showDividers: false,
        children: [
          SettingsRow(
            icon: LucideIcons.book_open,
            iconTile: true,
            title: item.book.title,
            subtitle: _bookCacheSummary(item),
            onTap: () => _open(item.book),
            trailing: _bookActions(
              item,
              muted: palette.muted,
              deleteColor: _deleteColor(context),
            ),
          ),
          ?progress,
        ],
      ),
    );
  }

  /// The list padding follows the discrete style, not the animated theme
  /// tokens: a style switch must settle the new indent in the same frame as
  /// the list, or the post-frame anchor restore would land 8dp off once
  /// `featurePadding` finishes animating between 20 and 12.
  EdgeInsets _listPadding(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final tokens = AppUiScope.presentationOf(context).tokens;
    final media = MediaQuery.of(context);
    return EdgeInsets.fromLTRB(
      tokens.pageGutter,
      media.padding.top + FrostedHeader.toolbarHeight + (classic ? 12 : 20),
      tokens.pageGutter,
      media.padding.bottom + 32,
    );
  }

  Widget _body(ColorScheme scheme, {required bool classic}) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final count = _books.fold(0, (sum, item) => sum + item.stats.chapterCount);
    final textBytes = _books.fold(0, (sum, item) => sum + item.stats.byteCount);
    final imageBytes = _illustrationBytes?.values.fold(
      0,
      (sum, bytes) => sum + bytes,
    );
    final cacheSizes = _cacheSizes(textBytes, imageBytes);
    final usage = imageBytes == null
        ? cacheSizes
        : '占用空间：${formatCacheBytes(textBytes + imageBytes)}\n$cacheSizes';
    if (classic) {
      if (_error case final error?) {
        return CacheErrorState(message: error, onRetry: _reload);
      }
      if (_books.isEmpty) {
        return const CacheEmptyState(
          icon: LucideIcons.hard_drive_download,
          title: '暂无缓存章节',
          message: '阅读小说后会自动保存，详情页「下载」会保存整本；下载的章节不会被自动清理。',
        );
      }
      final palette = HomePalette.of(context);
      return ListView(
        key: const ValueKey('cached-books-scroll'),
        controller: _anchor.scroll,
        padding: _listPadding(context),
        children: [
          CacheSummaryCard(
            icon: LucideIcons.book_open,
            title: '已缓存 ${_books.length} 本 · 共 $count 章',
            subtitle: usage,
          ),
          const SizedBox(height: 12),
          for (final item in _books)
            _anchoredBook(item, _classicBookCard(item, palette)),
        ],
      );
    }
    if (_error case final error?) {
      return ListView(
        padding: featurePadding(context),
        children: [
          FeatureError(error),
          Align(
            alignment: Alignment.centerLeft,
            child: GlassTextButton(
              onPressed: _reload,
              child: const AppText('重试'),
            ),
          ),
        ],
      );
    }
    final deleteColor = _deleteColor(context);
    return ListView(
      key: const ValueKey('cached-books-scroll'),
      controller: _anchor.scroll,
      padding: _listPadding(context),
      children: [
        ArchiveSection(
          title: '本地存储',
          code: 'ARCHIVE / LOCAL STORAGE',
          subtitle: _books.isEmpty
              ? ''
              : '已缓存 ${_books.length} 本 · 共 $count 章\n$usage',
        ),
        const SizedBox(height: 14),
        AppText(
          '已缓存正文与插图可离线阅读。清理缓存不会移出书架，也不会删除阅读进度。',
          style: TextStyle(
            fontSize: 13,
            height: 1.7,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 22),
        if (_books.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: AppText(
              '暂无缓存章节',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          )
        else
          for (final item in _books)
            _anchoredBook(item, _archiveBookCard(item, scheme, deleteColor)),
        if (_books.isEmpty) ...[
          const SizedBox(height: 10),
          AppText(
            '阅读小说后会自动保存，详情页「下载」会保存整本；下载的章节不会被自动清理。',
            style: TextStyle(
              fontSize: 13,
              height: 1.7,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    _appliedClassic = classic;
    final scheme = Theme.of(context).colorScheme;
    final body = KeyedSubtree(
      key: _contentKey,
      child: _body(scheme, classic: classic),
    );
    final writing =
        _export?.value.writing == true ||
        _epubExport?.value.building == true ||
        _epubExport?.value.writing == true;
    final Widget page;
    if (classic) {
      final palette = HomePalette.of(context);
      final disabled = _books.isEmpty;
      page = ClassicFeaturePage(
        title: '小说离线缓存',
        actions: [
          IconButton(
            tooltip: '清空全部缓存',
            onPressed: disabled ? null : () => _clear(),
            icon: Icon(
              LucideIcons.trash,
              color: disabled
                  ? palette.muted.withValues(alpha: 0.4)
                  : _deleteColor(context),
            ),
          ),
        ],
        child: body,
      );
    } else {
      page = ArchiveFeaturePage(
        title: '小说离线缓存',
        code: 'ARCHIVE / LOCAL STORAGE',
        canPop: !writing,
        actions: [
          GlassIconButton(
            icon: CupertinoIcons.trash,
            label: '清空全部缓存',
            onPressed: _books.isEmpty ? null : () => _clear(),
          ),
        ],
        child: body,
      );
    }
    return PopScope(
      canPop: !writing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && writing) {
          _snack('正在保存文件，请稍候');
        }
      },
      child: page,
    );
  }
}
