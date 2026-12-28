// Flutter presentation of the pinned Legado TocScreen / TocCatalogRows.
// Chapter identity and effective reading order remain owned by the reader.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../app_popup_menu.dart';
import '../../models/media_item.dart';
import '../../models/text_replacement_rule.dart';
import '../../services/ai_reading/ai_controller.dart';
import '../../services/ai_reading/ai_models.dart';
import '../../services/app_theme_style.dart';
import '../../services/book_txt_export.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/imported_book_store.dart';
import '../../services/reader_bookmark_store.dart';
import '../../services/reader_chapter_order.dart';
import '../../services/reader_epub_document.dart';
import '../../services/reader_menu_settings.dart';
import '../../services/reader_preferences.dart';
import '../../services/app_style_tokens.dart';
import '../system_insets_scope.dart';
import '../../services/text_replacement_engine.dart';
import '../../services/text_replacement_store.dart';
import '../app_ui/app_ui_scope.dart';
import '../home/home_design.dart';
import '../shelf/shelf_cover_image.dart';
import '../theme_backdrop.dart';
import 'reader_directory_fast_scroll.dart';
import 'reader_theme.dart';
import 'reader_toc_preferences.dart';

class ReaderDirectorySheet extends StatefulWidget {
  const ReaderDirectorySheet({
    super.key,
    required this.chapters,
    required this.currentIndex,
    required this.cachedIds,
    required this.bookId,
    required this.aiStatuses,
    required this.aiController,
    this.preset = ReaderThemePreset.light,
    this.embedded = false,
    this.dockPin,
    this.currentProgress = 0,
    this.menuSettings,
    this.title = '',
    this.author = '',
    this.cover = '',
    this.reverseToc = false,
    this.onReverseToc,
    this.onChapterSelected,
    this.onBookmarkSelected,
    this.onBrowseUnderlines,
    this.onClose,
    this.bookmarkStore,
    this.replacementStore,
    this.replacementEngine,
    this.cachedWordCount,
    this.onResplitToc,
    this.epubNavigation = const [],
    this.onEpubNavigationSelected,
    this.canExportOriginalTxt = false,
  });

  final List<Chapter> chapters;
  final int currentIndex;
  final Set<String> cachedIds;
  final String bookId;
  final List<AiChapterCheckStatus> aiStatuses;
  final AiReadingController aiController;
  final ReaderThemePreset preset;
  final bool embedded;
  final Widget? dockPin;
  final double currentProgress;
  final ReaderMenuSettings? menuSettings;
  final String title;
  final String author;
  final String cover;
  final bool reverseToc;
  final Future<void> Function(bool)? onReverseToc;
  final ValueChanged<String>? onChapterSelected;
  final ValueChanged<ReaderBookmark>? onBookmarkSelected;
  final VoidCallback? onBrowseUnderlines;
  final VoidCallback? onClose;
  final ReaderBookmarkStore? bookmarkStore;
  final TextReplacementStore? replacementStore;
  final TextReplacementEngine? replacementEngine;

  /// Reads existing cache only. Enabling word counts must never fetch chapters.
  final Future<int?> Function(Chapter)? cachedWordCount;

  /// Optional TXT TOC re-splitting action (provided only for local TXT books).
  final VoidCallback? onResplitToc;
  final List<ReaderEpubNavigationNode> epubNavigation;
  final ValueChanged<ReaderEpubNavigationNode>? onEpubNavigationSelected;
  final bool canExportOriginalTxt;

  @override
  State<ReaderDirectorySheet> createState() => _ReaderDirectorySheetState();
}

class _TocRow {
  const _TocRow.chapter(this.index, this.volumeKey) : key = '', volume = '';
  const _TocRow.volume(this.key, this.volume, this.index) : volumeKey = null;

  final String key;
  final String volume;
  final int index;
  final String? volumeKey;
  bool get isVolume => key.isNotEmpty;
}

class _EpubNavigationRow {
  const _EpubNavigationRow({
    required this.node,
    required this.depth,
    required this.keyPath,
  });

  final ReaderEpubNavigationNode node;
  final int depth;
  final String keyPath;
}

enum _TocMenu {
  reverse,
  replace,
  wordCount,
  resplitTxt,
  originalTxt,
  json,
  markdown,
}

enum _BookmarkAction { edit, delete, copy }

