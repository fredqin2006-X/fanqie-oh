part of '../shuqi_detail_page.dart';

enum _BookAction { ai, export, download }

enum _DownloadChoice { all, next, manage }

extension _ShuqiActions on _ShuqiDetailPageState {
  // The download and TTS session can outlive the details route.
  ChapterTextLoader get _chapterLoader {
    final id = widget.bookId;
    return widget.chapterLoader ?? (chapter) => loadShuqiChapter(id, chapter);
  }

  Future<void> _openAi() async {
    if (_chapters.isEmpty) return;
    final page = AiBookSettingsPage(
      bookId: _readerId,
      title: _title,
      shelfItem: _book?.toMediaItem(),
      chapters: _chapters,
    );
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (mounted) await _loadHistory();
  }

  Widget _moreActions({bool includeDownload = false}) =>
      AppPopupMenuButton<_BookAction>(
        key: const Key('shuqi-more'),
        tooltip: '更多操作',
        icon: const Icon(LucideIcons.ellipsis, size: 20),
        onSelected: (action) {
          switch (action) {
            case _BookAction.ai:
              unawaited(_openAi());
            case _BookAction.export:
              unawaited(_openExportDialog());
            case _BookAction.download:
              unawaited(_showDownloads());
          }
        },
        itemBuilder: (_) => [
          if (includeDownload)
            const PopupMenuItem(
              key: Key('detail_action_下载'),
              value: _BookAction.download,
              child: AppMenuLabel(LucideIcons.download, '下载与缓存'),
            ),
          const PopupMenuItem(
            key: Key('detail_action_ai'),
            value: _BookAction.ai,
            child: AppMenuLabel(LucideIcons.sparkles, '本书 AI 阅读优化'),
          ),
          const PopupMenuItem(
            key: Key('detail_action_export'),
            value: _BookAction.export,
            child: AppMenuLabel(LucideIcons.file_down, '导出书籍'),
          ),
        ],
      );

  Future<void> _searchDirectory() async {
    final chapters = _chapters;
    final chapter = await showDetailDirectory(
      context,
      chapters: chapters,
      chapterUnit: '章',
      currentIndex: _resumeIndex,
    );
    if (!mounted || chapter == null) return;
    final index = _chapters.indexWhere((c) => c.itemId == chapter.itemId);
    if (index >= 0) await _openChapter(index);
  }

  // The directory toggle only affects visible rows. Reader history and
  // download batches use the persistent order for this book.
  int? get _readingIndex {
    final source = _resumeIndex;
    if (source == null) return null;
    return ReaderChapterOrder.instance.isReversed(_readerId)
        ? _chapters.length - 1 - source
        : source;
  }

