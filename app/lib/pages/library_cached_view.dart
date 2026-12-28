import 'dart:async';
import 'dart:io';

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../services/book_export_service.dart';
import '../services/cached_library.dart';
import '../services/chapter_cache_store.dart';
import '../services/download_manager.dart';
import '../services/drama_feature_preferences.dart';
import '../services/library_store.dart';
import '../services/reader_chapter_order.dart';
import '../widgets/book_export_dialog.dart';
import '../widgets/cache/download_task_card.dart';
import '../widgets/home/home_design.dart';
import '../widgets/root_back_coordinator.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/shelf/shelf_cover_image.dart';
import '../widgets/shelf/shelf_empty.dart';
import '../widgets/shelf/shelf_kind_filter.dart';
import '../widgets/wenku/src/dock_layout.dart';
import 'audio_page.dart';
import 'cached_book_reader.dart';
import 'comic_reader_page.dart';
import 'player_page.dart';

class LibraryCachedView extends StatefulWidget {
  const LibraryCachedView({
    super.key,
    required this.library,
    this.downloadManager,
    this.active = true,
    this.onBrowse,
    this.readerStore,
    this.emptyBuilder,
  });
  final CachedLibrary library;
  final DownloadManager? downloadManager;
  final bool active;
  final VoidCallback? onBrowse;
  final ReaderStore? readerStore;
  final WidgetBuilder? emptyBuilder;

  @override
  State<LibraryCachedView> createState() => _LibraryCachedViewState();
}

