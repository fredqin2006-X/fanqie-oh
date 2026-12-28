import 'dart:async';

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../services/comic_downloads.dart';
import '../widgets/home/home_design.dart';
import 'cached_library_page.dart';

class ComicDownloadSheet extends StatefulWidget {
  const ComicDownloadSheet({
    super.key,
    required this.item,
    required this.chapters,
    this.currentIndex = 0,
    this.downloads,
  });

  final MediaItem item;
  final List<Chapter> chapters;
  final int currentIndex;
  final ComicDownloads? downloads;

  /// Returns the number of newly queued chapters, or `null` when dismissed.
  static Future<int?> show(
    BuildContext context, {
    required MediaItem item,
    required List<Chapter> chapters,
    int currentIndex = 0,
    ComicDownloads? downloads,
  }) => showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: homeSheetColor(HomePalette.of(context)),
    shape: homeSheetShape(HomePalette.of(context), top: 16),
    builder: (_) => ComicDownloadSheet(
      item: item,
      chapters: chapters,
      currentIndex: currentIndex,
      downloads: downloads,
    ),
  );

  @override
  State<ComicDownloadSheet> createState() => _ComicDownloadSheetState();
}

class _ComicDownloadSheetState extends State<ComicDownloadSheet> {
  final Set<String> _selected = {};
  late final ComicDownloads _downloads =
      widget.downloads ?? ComicDownloads.instance;
  Set<String> _cached = const {};
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCached();
    _downloads.addListener(_tasksChanged);
  }

  @override
  void dispose() {
    _downloads.removeListener(_tasksChanged);
    super.dispose();
  }

  void _tasksChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadCached() async {
    try {
      final summary = await _downloads.store.summary(widget.item);
      if (mounted) setState(() => _cached = summary?.completed ?? const {});
    } catch (error) {
      if (mounted) setState(() => _error = '无法读取缓存状态：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Set<String> get _available => {
    for (final chapter in widget.chapters)
      if (!chapter.disabled &&
          chapter.itemId.isNotEmpty &&
          !_cached.contains(chapter.itemId) &&
          !_downloads.value.any(
            (task) =>
                task.item.id == widget.item.id &&
                task.item.source == widget.item.source &&
                task.chapter.itemId == chapter.itemId &&
                task.status != ComicDownloadStatus.cancelled,
          ))
        chapter.itemId,
  };

  Future<void> _enqueue() async {
    if (_selected.isEmpty || _submitting || _loading) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final selectedChapters = widget.chapters
        .where((chapter) => _selected.contains(chapter.itemId))
        .toList(growable: false);
    try {
      await _downloads.enqueue(
        widget.item,
        selectedChapters,
        catalogue: widget.chapters,
      );
      if (mounted) Navigator.of(context).pop(selectedChapters.length);
    } catch (error) {
      if (mounted) setState(() => _error = '加入下载队列失败：$error');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final available = _available;
    final allSelected =
        available.isNotEmpty && _selected.containsAll(available);
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .88,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '漫画离线下载 · ${widget.item.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('comic-download-open-management'),
                    onPressed: () {
                      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const CachedLibraryPage(),
                        ),
                      );
                    },
                    child: const Text('管理'),
                  ),
                  TextButton(
                    onPressed: available.isEmpty || _loading || _submitting
                        ? null
                        : () => setState(() {
                            allSelected
                                ? _selected.removeAll(available)
                                : _selected.addAll(available);
                          }),
                    child: Text(allSelected ? '取消全选' : '全选未下载'),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_loading)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (widget.chapters.isEmpty)
              const Expanded(child: Center(child: Text('暂无可下载章节')))
            else
              Expanded(
                child: ListView.builder(
                  itemCount: widget.chapters.length,
                  itemBuilder: (context, index) {
                    final chapter = widget.chapters[index];
                    final task = _downloads.value
                        .where(
                          (task) =>
                              task.item.id == widget.item.id &&
                              task.item.source == widget.item.source &&
                              task.chapter.itemId == chapter.itemId &&
                              task.status != ComicDownloadStatus.cancelled,
                        )
                        .firstOrNull;
                    final cached = _cached.contains(chapter.itemId);
                    final selected = _selected.contains(chapter.itemId);
                    final enabled =
                        !cached &&
                        task == null &&
                        !chapter.disabled &&
                        chapter.itemId.isNotEmpty;
                    return ListTile(
                      key: ValueKey('comic-download-${chapter.itemId}'),
                      leading: Checkbox(
                        value: selected || cached,
                        onChanged: enabled && !_submitting
                            ? (value) => setState(() {
                                value == true
                                    ? _selected.add(chapter.itemId)
                                    : _selected.remove(chapter.itemId);
                              })
                            : null,
                      ),
                      title: Text(
                        chapter.title.isEmpty
                            ? '第 ${index + 1} 话'
                            : chapter.title,
                      ),
                      subtitle: Text(
                        cached
                            ? '已下载，可离线阅读'
                            : task != null
                            ? switch (task.status) {
                                ComicDownloadStatus.waiting => '排队中',
                                ComicDownloadStatus.downloading =>
                                  '下载中 ${task.completedPages}/${task.totalPages ?? '…'} 页',
                                ComicDownloadStatus.paused => '已暂停',
                                ComicDownloadStatus.failed =>
                                  '失败：${task.error ?? '未知错误'}',
                                ComicDownloadStatus.completed => '已下载，可离线阅读',
                                ComicDownloadStatus.cancelled => '已取消',
                              }
                            : chapter.disabled
                            ? '当前章节不可读'
                            : '未下载',
                      ),
                      trailing: task == null
                          ? null
                          : switch (task.status) {
                              ComicDownloadStatus.failed => TextButton(
                                onPressed: () =>
                                    _downloads.resume(widget.item, chapter),
                                child: const Text('重试'),
                              ),
                              ComicDownloadStatus.paused => TextButton(
                                onPressed: () =>
                                    _downloads.resume(widget.item, chapter),
                                child: const Text('继续'),
                              ),
                              ComicDownloadStatus.downloading => TextButton(
                                onPressed: () =>
                                    _downloads.pause(widget.item, chapter),
                                child: const Text('暂停'),
                              ),
                              ComicDownloadStatus.waiting => TextButton(
                                onPressed: () => unawaited(
                                  _downloads.cancelAndWait(
                                    widget.item,
                                    chapter,
                                  ),
                                ),
                                child: const Text('取消'),
                              ),
                              ComicDownloadStatus.completed ||
                              ComicDownloadStatus.cancelled => null,
                            },
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _selected.isEmpty || _submitting || _loading
                      ? null
                      : _enqueue,
                  child: Text(
                    _submitting ? '正在加入队列…' : '下载选中章节（${_selected.length}）',
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