  Widget _directoryTools() {
    final index = _resumeIndex;
    final percent = computeReadingProgress(
      kind: 'book',
      history: _savedHistory,
      episodeOverride: _readingIndex,
      totalUnits: _chapters.length,
    ).percent;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (index != null)
          TextButton.icon(
            key: const Key('shuqi-locate'),
            onPressed: () => _anchors.revealRow(
              context,
              'directory/chapter:${_chapters[index].itemId}',
            ),
            icon: const Icon(LucideIcons.locate_fixed, size: 16),
            label: Text('已读 ${percent ?? 0}% · 定位当前章'),
          ),
        IconButton(
          key: const Key('shuqi-search'),
          tooltip: '搜索章节',
          icon: const Icon(LucideIcons.search, size: 18),
          onPressed: _searchDirectory,
        ),
        if (_chapters.length > 1)
          TextButton.icon(
            key: const Key('shuqi-order'),
            onPressed: _toggleOrder,
            icon: Icon(
              _reversed ? LucideIcons.arrow_up : LucideIcons.arrow_down,
              size: 16,
            ),
            label: Text(_reversed ? '倒序' : '正序'),
          ),
      ],
    );
  }

  Widget _currentBadge() => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Text(
      '读到这里',
      style: TextStyle(
        color: HomePalette.of(context).accentText,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _archiveDownloadButton() => ValueListenableBuilder<int>(
    valueListenable: WholeBookDownload.changes,
    builder: (context, _, _) {
      final task = WholeBookDownload.taskForBook(_readerId)?.value;
      final running = task != null && task.running;
      return GlassIconButton(
        key: const Key('detail_action_下载'),
        icon: running
            ? CupertinoIcons.arrow_down_circle
            : CupertinoIcons.cloud_download,
        label: running ? '正在下载 ${task.completed}/${task.total}' : '下载',
        onPressed: _showDownloads,
      );
    },
  );

  Future<void> _showDownloads() async {
    final chapters = _chapters;
    if (chapters.isEmpty) return;
    final order = ReaderChapterOrder.instance;
    await order.load();
    if (!mounted || !identical(chapters, _chapters)) return;
    final source = _resumeIndex ?? order.defaultStartIndex(_readerId, chapters);
    final start = _readingIndex ?? 0;
    final ordered = order.chapters(_readerId, chapters);
    final count = (chapters.length - start).clamp(1, 50);
    final choice = await showModalBottomSheet<_DownloadChoice>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ValueListenableBuilder<int>(
          valueListenable: WholeBookDownload.changes,
          builder: (context, _, _) {
            final task = WholeBookDownload.taskForBook(_readerId)?.value;
            final busy = task != null && (task.running || task.paused);
            final subtitle = task == null
                ? '查看离线书籍与缓存'
                : '${switch (task.status) {
                    ChapterDownloadStatus.failed => '下载失败，前往管理页重试',
                    ChapterDownloadStatus.paused => '已暂停，点击管理',
                    ChapterDownloadStatus.completed => '已下载',
                    _ => '正在下载',
                  }} · ${task.completed}/${task.total} 章';
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!busy) ...[
                    ListTile(
                      leading: const Icon(LucideIcons.download),
                      title: const Text('整本下载'),
                      subtitle: Text('共 ${chapters.length} 章 · 已缓存的正文会复用'),
                      onTap: () => Navigator.pop(sheet, _DownloadChoice.all),
                    ),
                    if (count < chapters.length)
                      ListTile(
                        leading: const Icon(LucideIcons.book_open),
                        title: Text('从第 ${source + 1} 章起下载 $count 章'),
                        onTap: () => Navigator.pop(sheet, _DownloadChoice.next),
                      ),
                  ],
                  ListTile(
                    leading: const Icon(LucideIcons.folder),
                    title: const Text('下载管理'),
                    subtitle: Text(subtitle),
                    onTap: () => Navigator.pop(sheet, _DownloadChoice.manage),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == _DownloadChoice.manage) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => const CachedLibraryPage()),
      );
      if (mounted) await _loadHistory();
      return;
    }
    final all = choice == _DownloadChoice.all;
    if (all) {
      final result = await showDetailDownloadConfirmDialog(
        context,
        chapterCount: chapters.length,
        chapterUnit: '章',
        showIllustrationOption: false,
        initialIncludeIllustrations: false,
      );
      if (result == null || !mounted) return;
    }
    if (!identical(chapters, _chapters)) return;
    // WholeBookDownload.start replaces the active batch, including paused tasks.
    final active = WholeBookDownload.active?.value;
    if (active != null && (active.running || active.paused)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已有小说下载任务，请先在下载管理中完成或取消')));
      return;
    }
    final load = _chapterLoader;
    WholeBookDownload.start(
      cache: widget.chapterCache ?? ChapterCacheStore.instance,
      book: CachedBook(
        id: _readerId,
        title: _title,
        cover: _book!.coverUrl,
        chapters: chapters,
      ),
      readingOrder: ordered,
      loader: (chapter) async {
        final text = await load(chapter);
        // Shuqi supplies the complete body as plain text. Mark it checked
        // just as the reader does, without discarding structured metadata.
        if (ChapterContent.isStructuredCache(text)) return text;
        return ChapterContent.fromPlainText(
          text,
          illustrationsChecked: true,
        ).toCacheText();
      },
      startIndex: all ? 0 : start,
      count: all ? chapters.length : count,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('已开始下载'),
        action: SnackBarAction(
          label: '下载管理',
          onPressed: () {
            if (mounted) {
              Navigator.push<void>(
                context,
                MaterialPageRoute(builder: (_) => const CachedLibraryPage()),
              );
            }
          },
        ),
      ),
    );
  }
}

// The source exposes an author name, but no verified author ID or profile.
// Keep results explicitly labelled as name matches, scoped to Shuqi.
extension _ShuqiAuthorLookup on _ShuqiDetailPageState {
  Widget _authorLink(String name, {required TextStyle style}) => CopyableText(
    name,
    key: const Key('shuqi-author'),
    pressFeedback: true,
    onTap: () => _findAuthorBooks(name.trim()),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            name,
            style: style,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 4),
        Icon(LucideIcons.chevron_right, size: 14, color: style.color),
      ],
    ),
  );

  Future<void> _findAuthorBooks(String name) async {
    final loader = widget.searchLoader ?? ApiClient.instance.shuqiSearch;
    Future<List<MediaItem>> search() async {
      final books = await loadShuqiSearch(loader, name);
      return books.where((book) => book.author.trim() == name).toList();
    }

    Future<List<MediaItem>>? results;
    final selected = await showModalBottomSheet<MediaItem>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .65,
          child: StatefulBuilder(
            builder: (context, rebuild) => Column(
              children: [
                ListTile(
                  title: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('书旗 · 按作者名搜索，可能包含同名作者'),
                  trailing: IconButton(
                    tooltip: '关闭',
                    icon: const Icon(LucideIcons.x),
                    onPressed: () => Navigator.pop(sheet),
                  ),
                ),
                Expanded(
                  child: FutureBuilder<List<MediaItem>>(
                    future: results ??= search(),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Center(
                          child: DetailInlineError(
                            message: userFacingError(snapshot.error!),
                            onRetry: () => rebuild(() => results = null),
                          ),
                        );
                      }
                      final books = snapshot.requireData;
                      if (books.isEmpty) {
                        return const Center(child: Text('未找到署名匹配的书籍'));
                      }
                      return ListView.builder(
                        itemCount: books.length,
                        itemBuilder: (context, i) {
                          final item = books[i];
                          final current = item.id == widget.bookId;
                          return ListTile(
                            title: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: item.intro.isEmpty
                                ? null
                                : Text(
                                    item.intro,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                            trailing: current
                                ? const Text('本书')
                                : const Icon(
                                    LucideIcons.chevron_right,
                                    size: 18,
                                  ),
                            onTap: () => Navigator.pop(sheet, item),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || selected == null || selected.id == widget.bookId) return;
    await openBookDetail(context, selected);
  }
}