class _LibraryCachedViewState extends State<LibraryCachedView>
    with WidgetsBindingObserver {
  late DownloadManager _downloads =
      widget.downloadManager ?? DownloadManager.fromLibrary(widget.library);
  CachedLibrarySnapshot? _snapshot;
  String? _kind;
  bool _failed = false;
  bool _refreshing = false;
  bool _pending = false;
  bool _opening = false;
  bool _clearing = false;
  bool _selecting = false;
  RootBackCoordinatorController? _backCoordinator;
  bool _selectionHandlesBack() => _selecting && _visible;
  final _selected = <String>{};

  bool _exportable(CachedContent entry) =>
      !_deleting.contains(entry.key) && entry.firstCachedIndex >= 0;

  void _endSelection() {
    _selecting = false;
    _selected.clear();
  }

  void _toggleSelection(CachedContent entry) {
    setState(() {
      _selecting = true;
      if (!_selected.add(entry.key)) _selected.remove(entry.key);
    });
  }

  final Set<String> _deleting = {};
  final Set<String> _busyTasks = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.library.changes.addListener(_changed);
    _downloads.changes.addListener(_downloadsChanged);
    _pending = true;
  }

  bool get _visible =>
      widget.active &&
      TickerMode.valuesOf(context).enabled &&
      (ModalRoute.isCurrentOf(context) ?? true);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final coordinator = RootBackCoordinator.maybeOf(context);
    if (!identical(coordinator, _backCoordinator)) {
      _backCoordinator?.removeBlocker(_selectionHandlesBack);
      _backCoordinator = coordinator;
      _backCoordinator?.addBlocker(_selectionHandlesBack);
    }
    if (_pending && _visible) unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant LibraryCachedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active || !identical(widget.library, oldWidget.library)) {
      _endSelection();
    }
    if (!identical(widget.library, oldWidget.library)) {
      oldWidget.library.changes.removeListener(_changed);
      widget.library.changes.addListener(_changed);
    }
    if (!identical(widget.downloadManager, oldWidget.downloadManager) ||
        (widget.downloadManager == null &&
            !identical(widget.library, oldWidget.library))) {
      _downloads.changes.removeListener(_downloadsChanged);
      _downloads =
          widget.downloadManager ?? DownloadManager.fromLibrary(widget.library);
      _downloads.changes.addListener(_downloadsChanged);
    }
    if (widget.active && !oldWidget.active) {
      _kind = null;
      unawaited(_reload());
    }
  }

  void _changed() {
    _pending = true;
    if (_visible && !_opening) unawaited(_reload());
  }

  void _downloadsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _backCoordinator?.removeBlocker(_selectionHandlesBack);
    widget.library.changes.removeListener(_changed);
    _downloads.changes.removeListener(_downloadsChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_reload());
  }

  Future<void> _reload() async {
    if (!_visible || _opening) {
      _pending = true;
      return;
    }
    if (_refreshing) {
      _pending = true;
      return;
    }
    _refreshing = true;
    do {
      _pending = false;
      try {
        final snapshot = await widget.library.load();
        if (mounted) {
          setState(() {
            _snapshot = snapshot;
            if (_selecting) {
              final available = snapshot.entries
                  .where(_exportable)
                  .map((e) => e.key)
                  .toSet();
              _selected.retainAll(available);
              if (available.isEmpty) _endSelection();
            }
            _failed = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _failed = true);
      }
    } while (mounted && _pending && _visible && !_opening);
    _refreshing = false;
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _runTaskAction(
    DownloadTaskItem task,
    Future<void> Function() action, {
    required String errorMessage,
    String? successMessage,
    bool reloadAfter = false,
  }) async {
    if (_busyTasks.contains(task.id)) return;
    setState(() => _busyTasks.add(task.id));
    try {
      await action();
      if (reloadAfter) await _reload();
      if (successMessage != null) _message(successMessage);
    } catch (_) {
      _message(errorMessage);
    } finally {
      if (mounted) setState(() => _busyTasks.remove(task.id));
    }
  }

  void _pauseTask(DownloadTaskItem task) {
    if (_busyTasks.contains(task.id)) return;
    _downloads.pause(task);
  }

  void _resumeTask(DownloadTaskItem task) {
    unawaited(
      _runTaskAction(
        task,
        () => _downloads.resume(task),
        errorMessage: '继续下载失败，请重试',
      ),
    );
  }

  void _retryTask(DownloadTaskItem task) {
    unawaited(
      _runTaskAction(
        task,
        () => _downloads.retry(task),
        errorMessage: '重试失败，请检查网络后再试',
      ),
    );
  }

  void _cancelTask(DownloadTaskItem task) {
    unawaited(
      _runTaskAction(
        task,
        () => _downloads.cancel(task),
        errorMessage: '取消下载失败，请重试',
        successMessage: '已取消《${task.title}》下载，已保存内容会保留',
        reloadAfter: true,
      ),
    );
  }

  void _dismissTask(DownloadTaskItem task) {
    if (_busyTasks.contains(task.id)) return;
    _downloads.dismiss(task);
  }

  String _tasksSummaryText(List<DownloadTaskItem> tasks) {
    final active = tasks.where((t) => t.isActive).length;
    final paused = tasks
        .where((t) => t.status == DownloadTaskStatus.paused)
        .length;
    final failed = tasks
        .where((t) => t.status == DownloadTaskStatus.failed)
        .length;
    final completed = tasks
        .where((t) => t.status == DownloadTaskStatus.completed)
        .length;
    final parts = <String>[
      if (active > 0) '进行中 $active',
      if (paused > 0) '已暂停 $paused',
      if (failed > 0) '失败 $failed',
      if (completed > 0) '已完成 $completed',
    ];
    return parts.join(' · ');
  }

  Future<void> _delete(CachedContent entry) async {
    if (_clearing || _deleting.contains(entry.key)) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除《${entry.item.title}》的缓存',
      message: entry.item.kind == 'book'
          ? '只清理缓存正文、插图和目录。${entry.pinned ? '其中包含你手动固定下载的章节，也会一并删除。' : ''}阅读历史、书架和导入原书会保留。'
          : '已下载的 ${entry.progress}会从设备删除，联网后可重新缓存。${entry.downloading ? '相关下载任务会先停止。' : ''}${entry.toneId == null ? '' : '只删除当前音色的音频，章节正文缓存不受影响。'}',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _deleting.add(entry.key));
    try {
      await widget.library.remove(entry);
      await _reload();
    } catch (_) {
      _message('清理失败，请重试');
    } finally {
      if (mounted) setState(() => _deleting.remove(entry.key));
    }
  }

  Future<void> _clearSelectedKind() async {
    final kind = _kind;
    if (kind == null || _clearing) return;
    final label = ShelfKindFilter.labels[kind] ?? '此类';
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '清空$label缓存',
      message: '删除当前类别的缓存文件与缓存目录；固定下载也会删除，相关进行中的任务会停止。书架、阅读进度和导入原书会保留。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _clearing = true);
    try {
      await widget.library.clearKind(kind);
      await _reload();
    } catch (_) {
      _message('清理失败，请重试');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _clearAll() async {
    if (_clearing) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '清空全部离线缓存',
      message: '删除小说、听书、短剧、漫剧和漫画缓存，包括固定下载；相关进行中的任务会停止。书架、阅读进度和导入原书会保留。',
      confirmLabel: '全部清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _clearing = true);
    try {
      await widget.library.clearAll();
      await _reload();
    } catch (_) {
      _message('清理失败，请重试');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _open(CachedContent previous) async {
    if (_opening || _deleting.contains(previous.key)) return;
    if (!DramaFeaturePreferences.allowsKind(previous.item.kind)) {
      _message(DramaFeaturePreferences.hiddenReason);
      return;
    }
    _opening = true;
    try {
      // Recheck on tap: another page or the OS may have removed the files.
      final latest = await widget.library.load();
      if (!mounted) return;
      setState(() => _snapshot = latest);
      final matches = latest.entries.where((e) => e.key == previous.key);
      if (matches.isEmpty) {
        _message('缓存已失效，请重新下载');
        return;
      }
      final entry = matches.first;
      final item = entry.item;
      if (!DramaFeaturePreferences.allowsKind(item.kind)) {
        _message(DramaFeaturePreferences.hiddenReason);
        return;
      }
      if (item.kind == 'manga') {
        if (entry.cachedIds.isEmpty) {
          _message('尚无完整缓存章节，请联网后重新下载');
          return;
        }
        final startIndex = entry.chapters.indexWhere(
          (chapter) => entry.cachedIds.contains(chapter.itemId),
        );
        if (startIndex < 0) {
          _message('缓存目录已失效，请联网后重新下载');
          return;
        }
        await Navigator.push<void>(
          context,
          MaterialPageRoute<void>(
            builder: (_) => ComicReaderPage(
              bookId: item.id,
              title: item.title,
              cover: item.cover,
              chapters: entry.chapters,
              startIndex: startIndex,
              shelfItem: item,
              downloads: widget.library.comics,
              offlineOnly: true,
            ),
          ),
        );
      } else if (item.kind == 'book') {
        final opened = await openCachedBook(
          context,
          book: CachedBook(
            id: item.id,
            title: item.title,
            cover: item.cover,
            chapters: entry.chapters,
          ),
          cache: widget.library.novels,
          readerStore: widget.readerStore,
          startAtFirstCachedChapter: true,
        );
        if (!opened) _message('缓存章节无法打开，请从目录选择已缓存章节');
      } else {
        var audioStartIndex = entry.firstCachedIndex;
        if (item.kind == 'audio') {
          await ReaderChapterOrder.instance.load();
          if (!mounted) return;
          final orderedIndex = ReaderChapterOrder.instance
              .firstMatchingSourceIndex(
                item.id,
                entry.chapters,
                (chapter) => entry.cachedIds.contains(chapter.itemId),
              );
          if (orderedIndex >= 0) audioStartIndex = orderedIndex;
        }
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => item.kind == 'audio'
                ? AudioPage(
                    bookId: item.id,
                    title: item.title,
                    cover: item.cover,
                    chapters: entry.chapters,
                    startIndex: audioStartIndex,
                    initialToneId: entry.toneId,
                    resumeSession: false,
                    historyStore: widget.readerStore,
                    downloadStore: widget.library.audio,
                    voicesLoader: () async => const [],
                    sourceLoaderToneId: entry.toneId,
                    sourceLoader: (id, {toneId}) async {
                      final chapter = await widget.library.audio.chapter(
                        id,
                        toneId: entry.toneId!,
                      );
                      if (chapter == null) throw StateError('该章节未缓存');
                      final stat = await File(chapter.filePath).stat();
                      if (stat.type != FileSystemEntityType.file ||
                          stat.size != chapter.bytes) {
                        throw StateError('该章节未缓存');
                      }
                      return chapter.toSource();
                    },
                  )
                : PlayerPage(
                    bookId: item.id,
                    title: item.title,
                    cover: item.cover,
                    kind: item.kind,
                    eps: entry.chapters,
                    startIndex: entry.firstCachedIndex,
                    shortSeries: true,
                    historyStore: widget.readerStore,
                    store: widget.library.videos,
                  ),
          ),
        );
      }
    } catch (_) {
      _message('无法打开缓存，请重试');
    } finally {
      _opening = false;
      if (mounted) await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final snapshot = _snapshot;
    final tasks = _downloads.tasks;
    final hasFinishedTasks = tasks.any((task) => task.isTerminal);
    final entries =
        snapshot?.entries
            .where((entry) => _kind == null || entry.item.kind == _kind)
            .toList() ??
        const <CachedContent>[];
    final cachedByKey = snapshot == null
        ? const <String, CachedContent>{}
        : {for (final entry in snapshot.entries) entry.key: entry};
    final groups = <({String kind, String label, List<CachedContent> items})>[
      if (snapshot != null)
        for (final group in ShelfKindFilter.labels.entries)
          if (group.key != null)
            (() {
              final items = entries
                  .where((e) => e.item.kind == group.key)
                  .toList(growable: false);
              return (kind: group.key!, label: group.value, items: items);
            })(),
    ].where((group) => group.items.isNotEmpty).toList(growable: false);

    final content = RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
        key: const PageStorageKey('library-cached-scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_failed)
            SliverToBoxAdapter(
              child: _buildRetryBanner(palette, '无法读取缓存，点击重试'),
            ),
          if (snapshot != null && snapshot.failedKinds.isNotEmpty)
            SliverToBoxAdapter(
              child: _buildRetryBanner(
                palette,
                '${snapshot.failedKinds.join('、')}缓存读取失败，点击重试',
              ),
            ),
          if (tasks.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                key: const ValueKey('download-tasks-section'),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      '下载任务',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _tasksSummaryText(tasks),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: palette.muted),
                      ),
                    ),
                    if (hasFinishedTasks)
                      _buildTextAction(
                        key: const ValueKey('download-tasks-clear-finished'),
                        label: '清除记录',
                        color: palette.muted,
                        onTap: _downloads.clearFinished,
                      ),
                  ],
                ),
              ),
            ),
            SliverList.builder(
              itemCount: tasks.length,
              itemBuilder: (context, index) {
                final task = tasks[index];
                final cachedEntry = cachedByKey[task.cachedContentKey];
                return DownloadTaskCard(
                  task: task,
                  busy: _busyTasks.contains(task.id) || _clearing,
                  onPause: task.canPause ? () => _pauseTask(task) : null,
                  onResume: task.canResume ? () => _resumeTask(task) : null,
                  onCancel: task.canCancel ? () => _cancelTask(task) : null,
                  onRetry: task.canRetry ? () => _retryTask(task) : null,
                  onOpen: cachedEntry == null
                      ? null
                      : () => unawaited(_open(cachedEntry)),
                  onDismiss: task.canDismiss ? () => _dismissTask(task) : null,
                );
              },
            ),
          ],
          if (snapshot == null)
            tasks.isEmpty
                ? SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: _failed
                          ? Text(
                              '离线缓存暂不可用',
                              style: TextStyle(color: palette.muted),
                            )
                          : const CircularProgressIndicator(),
                    ),
                  )
                : SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: _failed
                            ? Text(
                                '离线缓存暂不可用',
                                style: TextStyle(color: palette.muted),
                              )
                            : const CircularProgressIndicator(),
                      ),
                    ),
                  )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  tasks.isEmpty ? 10 : 8,
                  16,
                  10,
                ),
                child: _buildCacheHeaderCard(palette, snapshot),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              sliver: SliverToBoxAdapter(
                child: ShelfKindFilter(
                  selected: _kind,
                  includeHiddenKinds: true,
                  scrollable: true,
                  onChanged: (kind) => setState(() {
                    if (_kind != kind) _endSelection();
                    _kind = kind;
                  }),
                ),
              ),
            ),
            if (_kind != null && entries.isEmpty)
              tasks.isEmpty
                  ? SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Text(
                          '暂无已缓存的${ShelfKindFilter.labels[_kind]}',
                          style: TextStyle(fontSize: 13, color: palette.muted),
                        ),
                      ),
                    )
                  : SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
                        child: Center(
                          child: Text(
                            '暂无已缓存的${ShelfKindFilter.labels[_kind]}',
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ),
                    )
            else if (snapshot.entries.isEmpty &&
                !_failed &&
                snapshot.failedKinds.isEmpty)
              tasks.isEmpty
                  ? SliverFillRemaining(
                      hasScrollBody: false,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 72),
                        child:
                            widget.emptyBuilder?.call(context) ??
                            ShelfCachedEmptyState(onBrowse: widget.onBrowse),
                      ),
                    )
                  : SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
                        child: Center(
                          child: Text(
                            '暂无已缓存内容，下载完成后会显示在这里',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ),
                    )
            else
              for (final group in groups) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
                    child: Row(
                      children: [
                        Text(
                          group.label,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${snapshot.entries.where((entry) => entry.item.kind == group.kind).length} 项 · ${formatCacheBytes(snapshot.entries.where((entry) => entry.item.kind == group.kind).fold<int>(0, (sum, entry) => sum + entry.bytes))}',
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: _buildCachedGroupCard(palette, group.items),
                  ),
                ),
              ],
            SliverToBoxAdapter(
              child: SizedBox(height: DockLayout.scrollPaddingOf(context) + 24),
            ),
          ],
        ],
      ),
    );
    return PopScope(
      canPop: !_selectionHandlesBack(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionHandlesBack()) setState(_endSelection);
      },
      child: Column(
        children: [
          if (_selecting)
            _selectionBar(entries.where(_exportable).toList(), palette),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget _selectionBar(List<CachedContent> books, HomePalette palette) {
    final selected = books.where((e) => _selected.contains(e.key)).toList();
    final all = books.isNotEmpty && selected.length == books.length;
    return Material(
      color: palette.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            TextButton(
              onPressed: () => setState(_endSelection),
              child: const Text('取消'),
            ),
            TextButton(
              key: const Key('cache-select-all'),
              onPressed: () => setState(() {
                if (all) {
                  _selected.clear();
                } else {
                  _selected.addAll(books.map((e) => e.key));
                }
              }),
              child: Text(all ? '取消全选' : '全选'),
            ),
            const Spacer(),
            Flexible(
              flex: 4,
              child: FilledButton(
                key: const Key('cache-batch-export'),
                style: FilledButton.styleFrom(
                  backgroundColor: HomePalette.accentOf(context),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: selected.isEmpty
                    ? null
                    : () => _exportSelected(selected),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('批量导出（${selected.length}）', maxLines: 1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportSelected(List<CachedContent> entries) async {
    final store = widget.library.novels;
    final started = await showBatchBookExportFlow(
      context,
      preferCached: true,
      library: widget.library,
      media: [
        for (final entry in entries)
          if (entry.item.kind != 'book') (item: entry.item, cached: entry),
      ],
      books: [
        for (final entry in entries)
          if (entry.item.kind == 'book')
            (
              title: entry.item.title,
              hasCache: () async => entry.firstCachedIndex >= 0,
              loadCatalog: (range) => BookExportSourceResolver.loadCatalog(
                refreshDirectory: range.mode == BookExportRangeMode.all,
                item: _exportItem(entry),
                initialChapters: entry.chapters,
                initialCachedChapterIds: entry.cachedIds,
                cacheStore: store,
              ),
            ),
      ],
    );
    if (mounted && started) setState(_endSelection);
  }

  Widget _buildRetryBanner(HomePalette palette, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _reload,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(
                LucideIcons.circle_alert,
                size: 15,
                color: palette.accentText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(fontSize: 12.5, color: palette.ink),
                ),
              ),
              Icon(LucideIcons.rotate_cw, size: 14, color: palette.muted),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildCacheHeaderCard(
    HomePalette palette,
    CachedLibrarySnapshot snapshot,
  ) {
    final summaryText =
        '全部缓存 · ${snapshot.entries.length} 项 · ${formatCacheBytes(snapshot.bytes)}';
    final hasEntries = snapshot.entries.isNotEmpty;
    return DecoratedBox(
      key: const ValueKey('library-cached-summary'),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.line, width: 0.6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: palette.soft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                LucideIcons.hard_drive,
                size: 18,
                color: palette.accentText,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '本地缓存',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    summaryText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      color: palette.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (hasEntries) ...[
              const SizedBox(width: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  if (_kind != null)
                    _buildCompactClearChip(
                      palette: palette,
                      label: '清空${ShelfKindFilter.labels[_kind]}',
                      onTap: _clearing || _selecting
                          ? null
                          : _clearSelectedKind,
                    ),
                  _buildCompactClearChip(
                    palette: palette,
                    label: '清空全部缓存',
                    destructive: true,
                    onTap: _clearing || _selecting ? null : _clearAll,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCompactClearChip({
    required HomePalette palette,
    required String label,
    required VoidCallback? onTap,
    bool destructive = false,
  }) {
    final fg = destructive ? palette.accentText : palette.ink;
    final bg = destructive
        ? (palette.eink
              ? Colors.white
              : palette.accentFill.withValues(alpha: 0.09))
        : palette.soft;
    final border = destructive
        ? (palette.eink
              ? Colors.black
              : palette.accentFill.withValues(alpha: 0.22))
        : palette.line;
    return Material(
      color: bg,
      shape: StadiumBorder(side: BorderSide(color: border, width: 0.7)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: onTap == null ? fg.withValues(alpha: 0.45) : fg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTextAction({
    Key? key,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) => InkWell(
    key: key,
    borderRadius: BorderRadius.circular(8),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    ),
  );

  Widget _buildCachedGroupCard(
    HomePalette palette,
    List<CachedContent> items,
  ) => Material(
    color: palette.surface,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: palette.line, width: 0.6),
    ),
    child: Column(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) Divider(height: 1, indent: 68, color: palette.line),
          _row(palette, items[i]),
        ],
      ],
    ),
  );

  MediaItem _exportItem(CachedContent entry) {
    // 缓存条目使用阅读器存储键，补齐未缓存章节时需要还原书源和原始 ID。
    final identity = bookIdentityFromReaderId(entry.item.id);
    // Legado 的存储键已包含书源哈希。
    return identity.source == 'legado'
        ? entry.item
        : entry.item.copyWith(id: identity.id, source: identity.source);
  }

  Future<void> _exportEntry(CachedContent entry) async {
    if (entry.item.kind != 'book') {
      await _exportSelected([entry]);
      return;
    }
    await showBookExportFlow(
      context,
      item: _exportItem(entry),
      initialChapters: entry.chapters,
      initialCachedChapterIds: entry.cachedIds,
      cacheStore: widget.library.novels,
      preferCached: true,
    );
  }

  Widget _row(HomePalette palette, CachedContent entry) {
    final subtitle =
        '已缓存 ${entry.progress} · ${formatCacheBytes(entry.bytes)}${entry.pinned ? ' · 固定下载' : ''}${entry.downloading ? ' · 下载中' : ''}${entry.toneId == null ? '' : '\n音色 ${entry.toneId}'}${entry.typeUnknown ? '\n旧缓存未记录类型（短剧/漫剧）' : ''}';
    final canSelect = !_clearing && _exportable(entry);
    return InkWell(
      onLongPress: canSelect && !_selecting
          ? () => _toggleSelection(entry)
          : null,
      key: ValueKey('cached-${entry.key}'),
      onTap: _selecting
          ? (canSelect ? () => _toggleSelection(entry) : null)
          : _clearing
          ? null
          : () => _open(entry),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
        child: Row(
          children: [
            ShelfCoverImage(item: entry.item, width: 42, height: 56, radius: 6),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: palette.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (_selecting) ...[
              if (canSelect)
                Checkbox(
                  value: _selected.contains(entry.key),
                  activeColor: HomePalette.accentOf(context),
                  onChanged: (_) => _toggleSelection(entry),
                ),
            ] else ...[
              if (entry.firstCachedIndex >= 0)
                TextButton(
                  key: ValueKey('export-cached-${entry.key}'),
                  onPressed: _clearing || _deleting.contains(entry.key)
                      ? null
                      : () => _exportEntry(entry),
                  style: TextButton.styleFrom(
                    foregroundColor: HomePalette.accentOf(context),
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('导出'),
                ),
              IconButton(
                key: ValueKey('delete-cached-${entry.key}'),
                tooltip: '删除缓存',
                icon: Icon(LucideIcons.trash, size: 18, color: palette.muted),
                onPressed: _clearing || _deleting.contains(entry.key)
                    ? null
                    : () => _delete(entry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