class _ReaderDirectorySheetState extends State<ReaderDirectorySheet>
    with SingleTickerProviderStateMixin {
  String get _catalogStyle =>
      widget.menuSettings?.text('readCatalogStyle') ?? 'card';
  bool get _compactSide => _catalogStyle == 'compactSide';
  bool get _dense => _catalogStyle == 'denseList' || _compactSide;
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _chapterScroll = ScrollController();
  final _bookmarkScroll = ScrollController();
  final _preferences = ReaderTocPreferences.instance;
  late final TabController _tabs;
  late List<Chapter> _chapters;
  late bool _reverseToc;
  String? _currentId;
  bool _descending = false;
  bool _searchOpen = false;
  bool _showEpubNavigation = false;
  bool _reversing = false;
  bool _preferencesReady = false;
  bool _initializingSettings = false;
  bool _lastUseReplace = false;
  bool _exporting = false;
  String _query = '';
  String? _bookmarkError;
  Timer? _searchDebounce;
  int _titleRevision = 0;
  int _bookmarkRevision = 0;
  int _scrollRevision = 0;
  int _currentIndexCache = -1;
  int _chapterRowCount = 0;
  double _rowExtent = 48;
  List<_TocRow> _rows = const [];
  final Set<String> _expandedEpubNodes = {};
  List<int> _rowAnchors = const [];
  List<ReaderBookmark> _bookmarks = const [];
  List<ReaderBookmark> _filteredBookmarks = const [];
  Map<String, List<AiChapterCheckStatus>> _aiStatusesById = const {};
  Map<String, String> _titles = const {};
  final Set<String> _collapsedVolumes = {};
  final Map<String, Future<int?>> _wordCounts = {};
  TextReplacementCancellation? _replacementCancellation;

  ReaderBookmarkStore get _bookmarkStore =>
      widget.bookmarkStore ?? ReaderBookmarkStore.instance;
  TextReplacementStore get _replacementStore =>
      widget.replacementStore ?? TextReplacementStore.instance;
  TextReplacementEngine get _replacementEngine =>
      widget.replacementEngine ?? TextReplacementEngine.instance;
  ReaderThemePreset get _preset => widget.preset;

  bool get _hasChapterSubtitles {
    if (_aiStatusesById.isNotEmpty) return true;
    for (final chapter in _chapters) {
      if (chapter.tag.trim().isNotEmpty) return true;
    }
    return false;
  }

  double _computeRowExtent(TextScaler scaler) {
    if (_hasChapterSubtitles) {
      return math.max(
        _dense ? 48 : 56,
        (scaler.scale(_dense ? 14 : 15) * 1.3).ceilToDouble() +
            (scaler.scale(12) * 1.3).ceilToDouble() +
            (_dense ? 12 : 20),
      );
    }
    return math.max(
      _dense ? 44 : 48,
      (scaler.scale(_dense ? 14 : 15) * 1.35).ceilToDouble() +
          (_dense ? 16 : 24),
    );
  }

  int get _currentIndex => _currentIndexCache;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this)..addListener(_onTabChanged);
    _rebuildAiStatuses();
    _acceptChapters();
    _preferences.addListener(_onPreferencesChanged);
    _bookmarkStore.changes.addListener(_reloadBookmarks);
    _replacementStore.addListener(_refreshTitles);
    widget.aiController.addListener(_onAiChanged);
    unawaited(_loadInitialSettings());
    unawaited(_reloadBookmarks());
    _positionCurrent();
  }

  void _rebuildAiStatuses() {
    if (widget.aiStatuses.isEmpty) {
      _aiStatusesById = const {};
      return;
    }
    final map = <String, List<AiChapterCheckStatus>>{};
    for (final status in widget.aiStatuses) {
      (map[status.chapterId] ??= []).add(status);
    }
    _aiStatusesById = map;
  }

  void _rebuildFilteredBookmarks() {
    final query = _query.toLowerCase();
    if (query.isEmpty) {
      _filteredBookmarks = _bookmarks;
      return;
    }
    _filteredBookmarks = _bookmarks
        .where(
          (bookmark) =>
              bookmark.title.toLowerCase().contains(query) ||
              bookmark.text.toLowerCase().contains(query) ||
              bookmark.note.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  void _syncCurrentFromWidget() {
    if (widget.currentIndex >= 0 && widget.currentIndex < _chapters.length) {
      _currentIndexCache = widget.currentIndex;
      _currentId = _chapters[widget.currentIndex].itemId;
    } else {
      _currentIndexCache = -1;
      _currentId = null;
    }
  }

  void _acceptChapters() {
    _chapters = List.of(widget.chapters);
    _reverseToc = widget.reverseToc;
    _syncCurrentFromWidget();
    _rebuildRows();
  }

  @override
  void didUpdateWidget(ReaderDirectorySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.aiController != widget.aiController) {
      oldWidget.aiController.removeListener(_onAiChanged);
      widget.aiController.addListener(_onAiChanged);
    }
    if (oldWidget.aiStatuses != widget.aiStatuses) {
      _rebuildAiStatuses();
    }
    if (oldWidget.bookmarkStore != widget.bookmarkStore) {
      (oldWidget.bookmarkStore ?? ReaderBookmarkStore.instance).changes
          .removeListener(_reloadBookmarks);
      _bookmarkStore.changes.addListener(_reloadBookmarks);
      unawaited(_reloadBookmarks());
    }
    if (oldWidget.replacementStore != widget.replacementStore) {
      (oldWidget.replacementStore ?? TextReplacementStore.instance)
          .removeListener(_refreshTitles);
      _replacementStore.addListener(_refreshTitles);
      unawaited(_loadReplacements());
    }
    if (oldWidget.replacementEngine != widget.replacementEngine) {
      _refreshTitles();
    }
    final bookChanged = oldWidget.bookId != widget.bookId;
    final chaptersChanged = oldWidget.chapters != widget.chapters;
    final reverseChanged = oldWidget.reverseToc != widget.reverseToc;
    final indexChanged = oldWidget.currentIndex != widget.currentIndex;
    if (bookChanged || chaptersChanged || reverseChanged) {
      if (chaptersChanged) _wordCounts.clear();
      if (bookChanged) {
        _collapsedVolumes.clear();
        _expandedEpubNodes.clear();
        _showEpubNavigation = false;
        _titles = const {};
        _wordCounts.clear();
        unawaited(_reloadBookmarks());
      }
      _acceptChapters();
      _rowExtent = _computeRowExtent(MediaQuery.textScalerOf(context));
      if (bookChanged || chaptersChanged) _refreshTitles();
      _positionCurrent();
    } else if (indexChanged) {
      _syncCurrentFromWidget();
      _positionCurrent();
    }
    if (oldWidget.aiStatuses != widget.aiStatuses ||
        oldWidget.menuSettings != widget.menuSettings) {
      _rowExtent = _computeRowExtent(MediaQuery.textScalerOf(context));
    }
    if (oldWidget.cachedWordCount != widget.cachedWordCount ||
        !setEquals(oldWidget.cachedIds, widget.cachedIds)) {
      _wordCounts.clear();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final oldExtent = _rowExtent;
    final oldOffset = _chapterScroll.hasClients ? _chapterScroll.offset : null;
    final scaler = MediaQuery.textScalerOf(context);
    // Uniform row height keeps current positioning and fast scrolling exact.
    _rowExtent = _computeRowExtent(scaler);
    if (oldOffset == null) {
      _positionCurrent();
    } else if (_rowExtent != oldExtent) {
      _scheduleScroll(
        (oldOffset / oldExtent).floor() * _rowExtent +
            math.min(oldOffset % oldExtent, _rowExtent - 1),
      );
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _replacementCancellation?.cancel();
    _preferences.removeListener(_onPreferencesChanged);
    _bookmarkStore.changes.removeListener(_reloadBookmarks);
    _replacementStore.removeListener(_refreshTitles);
    widget.aiController.removeListener(_onAiChanged);
    _tabs.dispose();
    _chapterScroll.dispose();
    _bookmarkScroll.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadInitialSettings() async {
    _initializingSettings = true;
    var preferencesOk = true;
    var replacementsOk = true;
    try {
      await Future.wait([
        _preferences.load().catchError((Object _) {
          preferencesOk = false;
        }),
        _replacementStore.load().catchError((Object _) {
          replacementsOk = false;
        }),
      ]);
    } finally {
      _initializingSettings = false;
    }
    if (!mounted) return;
    if (!preferencesOk) _message('无法读取目录设置，请重新打开目录后重试');
    if (!replacementsOk) _message('无法读取替换规则，目录保留原始标题');
    _lastUseReplace = _preferences.useReplace;
    if (preferencesOk) {
      setState(() => _preferencesReady = true);
    }
    if (_preferences.useReplace && replacementsOk) _refreshTitles();
  }

  Future<void> _loadReplacements() async {
    try {
      await _replacementStore.load();
      if (mounted) _refreshTitles();
    } catch (_) {
      _message('无法读取替换规则，目录保留原始标题');
    }
  }

  void _onPreferencesChanged() {
    if (!mounted || _initializingSettings) return;
    final replaceChanged = _lastUseReplace != _preferences.useReplace;
    _lastUseReplace = _preferences.useReplace;
    setState(() {});
    if (replaceChanged) _refreshTitles();
  }

  void _onAiChanged() {
    if (mounted) setState(() {});
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _reloadBookmarks() async {
    final revision = ++_bookmarkRevision;
    try {
      final bookmarks = await _bookmarkStore.loadBook(widget.bookId);
      if (!mounted || revision != _bookmarkRevision) return;
      setState(() {
        _bookmarks = bookmarks;
        _rebuildFilteredBookmarks();
        _bookmarkError = null;
      });
    } catch (_) {
      if (!mounted || revision != _bookmarkRevision) return;
      setState(() => _bookmarkError = '无法读取书签');
    }
  }

  void _refreshTitles() {
    final revision = ++_titleRevision;
    _replacementCancellation?.cancel();
    _replacementCancellation = null;
    if (!mounted) return;
    setState(() {
      _titles = const {};
      _rebuildRows();
    });
    if (!_preferences.useReplace) return;
    final snapshot = _replacementStore.snapshot;
    final bookContext = TextReplacementContext(
      bookId: widget.bookId,
      bookTitle: widget.title,
      bookAuthor: widget.author,
    );
    if (!snapshot.active ||
        snapshot
            .matchingRules(
              target: TextReplacementTarget.title,
              context: bookContext,
            )
            .isEmpty) {
      return;
    }
    final cancellation = TextReplacementCancellation();
    _replacementCancellation = cancellation;
    unawaited(_replaceTitles(revision, snapshot, bookContext, cancellation));
  }

  Future<void> _replaceTitles(
    int revision,
    TextReplacementSnapshot snapshot,
    TextReplacementContext bookContext,
    TextReplacementCancellation cancellation,
  ) async {
    final chapters = List.of(_chapters);
    final titles = <String, String>{};
    for (var start = 0; start < chapters.length; start += 200) {
      if (!mounted || revision != _titleRevision || cancellation.cancelled) {
        return;
      }
      final batch = chapters.sublist(
        start,
        math.min(start + 200, chapters.length),
      );
      try {
        final result = await _replacementEngine.transform(
          source: ChapterContent(
            blocks: [
              for (final chapter in batch) ChapterParagraph(chapter.title),
            ],
          ),
          // Every block in this batch is a chapter title; execute rules with
          // `scopeTitle == true` scoped to this book.
          chapterTitle: '',
          snapshot: snapshot,
          cancellation: cancellation,
          context: bookContext,
          target: TextReplacementTarget.title,
          includeTitle: false,
        );
        if (!mounted || revision != _titleRevision || cancellation.cancelled) {
          return;
        }
        if (result.error == null) {
          for (var i = 0; i < batch.length; i++) {
            final block = result.content.blocks[i];
            if (block is ChapterParagraph) titles[batch[i].itemId] = block.text;
          }
        }
      } catch (_) {
        // Timeouts and invalid rules retain the original source title.
      }
      if (!mounted || revision != _titleRevision) return;
      setState(() {
        _titles = Map.of(titles);
        if (_query.isNotEmpty) _rebuildRows();
      });
      await Future<void>.delayed(Duration.zero);
    }
  }

  String _title(Chapter chapter) => _titles[chapter.itemId] ?? chapter.title;

  void _rebuildRows() {
    final source = _reverseToc ? _chapters.reversed : _chapters;
    final sourceRows = <_TocRow>[];
    String? previousVolume;
    String? volumeKey;
    final query = _query.toLowerCase();
    var index = _reverseToc ? _chapters.length - 1 : 0;
    final step = _reverseToc ? -1 : 1;
    var chapterCount = 0;
    for (final chapter in source) {
      final volume = chapter.volumeName.trim();
      if (volume != previousVolume) {
        volumeKey = volume.isEmpty ? null : 'volume:${chapter.itemId}';
        if (volumeKey != null) {
          sourceRows.add(_TocRow.volume(volumeKey, volume, index));
        }
        previousVolume = volume;
      }
      if (query.isNotEmpty) {
        if (_title(chapter).toLowerCase().contains(query) ||
            chapter.title.toLowerCase().contains(query) ||
            volume.toLowerCase().contains(query) ||
            '${index + 1}'.contains(query)) {
          sourceRows.add(_TocRow.chapter(index, volumeKey));
          chapterCount++;
        }
      } else if (!_collapsedVolumes.contains(volumeKey)) {
        sourceRows.add(_TocRow.chapter(index, volumeKey));
        chapterCount++;
      }
      index += step;
    }
    // Resolve membership before reversal: reverse reading order leaves a volume
    // header after its children, matching TocCatalogRows.
    Iterable<_TocRow> rows = sourceRows;
    if (_query.isNotEmpty) rows = rows.where((row) => !row.isVolume);
    if (_reverseToc != _descending) rows = rows.toList().reversed;
    _rows = rows.toList(growable: false);
    _chapterRowCount = chapterCount;
    _rowAnchors = [for (final row in _rows) row.index];
  }

  void _applyQuery(String value) {
    _searchDebounce?.cancel();
    setState(() {
      _query = value.trim();
      _rebuildRows();
      _rebuildFilteredBookmarks();
    });
    if (_query.isEmpty) {
      _positionCurrent();
    } else {
      _scheduleScroll(0);
      if (_bookmarkScroll.hasClients) _bookmarkScroll.jumpTo(0);
    }
  }

  List<_EpubNavigationRow> _buildEpubNavigationRows() {
    final rows = <_EpubNavigationRow>[];
    final query = _query.toLowerCase();
    void append(
      List<ReaderEpubNavigationNode> nodes,
      int depth,
      String parentKey,
    ) {
      for (var index = 0; index < nodes.length; index++) {
        final node = nodes[index];
        final keyPath = parentKey.isEmpty ? '$index' : '$parentKey/$index';
        if (query.isEmpty || node.label.toLowerCase().contains(query)) {
          rows.add(
            _EpubNavigationRow(node: node, depth: depth, keyPath: keyPath),
          );
        }
        if (node.children.isNotEmpty &&
            (query.isNotEmpty || _expandedEpubNodes.contains(keyPath))) {
          append(node.children, depth + 1, keyPath);
        }
      }
    }

    append(widget.epubNavigation, 0, '');
    return rows;
  }

  void _toggleEpubNavigationMode() {
    setState(() {
      _showEpubNavigation = !_showEpubNavigation;
      _expandedEpubNodes.clear();
    });
    if (_query.isNotEmpty) {
      _searchController.clear();
      _applyQuery('');
    }
    _scheduleScroll(0);
  }

  void _toggleEpubNavigationNode(_EpubNavigationRow row) {
    setState(() {
      if (!_expandedEpubNodes.add(row.keyPath)) {
        _expandedEpubNodes.remove(row.keyPath);
      }
    });
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 160), () {
      if (mounted) _applyQuery(value);
    });
  }

  void _toggleSearch() {
    setState(() => _searchOpen = !_searchOpen);
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchOpen) _searchFocus.requestFocus();
      });
    } else {
      _searchFocus.unfocus();
      _searchController.clear();
      _applyQuery('');
    }
  }

  void _scheduleScroll(double offset) {
    final revision = ++_scrollRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          revision != _scrollRevision ||
          !_chapterScroll.hasClients) {
        return;
      }
      _chapterScroll.jumpTo(
        offset.clamp(0.0, _chapterScroll.position.maxScrollExtent),
      );
    });
  }

  void _positionCurrent() {
    if (_query.isNotEmpty) return;
    final current = _currentIndex;
    if (current < 0) return;
    final source = _reverseToc ? _chapters.reversed : _chapters;
    String? volume;
    String? previous;
    for (final item in source) {
      if (item.volumeName.trim() != previous) {
        previous = item.volumeName.trim();
        volume = previous.isEmpty ? null : 'volume:${item.itemId}';
      }
      if (item.itemId == _currentId) break;
    }
    if (_collapsedVolumes.remove(volume)) _rebuildRows();
    final position = _rows.indexWhere(
      (row) => !row.isVolume && row.index == current,
    );
    _scheduleScroll(math.max(0, position - 1) * _rowExtent);
  }

  void _toggleVolume(_TocRow row) {
    final oldOffset = _chapterScroll.hasClients ? _chapterScroll.offset : 0.0;
    final anchorIndex = (oldOffset / _rowExtent).floor();
    final anchor = _rows.isEmpty
        ? null
        : _rows[anchorIndex.clamp(0, _rows.length - 1)];
    setState(() {
      if (!_collapsedVolumes.add(row.key)) _collapsedVolumes.remove(row.key);
      _rebuildRows();
    });
    var position = anchor == null
        ? -1
        : _rows.indexWhere(
            (item) =>
                item.isVolume == anchor.isVolume &&
                (item.isVolume
                    ? item.key == anchor.key
                    : item.index == anchor.index),
          );
    final retained = position >= 0;
    if (position < 0) {
      position = _rows.indexWhere((item) => item.key == row.key);
    }
    _scheduleScroll(
      math.max(0, position) * _rowExtent +
          (retained ? oldOffset % _rowExtent : 0),
    );
  }

  Future<void> _reverseReadingOrder() async {
    final callback = widget.onReverseToc;
    if (_reversing || callback == null) return;
    final next = !_reverseToc;
    final currentId = _currentId;
    setState(() => _reversing = true);
    try {
      await callback(next);
      if (!mounted) return;
      setState(() {
        // Embedded parents may already have supplied the updated list. Pushed
        // routes retain their widget, so update their local projection here.
        if (_reverseToc != next) _chapters = _chapters.reversed.toList();
        _reverseToc = next;
        _currentId = currentId;
        _currentIndexCache = currentId == null
            ? -1
            : _chapters.indexWhere((chapter) => chapter.itemId == currentId);
        _rebuildRows();
      });
      _positionCurrent();
    } catch (error) {
      if (mounted) {
        final actual = ReaderChapterOrder.instance.isReversed(widget.bookId);
        if (_reverseToc != actual) {
          setState(() {
            _chapters = _chapters.reversed.toList();
            _reverseToc = actual;
            _currentId = currentId;
            _currentIndexCache = currentId == null
                ? -1
                : _chapters.indexWhere(
                    (chapter) => chapter.itemId == currentId,
                  );
            _rebuildRows();
          });
          _positionCurrent();
        }
      }
      _message('目录反序失败：$error');
    } finally {
      if (mounted) setState(() => _reversing = false);
    }
  }

  Future<void> _onMenu(_TocMenu action) async {
    try {
      switch (action) {
        case _TocMenu.reverse:
          await _reverseReadingOrder();
        case _TocMenu.replace:
          await _preferences.setUseReplace(!_preferences.useReplace);
        case _TocMenu.wordCount:
          await _preferences.setLoadWordCount(!_preferences.loadWordCount);
        case _TocMenu.resplitTxt:
          if (!widget.embedded && mounted) {
            Navigator.of(context).pop();
          }
          widget.onResplitToc?.call();
        case _TocMenu.originalTxt:
          await _exportImportedOriginal();
        case _TocMenu.json:
          await _exportBookmarks(markdown: false);
        case _TocMenu.markdown:
          await _exportBookmarks(markdown: true);
      }
    } catch (error) {
      _message('目录操作失败：$error');
    }
  }

  Future<void> _exportImportedOriginal() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final original = await ImportedBookStore.instance
          .readTxtOriginalForExport(widget.bookId);
      final title = widget.title.isEmpty ? widget.bookId : widget.title;
      final target = await const PlatformTxtSink().saveBytes(
        fileName: exportFileName('$title-原文'),
        bytes: original.bytes,
      );
      _message(
        original.isExactBytes
            ? '已导出原始 TXT 字节：${target.path}'
            : '旧书未保留原始字节，已从可读原文重建 UTF-8 文件：${target.path}',
      );
    } on ExportWriteException catch (error) {
      _message(error.cancelled ? '已取消导出' : '导出失败：${error.message}');
    } catch (error) {
      _message('原文导出失败：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _close() {
    if (widget.onClose case final close?) {
      close();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _selectChapter(int index) {
    final callback = widget.onChapterSelected;
    if (callback != null) {
      callback(_chapters[index].itemId);
    } else {
      Navigator.of(context).pop(index);
    }
  }

  void _selectBookmark(ReaderBookmark bookmark) {
    final callback = widget.onBookmarkSelected;
    if (callback != null) {
      callback(bookmark);
    } else if (widget.onChapterSelected != null) {
      widget.onChapterSelected!(bookmark.chapterId);
    } else {
      final index = _chapters.indexWhere(
        (item) => item.itemId == bookmark.chapterId,
      );
      if (index >= 0) Navigator.of(context).pop(index);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showTitle(String title) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('章节标题'),
      content: SelectableText(title),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = _TocPalette.resolve(context, _preset);
    final theme = _preset.theme(Theme.of(context));
    final drawerCustomized =
        ThemeContainerSurface.activeSpecOf(
          context,
          'drawer',
          enabled: !_preset.isEink,
        ) !=
        null;
    final content = Theme(
      data: theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(
          primary: palette.accent,
          onSurface: palette.ink,
          surface: palette.surface,
        ),
      ),
      child: Material(
        color: drawerCustomized ? Colors.transparent : palette.canvas,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxHeight < 400 || constraints.maxWidth < 340;
            final hideIdentity = _compactSide || constraints.maxHeight < 260;
            final hideSummary = constraints.maxHeight < 180;
            final useCards = !widget.embedded && !palette.isArchive && !_dense;
            final cardShape = useCards
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(palette.cardRadius),
                    side: BorderSide(
                      color: palette.line,
                      width: palette.eink ? 1 : 0.6,
                    ),
                  )
                : const RoundedRectangleBorder();
            final wrapHeaderCard = useCards && (!hideIdentity || !compact);
            return Column(
              children: [
                _topBar(palette),
                Padding(
                  padding: useCards
                      ? const EdgeInsets.fromLTRB(16, 4, 16, 0)
                      : EdgeInsets.zero,
                  child: Material(
                    color: wrapHeaderCard
                        ? palette.surface
                        : Colors.transparent,
                    clipBehavior: wrapHeaderCard ? Clip.antiAlias : Clip.none,
                    shape: wrapHeaderCard
                        ? cardShape
                        : const RoundedRectangleBorder(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!hideIdentity) _bookIdentity(palette, compact),
                        Padding(
                          padding: wrapHeaderCard
                              ? EdgeInsets.fromLTRB(
                                  14,
                                  hideIdentity ? 10 : 0,
                                  14,
                                  12,
                                )
                              : useCards
                              ? EdgeInsets.zero
                              : EdgeInsets.fromLTRB(
                                  widget.embedded ? 12 : 16,
                                  hideIdentity ? 6 : 0,
                                  widget.embedded ? 12 : 16,
                                  8,
                                ),
                          child: _tabBar(palette),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: useCards ? 10 : 0),
                Expanded(
                  child: Padding(
                    padding: useCards
                        ? const EdgeInsets.fromLTRB(16, 0, 16, 12)
                        : EdgeInsets.zero,
                    child: Material(
                      color: useCards ? palette.surface : Colors.transparent,
                      clipBehavior: useCards ? Clip.antiAlias : Clip.none,
                      shape: cardShape,
                      child: Column(
                        children: [
                          if (!hideSummary) _summary(palette, inCard: useCards),
                          Expanded(
                            child: TabBarView(
                              controller: _tabs,
                              children: [
                                _chapterPage(palette),
                                _bookmarkPage(palette, inCard: useCards),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    return widget.embedded
        ? content
        : Scaffold(
            key: _compactSide
                ? const ValueKey('reader-directory-compact-side')
                : null,
            backgroundColor: palette.canvas,
            body: ThemeBackdrop(
              child: ThemeContainerSurface(
                slot: 'drawer',
                enabled: !_preset.isEink,
                surfaceColor: palette.canvas,
                child: SafeArea(child: content),
              ),
            ),
          );
  }

  Widget _topBar(_TocPalette palette) => SizedBox(
    height: 52,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: widget.embedded ? 4 : 8),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: _close,
            style: IconButton.styleFrom(
              foregroundColor: palette.ink,
              fixedSize: const Size(40, 40),
              minimumSize: const Size(40, 40),
              padding: EdgeInsets.zero,
            ),
            icon: const Icon(LucideIcons.chevron_left, size: 20),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _searchOpen
                ? Container(
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(
                        palette.controlRadius,
                      ),
                      border: Border.all(
                        color: palette.line,
                        width: palette.eink ? 1 : 0.6,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: TextField(
                      key: const ValueKey('reader-chapter-search'),
                      controller: _searchController,
                      focusNode: _searchFocus,
                      style: TextStyle(fontSize: 14, color: palette.ink),
                      decoration: InputDecoration(
                        hintText: _tabs.index == 1
                            ? '搜索书签'
                            : _showEpubNavigation
                            ? '搜索原书目录'
                            : '搜索章节、卷名或章序',
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                        hintStyle: TextStyle(
                          fontSize: 13.5,
                          color: palette.muted,
                        ),
                      ),
                      onChanged: _onSearchChanged,
                      onSubmitted: _applyQuery,
                    ),
                  )
                : Text(
                    _showEpubNavigation ? '原书目录' : '目录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
          ),
          ?widget.dockPin,
          IconButton(
            tooltip: _searchOpen ? '关闭搜索' : '搜索',
            onPressed: _toggleSearch,
            style: IconButton.styleFrom(
              foregroundColor: palette.ink,
              fixedSize: const Size(40, 40),
              minimumSize: const Size(40, 40),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(
              _searchOpen ? Icons.close : LucideIcons.search,
              size: 19,
            ),
          ),
          if (!_searchOpen && !_showEpubNavigation) _menu(palette),
        ],
      ),
    ),
  );

  Widget _menu(_TocPalette palette) {
    final activeIcon = menuForeground(
      palette.accent,
      palette.surface,
      palette.ink,
      minimum: 3,
    );

    PopupMenuItem<_TocMenu> item(
      _TocMenu action,
      IconData icon,
      String label, {
      Key? key,
      bool enabled = true,
      bool? toggled,
    }) {
      final active = toggled == true;
      final highlighted = active && enabled;
      final foreground = enabled ? palette.ink : palette.muted;
      return PopupMenuItem<_TocMenu>(
        key: key,
        value: action,
        enabled: enabled,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Semantics(
          toggled: toggled,
          child: Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: highlighted ? activeIcon : foreground,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: foreground,
                  ),
                ),
              ),
              if (toggled != null) ...[
                const SizedBox(width: 8),
                Icon(
                  active ? Icons.toggle_on_rounded : Icons.toggle_off_rounded,
                  size: 34,
                  color: highlighted ? activeIcon : palette.muted,
                ),
              ],
            ],
          ),
        ),
      );
    }

    return AppPopupMenuButton<_TocMenu>(
      tooltip: '目录菜单',
      padding: EdgeInsets.zero,
      width: (112 + 6 * MediaQuery.textScalerOf(context).scale(14)).clamp(
        196.0,
        280.0,
      ),
      eink: palette.eink,
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(palette.isArchive ? 6 : 16),
        side: BorderSide(color: palette.line, width: palette.eink ? 1 : 0.6),
      ),
      icon: Icon(LucideIcons.ellipsis_vertical, size: 19, color: palette.ink),
      onSelected: _onMenu,
      itemBuilder: (context) => _tabs.index == 1
          ? [
              item(
                _TocMenu.json,
                LucideIcons.braces,
                '导出书签 JSON',
                enabled: !_exporting,
              ),
              item(
                _TocMenu.markdown,
                LucideIcons.file_text,
                '导出书签 Markdown',
                enabled: !_exporting,
              ),
            ]
          : [
              item(
                _TocMenu.reverse,
                LucideIcons.arrow_up_down,
                _reversing ? '正在调整目录…' : '目录反序',
                toggled: _reverseToc,
                enabled: !_reversing && widget.onReverseToc != null,
              ),
              item(
                _TocMenu.replace,
                LucideIcons.replace,
                '使用替换规则',
                toggled: _preferences.useReplace,
                enabled: _preferencesReady,
              ),
              item(
                _TocMenu.wordCount,
                LucideIcons.hash,
                '显示字数',
                toggled: _preferences.loadWordCount,
                enabled: _preferencesReady,
              ),
              if (widget.onResplitToc != null || widget.canExportOriginalTxt)
                PopupMenuDivider(
                  height: 8,
                  indent: 14,
                  endIndent: 14,
                  color: palette.line,
                ),
              if (widget.onResplitToc != null)
                item(
                  _TocMenu.resplitTxt,
                  LucideIcons.scissors,
                  'TXT 目录规则与重切',
                  key: const ValueKey('toc-menu-resplit-txt'),
                ),
              if (widget.canExportOriginalTxt)
                item(
                  _TocMenu.originalTxt,
                  LucideIcons.file_down,
                  '导出导入时原文',
                  key: const ValueKey('toc-menu-export-original-txt'),
                  enabled: !_exporting,
                ),
            ],
    );
  }

  Widget _bookIdentity(_TocPalette palette, bool compact) {
    final title = widget.title.isEmpty ? '当前书籍' : widget.title;
    final book = MediaItem(
      id: widget.bookId,
      title: title,
      cover: widget.cover,
      author: widget.author,
      badge: '',
      ep: '',
      kind: 'book',
    );
    final number = _currentIndex < 0 ? 0 : _currentIndex + 1;
    final fraction = _chapters.isEmpty
        ? 0.0
        : (number / _chapters.length).clamp(0.0, 1.0);
    final horizontal = widget.embedded
        ? 12.0
        : palette.isArchive
        ? 16.0
        : 14.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        compact ? 6 : 12,
        horizontal,
        compact ? 6 : 12,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Semantics(
            label: '$title 封面',
            image: true,
            child: ExcludeSemantics(
              child: ShelfCoverImage(
                item: book,
                width: compact ? 28 : 44,
                height: compact ? 38 : 58,
                radius: compact ? 4 : palette.coverRadius,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: compact
                ? Text(
                    widget.author.isEmpty ? title : '$title · ${widget.author}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                          color: palette.ink,
                        ),
                      ),
                      if (widget.author.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          widget.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.3,
                            color: palette.muted,
                          ),
                        ),
                      ],
                      if (_chapters.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(
                            palette.isArchive ? 1 : 2,
                          ),
                          child: LinearProgressIndicator(
                            value: fraction,
                            minHeight: palette.eink ? 3 : 2.5,
                            backgroundColor: palette.eink
                                ? palette.line.withValues(alpha: 0.25)
                                : palette.soft,
                            valueColor: AlwaysStoppedAnimation(palette.accent),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _tabBar(_TocPalette palette) {
    final outerRadius = palette.controlRadius;
    final innerRadius = math.max(2.0, outerRadius - 3.0);
    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.eink ? Colors.white : palette.soft,
        borderRadius: BorderRadius.circular(outerRadius),
        border: palette.eink
            ? Border.all(color: Colors.black, width: 0.8)
            : palette.isArchive
            ? Border.all(color: palette.line, width: 0.6)
            : null,
      ),
      child: TabBar(
        controller: _tabs,
        labelColor: palette.eink ? Colors.white : palette.ink,
        unselectedLabelColor: palette.muted,
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w400,
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        dividerHeight: 0,
        splashBorderRadius: BorderRadius.circular(innerRadius),
        indicator: BoxDecoration(
          color: palette.eink ? Colors.black : palette.surface,
          borderRadius: BorderRadius.circular(innerRadius),
          border: palette.eink
              ? null
              : Border.all(color: palette.line, width: 0.6),
        ),
        tabs: const [
          Tab(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(LucideIcons.list, size: 15),
                SizedBox(width: 6),
                Text('章节'),
              ],
            ),
          ),
          Tab(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(LucideIcons.bookmark, size: 15),
                SizedBox(width: 6),
                Text('书签'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _summary(_TocPalette palette, {required bool inCard}) {
    final bookmarkTab = _tabs.index == 1;
    final number = _currentIndex < 0 ? 0 : _currentIndex + 1;
    final progress = _chapters.isEmpty ? 0.0 : number / _chapters.length * 100;
    final label = bookmarkTab
        ? '${_query.isEmpty ? '共' : '找到'} ${_filteredBookmarks.length} 个书签'
        : _showEpubNavigation
        ? '原书目录'
        : _query.isNotEmpty
        ? '找到 $_chapterRowCount 章'
        : '已读 $number / ${_chapters.length} 章 · ${progress.toStringAsFixed(1)}%';
    final horizontal = widget.embedded ? 12.0 : 16.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!inCard)
          Divider(
            height: 1,
            thickness: palette.eink ? 0.8 : 0.6,
            color: palette.line,
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(horizontal, 2, horizontal - 6, 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: palette.muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (!bookmarkTab && widget.epubNavigation.isNotEmpty)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    foregroundColor: palette.ink,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _toggleEpubNavigationMode,
                  icon: Icon(
                    _showEpubNavigation
                        ? LucideIcons.list
                        : LucideIcons.book_open,
                    size: 14,
                    color: palette.muted,
                  ),
                  label: Text(
                    _showEpubNavigation ? '章节目录' : '原书目录',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                ),
              if (!bookmarkTab && !_showEpubNavigation)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    foregroundColor: palette.ink,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    setState(() {
                      _descending = !_descending;
                      _rebuildRows();
                    });
                    _positionCurrent();
                  },
                  icon: Icon(
                    _descending ? LucideIcons.arrow_down : LucideIcons.arrow_up,
                    size: 14,
                    color: palette.muted,
                  ),
                  label: Text(
                    _descending ? '降序' : '升序',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                ),
              if (bookmarkTab && widget.onBrowseUnderlines != null)
                TextButton.icon(
                  onPressed: widget.onBrowseUnderlines,
                  icon: Icon(
                    LucideIcons.underline,
                    size: 14,
                    color: palette.muted,
                  ),
                  label: Text(
                    '全书划线',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    foregroundColor: palette.ink,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
            ],
          ),
        ),
        Divider(
          height: 1,
          thickness: palette.eink ? 0.8 : 0.6,
          indent: inCard ? 16 : 0,
          endIndent: inCard ? 16 : 0,
          color: palette.line,
        ),
      ],
    );
  }

  Widget _chapterPage(_TocPalette palette) {
    if (_showEpubNavigation) {
      final rows = _buildEpubNavigationRows();
      if (rows.isEmpty) {
        return _empty(palette, _query.isEmpty ? '原书目录为空' : '没有匹配的目录项');
      }
      return ListView.builder(
        key: const ValueKey('reader-epub-navigation-scroll'),
        controller: _chapterScroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemExtent: _rowExtent,
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: rows.length,
        itemBuilder: (context, index) =>
            _epubNavigationRow(palette, rows[index]),
      );
    }
    if (_rows.isEmpty) {
      return _empty(palette, _chapters.isEmpty ? '暂无章节' : '没有匹配的章节');
    }
    return ReaderDirectoryFastScroll(
      controller: _chapterScroll,
      chapters: _chapters,
      indexes: _rowAnchors,
      preset: _preset,
      child: ListView.builder(
        key: const ValueKey('reader-directory-scroll'),
        controller: _chapterScroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemExtent: _rowExtent,
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: _rows.length,
        itemBuilder: (context, index) => _rows[index].isVolume
            ? _volumeRow(palette, _rows[index])
            : _chapterRow(palette, _rows[index].index),
      ),
    );
  }

  Widget _epubNavigationRow(_TocPalette palette, _EpubNavigationRow row) {
    final node = row.node;
    final current = node.chapterId != null && node.chapterId == _currentId;
    final expanded = _expandedEpubNodes.contains(row.keyPath);
    final hasChildren = node.children.isNotEmpty;
    final horizontal = widget.embedded ? 12.0 : 16.0;
    final left = horizontal + math.min(row.depth, 8) * 16.0;
    final highlight = palette.eink
        ? Colors.transparent
        : palette.accent.withValues(alpha: palette.dark ? 0.16 : 0.08);
    return Semantics(
      key: ValueKey('reader-epub-navigation-${row.keyPath}'),
      selected: current,
      button: true,
      expanded: hasChildren ? expanded : null,
      child: InkWell(
        onTap: () {
          if (node.chapterId != null && node.sectionIndex != null) {
            widget.onEpubNavigationSelected?.call(node);
          } else if (hasChildren) {
            _toggleEpubNavigationNode(row);
          }
        },
        onLongPress: () => _showTitle(node.label),
        child: Container(
          padding: EdgeInsets.only(left: left, right: 16),
          decoration: BoxDecoration(
            color: current ? highlight : Colors.transparent,
            border: Border(
              bottom: BorderSide(
                color: palette.line,
                width: palette.eink ? 0.8 : 0.5,
              ),
            ),
          ),
          child: Row(
            children: [
              if (current)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: palette.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              Expanded(
                child: Text(
                  node.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: _dense ? 14 : 15,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                    color: current ? palette.accent : palette.ink,
                  ),
                ),
              ),
              if (hasChildren)
                IconButton(
                  tooltip: expanded ? '折叠目录' : '展开目录',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(
                    width: 36,
                    height: 36,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: () => _toggleEpubNavigationNode(row),
                  icon: Icon(
                    expanded ? Icons.expand_more : Icons.chevron_right,
                    size: 19,
                    color: palette.muted,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _volumeRow(_TocPalette palette, _TocRow row) {
    final collapsed = _collapsedVolumes.contains(row.key);
    final left = widget.embedded ? 12.0 : 16.0;
    return Semantics(
      expanded: !collapsed,
      button: true,
      child: InkWell(
        key: ValueKey(row.key),
        onTap: () => _toggleVolume(row),
        onLongPress: () => _showTitle(row.volume),
        child: Container(
          alignment: Alignment.centerLeft,
          padding: EdgeInsets.only(left: left, right: 28),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: _preset.textColor.withValues(alpha: .09),
                width: .5,
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(
                collapsed ? Icons.chevron_right : Icons.expand_more,
                size: 18,
                color: _preset.mutedTextColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  row.volume,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _preset.mutedTextColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  AiChapterCheckState? _statusFor(Chapter chapter) {
    final live = widget.aiController.statusFor(widget.bookId, chapter.itemId);
    if (live.running) return AiChapterCheckState.running;
    if (live.error != null) return AiChapterCheckState.failed;
    if (live.success || live.formal != null) return AiChapterCheckState.checked;
    final statuses = _aiStatusesById[chapter.itemId];
    if (statuses == null) return null;
    for (final status in statuses) {
      if (status.chapterVersion.isEmpty ||
          chapter.version.isEmpty ||
          status.chapterVersion == chapter.version) {
        return status.state == AiChapterCheckState.unchecked
            ? null
            : status.state;
      }
    }
    return null;
  }

  Widget _chapterRow(_TocPalette palette, int index) {
    final chapter = _chapters[index];
    final current = chapter.itemId == _currentId;
    final cached = widget.cachedIds.contains(chapter.itemId);
    final status = _statusFor(chapter);
    final titleColor = current
        ? palette.accent
        : cached || palette.eink
        ? palette.ink
        : palette.ink.withValues(alpha: palette.dark ? 0.72 : 0.76);
    final metaColor = current
        ? palette.accent
        : palette.eink
        ? palette.ink
        : palette.muted.withValues(alpha: 0.7);
    final tag = [
      if (chapter.tag.trim().isNotEmpty) chapter.tag.trim(),
      if (status != null)
        switch (status) {
          AiChapterCheckState.running => 'AI 校对中',
          AiChapterCheckState.checked => 'AI 已校验',
          AiChapterCheckState.failed => 'AI 校对失败',
          AiChapterCheckState.unchecked => '',
        },
    ].join(' · ');
    final left = widget.embedded ? 12.0 : 16.0;
    final highlightInset = widget.embedded ? 6.0 : 8.0;
    final highlightColor = palette.eink
        ? Colors.transparent
        : palette.accent.withValues(alpha: palette.dark ? 0.16 : 0.08);

    return Semantics(
      selected: current,
      button: true,
      child: InkWell(
        key: ValueKey('reader-directory-chapter-${chapter.itemId}'),
        onTap: () => _selectChapter(index),
        onLongPress: () => _showTitle(_title(chapter)),
        splashColor: palette.accent.withValues(alpha: 0.08),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (current)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: highlightInset,
                  vertical: _dense ? 2 : 3,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: highlightColor,
                    borderRadius: BorderRadius.circular(
                      palette.rowHighlightRadius,
                    ),
                    border: palette.eink
                        ? Border.all(color: Colors.black, width: 1)
                        : null,
                  ),
                ),
              ),
            Positioned.fill(
              child: Container(
                alignment: Alignment.centerLeft,
                margin: EdgeInsets.only(left: left, right: 20),
                padding: const EdgeInsets.only(right: 8),
                decoration: current || widget.embedded
                    ? null
                    : BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: palette.line,
                            width: palette.eink ? 0.8 : 0.5,
                          ),
                        ),
                      ),
                child: Row(
                  children: [
                    if (current && !widget.embedded) ...[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: palette.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _title(chapter),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: _dense ? 14 : 15,
                              height: 1.3,
                              fontWeight: current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: titleColor,
                            ),
                          ),
                          if (tag.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              tag,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.3,
                                color: palette.muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (_preferences.loadWordCount)
                      _wordCount(chapter, metaColor),
                    if (!cached)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Tooltip(
                          message: '未缓存',
                          child: Icon(
                            palette.style == AppThemeStyle.classic
                                ? Icons.cloud_outlined
                                : LucideIcons.cloud,
                            size: 14,
                            color: metaColor,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _wordCount(Chapter chapter, Color color) {
    Widget label(int? count) => count == null || count < 0
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text(
              '$count 字',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(fontSize: 12, color: color),
            ),
          );
    if (chapter.wordCount != null) return label(chapter.wordCount);
    final callback = widget.cachedWordCount;
    if (callback == null || !widget.cachedIds.contains(chapter.itemId)) {
      return const SizedBox.shrink();
    }
    final future = _wordCounts.putIfAbsent(chapter.itemId, () async {
      try {
        return await callback(chapter);
      } catch (_) {
        return null;
      }
    });
    return FutureBuilder<int?>(
      future: future,
      builder: (context, snapshot) => label(snapshot.data),
    );
  }

  Widget _empty(_TocPalette palette, String message) => Center(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13.5, color: palette.muted),
      ),
    ),
  );

  Widget _bookmarkPage(_TocPalette palette, {required bool inCard}) {
    if (_bookmarkError != null) {
      return Center(
        child: TextButton.icon(
          onPressed: _reloadBookmarks,
          icon: const Icon(LucideIcons.refresh_cw, size: 16),
          label: Text('$_bookmarkError，重试'),
        ),
      );
    }
    final bookmarks = _filteredBookmarks;
    if (bookmarks.isEmpty) {
      return _empty(palette, _query.isEmpty ? '暂无书签' : '没有匹配的书签');
    }
    final cardColor = inCard ? palette.soft : palette.surface;
    final cardRadius = palette.isArchive ? 4.0 : 14.0;
    return Scrollbar(
      controller: _bookmarkScroll,
      interactive: true,
      child: ListView.separated(
        controller: _bookmarkScroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        itemCount: bookmarks.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final bookmark = bookmarks[index];
          return Material(
            key: ValueKey(bookmark.key),
            color: palette.eink ? Colors.white : cardColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(cardRadius),
              side: palette.eink || !inCard
                  ? BorderSide(
                      color: palette.line,
                      width: palette.eink ? 1 : 0.6,
                    )
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _selectBookmark(bookmark),
              onLongPress: () => _bookmarkActions(palette, bookmark),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      bookmark.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                    if (bookmark.text.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        bookmark.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: palette.muted,
                        ),
                      ),
                    ],
                    if (bookmark.note.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        bookmark.note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: palette.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _bookmarkActions(
    _TocPalette palette,
    ReaderBookmark bookmark,
  ) async {
    final action = await showModalBottomSheet<_BookmarkAction>(
      context: context,
      backgroundColor: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(palette.isArchive ? 8 : 20),
        ),
      ),
      builder: (context) => RawSystemInsets(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(
                  LucideIcons.pencil,
                  size: 19,
                  color: palette.muted,
                ),
                title: const Text('编辑备注'),
                onTap: () => Navigator.pop(context, _BookmarkAction.edit),
              ),
              ListTile(
                leading: Icon(LucideIcons.copy, size: 19, color: palette.muted),
                title: const Text('复制书签'),
                onTap: () => Navigator.pop(context, _BookmarkAction.copy),
              ),
              ListTile(
                leading: Icon(
                  LucideIcons.trash,
                  size: 19,
                  color: palette.muted,
                ),
                title: const Text('删除书签'),
                onTap: () => Navigator.pop(context, _BookmarkAction.delete),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    try {
      switch (action) {
        case _BookmarkAction.edit:
          await _editBookmark(bookmark);
        case _BookmarkAction.delete:
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('删除书签'),
              content: Text('删除“${bookmark.title}”的这条书签？'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('删除'),
                ),
              ],
            ),
          );
          if (confirmed == true) await _bookmarkStore.remove(bookmark.key);
        case _BookmarkAction.copy:
          await Clipboard.setData(
            ClipboardData(
              text: [
                bookmark.title,
                if (bookmark.text.isNotEmpty) bookmark.text,
                if (bookmark.note.isNotEmpty) bookmark.note,
              ].join('\n\n'),
            ),
          );
          _message('书签已复制');
      }
    } catch (error) {
      _message('书签操作失败：$error');
    }
  }

  Future<void> _editBookmark(ReaderBookmark bookmark) async {
    final note = await showDialog<String>(
      context: context,
      builder: (context) => _BookmarkNoteDialog(note: bookmark.note),
    );
    if (note == null) return;
    await _bookmarkStore.add(
      ReaderBookmark(
        bookId: bookmark.bookId,
        chapterId: bookmark.chapterId,
        title: bookmark.title,
        text: bookmark.text,
        sourceOffset: bookmark.sourceOffset,
        createdAt: bookmark.createdAt,
        note: note,
      ),
    );
  }

  Future<void> _exportBookmarks({required bool markdown}) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bookmarks = await _bookmarkStore.loadBook(widget.bookId);
      if (bookmarks.isEmpty) {
        _message('暂无书签可导出');
        return;
      }
      final title = widget.title.isEmpty ? widget.bookId : widget.title;
      final author = widget.author.trim();
      final heading = author.isEmpty ? title : '$title $author';
      final safeName = heading.replaceAll(
        RegExp(r'[<>:"/\\|?*\x00-\x1f]'),
        '_',
      );
      final String text;
      if (markdown) {
        final output = StringBuffer('## $heading\n\n');
        for (final bookmark in bookmarks) {
          output.writeln('#### ${bookmark.title}\n');
          if (bookmark.text.trim().isNotEmpty) {
            output.writeln('###### 原文\n${bookmark.text}\n');
          }
          if (bookmark.note.trim().isNotEmpty) {
            output.writeln('###### 备注\n${bookmark.note}\n');
          }
        }
        text = output.toString();
      } else {
        text = const JsonEncoder.withIndent(
          '  ',
        ).convert(bookmarks.map((item) => item.toMap()).toList());
      }
      final target = await const PlatformTxtSink().saveText(
        fileName: 'bookmark-$safeName.${markdown ? 'md' : 'json'}',
        text: text,
      );
      _message('书签已导出：${target.path}');
    } on ExportWriteException catch (error) {
      _message(error.cancelled ? '已取消导出' : '导出失败：${error.message}');
    } catch (error) {
      _message('导出失败：$error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }
}

class _TocPalette {
  const _TocPalette({
    required this.style,
    required this.canvas,
    required this.surface,
    required this.soft,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.line,
    required this.eink,
    required this.dark,
    this.packageRadius,
  });

  final AppThemeStyle style;
  final Color canvas;
  final Color surface;
  final Color soft;
  final Color ink;
  final Color muted;
  final Color accent;
  final Color line;
  final bool eink;
  final bool dark;

  bool get isArchive => style == AppThemeStyle.archive;
  final double? packageRadius;
  double get cardRadius => packageRadius ?? (isArchive ? 4 : 20);
  double get controlRadius => switch (style) {
    AppThemeStyle.minimal => 12,
    AppThemeStyle.classic => 20,
    AppThemeStyle.archive => 4,
    AppThemeStyle.study => 12,
  };
  double get coverRadius => isArchive ? 4 : 8;
  double get rowHighlightRadius => isArchive ? 4 : 10;

  factory _TocPalette.resolve(BuildContext context, ReaderThemePreset preset) {
    final appStyle = AppUiScope.of(context);
    final isDark = preset.isDark;
    if (preset.isEink) {
      return _TocPalette(
        style: appStyle,
        canvas: Colors.white,
        surface: Colors.white,
        soft: Colors.white,
        ink: Colors.black,
        muted: Colors.black,
        accent: Colors.black,
        line: Colors.black,
        eink: true,
        dark: false,
      );
    }
    final custom = preset.paletteOf(context).colors;
    if (custom != null) {
      return _TocPalette(
        style: appStyle,
        packageRadius: AppStyleTokens.of(context).panelRadius,
        canvas: custom.background,
        surface: custom.card,
        soft: Color.alphaBlend(custom.text.withValues(alpha: .05), custom.card),
        ink: custom.text,
        muted: custom.muted,
        accent: custom.accent,
        line: custom.line,
        eink: false,
        dark: isDark,
      );
    }
    // 标准浅色 / 标准夜间（含 OLED）直接联动当前应用主题色板；
    // 特色护眼纸色（青绿 / 纸张 / 雾蓝）保留纸色同时继承三套应用主题的结构与圆角。
    if (preset == ReaderThemePreset.light || preset == ReaderThemePreset.dark) {
      final home = HomePalette(
        isDark,
        eink: false,
        oled: preset.isOled,
        style: appStyle,
      );
      return _TocPalette(
        style: appStyle,
        canvas: home.canvas,
        surface: home.surface,
        soft: home.soft,
        ink: home.ink,
        muted: home.muted,
        accent: appStyle == AppThemeStyle.archive ? home.ink : home.accentText,
        line: home.line,
        eink: false,
        dark: isDark,
      );
    }
    return _TocPalette(
      style: appStyle,
      canvas: preset.paletteOf(context).backgroundColor,
      surface: preset.paletteOf(context).panelColor,
      soft: Color.alphaBlend(
        preset
            .paletteOf(context)
            .textColor
            .withValues(alpha: isDark ? 0.10 : 0.06),
        preset.paletteOf(context).backgroundColor,
      ),
      ink: preset.paletteOf(context).textColor,
      muted: preset.paletteOf(context).mutedTextColor,
      accent: appStyle == AppThemeStyle.archive
          ? preset.paletteOf(context).textColor
          : preset.paletteOf(context).accentColor,
      line: preset.paletteOf(context).textColor.withValues(alpha: 0.10),
      eink: false,
      dark: isDark,
    );
  }
}

class _BookmarkNoteDialog extends StatefulWidget {
  const _BookmarkNoteDialog({required this.note});
  final String note;

  @override
  State<_BookmarkNoteDialog> createState() => _BookmarkNoteDialogState();
}

class _BookmarkNoteDialogState extends State<_BookmarkNoteDialog> {
  late final _controller = TextEditingController(text: widget.note);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('编辑书签备注'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      minLines: 3,
      maxLines: 7,
      decoration: const InputDecoration(hintText: '添加备注'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('保存'),
      ),
    ],
  );
}
