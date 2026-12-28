part of '../shuqi_detail_page.dart';

/// Classic 书旗 detail page (经典主题).
///
/// Restored from fqapp-backup@f329399 `pages/shuqi_detail_page.dart`: a plain
/// Material AppBar carrying the book title, the old header (cover, title,
/// author, meta line, 开始阅读), the clamped intro, the 目录 status row and the
/// chapter list.
///
/// Display only. It reads the same `_book` / `_toc` / loader state as the 档案
/// layout, and the chapter rows stay a lazy `SliverFixedExtentList` so a 400+ chapter 书旗
/// catalogue still builds only what is on screen. Opening a chapter keeps the
/// `shuqi:<id>` namespace and local progress store from `_openChapter`.
extension _ShuqiDetailClassic on _ShuqiDetailPageState {
  Widget _buildClassicPage(
    BuildContext context,
    HomePalette palette,
    double width,
  ) {
    final chapters = _toc?.chapters ?? const <ShuqiChapter>[];
    final showReadBar = !_loading && _error == null && _book != null;
    return Scaffold(
      key: const Key('shuqi-detail-classic-page'),
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        toolbarHeight: 52,
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Center(
            child: IconButton(
              key: const Key('shuqi-detail-back'),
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
          _title,
          key: const Key('shuqi-detail-appbar-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.ink,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          if (showReadBar && chapters.isNotEmpty) ...[
            if (width >= 360 &&
                MediaQuery.textScalerOf(context).scale(12) <= 18) ...[
              IconButton(
                key: const Key('detail_action_export'),
                tooltip: '导出书籍',
                icon: const Icon(LucideIcons.hard_drive_download, size: 20),
                onPressed: _openExportDialog,
              ),
              IconButton(
                key: const Key('detail_action_ai'),
                tooltip: '本书 AI 阅读优化',
                icon: const Icon(LucideIcons.sparkles, size: 20),
                onPressed: _openAi,
              ),
            ] else
              _moreActions(),
          ],
          if (showReadBar)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Center(
                child: ValueListenableBuilder<int>(
                  valueListenable: ShelfStore.instance.listenable,
                  builder: (context, _, _) {
                    final item = _book!.toMediaItem();
                    return DetailShelfPill(
                      inShelf: inShelf(item),
                      enabled: true,
                      onTap: () => toggleShelf(context, item),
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
          child: _classicBody(context, palette),
        ),
      ),
      bottomNavigationBar: showReadBar
          ? _classicReadBar(chapters.isNotEmpty)
          : null,
    );
  }

  Widget _classicReadBar(bool enabled) => ValueListenableBuilder<int>(
    valueListenable: WholeBookDownload.changes,
    builder: (context, _, _) {
      final task = WholeBookDownload.taskForBook(_readerId)?.value;
      return ClassicDetailReadBar(
        readButtonKey: const Key('shuqi-read-button'),
        label: _readLabel,
        opening: _opening,
        enabled: enabled,
        actionsEnabled: enabled,
        onRead: _openReading,
        onListen: () => _openReading(listen: true),
        onDownload: _showDownloads,
        download: task != null && task.running
            ? (completed: task.completed, total: task.total)
            : null,
      );
    },
  );

  Widget _classicBody(BuildContext context, HomePalette palette) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SurfacePanel(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  error,
                  key: const Key('shuqi-detail-error'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.muted, fontSize: 13),
                ),
                const SizedBox(height: 14),
                FilledButton(onPressed: _load, child: const Text('重试')),
              ],
            ),
          ),
        ),
      );
    }
    final book = _book;
    if (book == null) {
      return Center(
        child: Text(
          '没有取到书籍数据',
          style: TextStyle(color: palette.muted, fontSize: 13),
        ),
      );
    }
    final toc = _toc;
    final chapters = toc?.chapters ?? const <ShuqiChapter>[];
    final showingChapters =
        _tocError == null && !_tocLoading && toc != null && chapters.isNotEmpty;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            key: const Key('shuqi-detail-scroll'),
            controller: _scroll,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: KeyedSubtree(
                  key: contentAnchorKey('header'),
                  child: _classicHeader(
                    context,
                    palette,
                    book,
                    toc,
                    hasChapters: showingChapters,
                  ),
                ),
              ),
              if (!showingChapters)
                SliverToBoxAdapter(child: _classicTocStatus(palette)),
              if (showingChapters)
                SliverFixedExtentList.builder(
                  // One line, vertical padding and the separator. An explicit
                  // extent lets a deep jump skip all the intervening widgets.
                  itemExtent:
                      (26 + MediaQuery.textScalerOf(context).scale(14) * 1.5)
                          .clamp(49.0, double.infinity),
                  itemCount: chapters.length,
                  itemBuilder: (context, index) => _classicChapterRow(
                    context,
                    palette,
                    chapters[_sourceIndex(index)],
                    _sourceIndex(index),
                    isLast: index == chapters.length - 1,
                  ),
                ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: MediaQuery.paddingOf(context).bottom + 24,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 分组卡片头：主卡（封面/标题/作者/指标）+ 简介卡 + 目录卡片头。
  Widget _classicHeader(
    BuildContext context,
    HomePalette palette,
    ShuqiBook book,
    ShuqiToc? toc, {
    required bool hasChapters,
  }) {
    final chapters = toc?.chapters ?? const <ShuqiChapter>[];
    final metrics = <({String value, String label})>[
      if (book.wordCount.isNotEmpty)
        (value: book.wordCount, label: book.status.isEmpty ? '字数' : book.status)
      else if (book.status.isNotEmpty)
        (value: book.status, label: '状态'),
      if (book.kind.isNotEmpty) (value: book.kind, label: '分类'),
      (value: '书旗', label: '来源'),
    ];
    final borderWidth = palette.eink ? 1.0 : 0.6;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SurfacePanel(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _classicCover(context, palette, book),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CopyableText(
                            book.name.isEmpty ? _title : book.name,
                            textKey: const Key('shuqi-book-title'),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.ink,
                              fontSize: 18.5,
                              fontWeight: FontWeight.w700,
                              height: 1.3,
                            ),
                          ),
                          if (book.author.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            _authorLink(
                              book.author,
                              style: TextStyle(
                                color: palette.muted,
                                fontSize: 13,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                if (metrics.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Divider(height: 1, thickness: 0.6, color: palette.line),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      for (var i = 0; i < metrics.length; i++) ...[
                        if (i > 0)
                          Container(
                            width: 0.6,
                            height: 26,
                            color: palette.line,
                          ),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                metrics[i].value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.ink,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.25,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                metrics[i].label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.muted,
                                  fontSize: 11.5,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (book.intro.isNotEmpty) ...[
            const SizedBox(height: 12),
            SurfacePanel(
              padding: const EdgeInsets.all(16),
              child: DetailDescription(
                key: const Key('shuqi-intro'),
                text: book.intro,
                card: true,
                expanded: _expanded,
                onExpandedChanged: _changeExpanded,
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: DetailIdRow(id: widget.bookId, compact: true),
          ),
          DecoratedBox(
            key: contentAnchorKey('directory'),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: hasChapters
                  ? const BorderRadius.vertical(
                      top: Radius.circular(SettingsGroupCard.radius),
                    )
                  : BorderRadius.circular(SettingsGroupCard.radius),
              border: hasChapters
                  ? Border(
                      top: BorderSide(color: palette.line, width: borderWidth),
                      left: BorderSide(color: palette.line, width: borderWidth),
                      right: BorderSide(
                        color: palette.line,
                        width: borderWidth,
                      ),
                    )
                  : Border.all(color: palette.line, width: borderWidth),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  child: Row(
                    children: [
                      Text(
                        '目录',
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          toc == null ? '目录未加载' : '共 ${chapters.length} 章',
                          key: const Key('shuqi-toc-count'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.muted,
                            fontSize: 12,
                            height: 1.3,
                          ),
                        ),
                      ),
                      if (toc != null && !toc.hasRealTitles) ...[
                        const SizedBox(width: 6),
                        Text(
                          '（章名为占位）',
                          style: TextStyle(
                            color: palette.muted,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        '书旗',
                        style: TextStyle(color: palette.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (hasChapters)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _directoryTools(),
                  ),
                if (hasChapters)
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: palette.line,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 目录 loading / failure row; the book detail above stays visible.
  Widget _classicTocStatus(HomePalette palette) {
    if (_tocError != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: SurfacePanel(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Text(
                _tocError!,
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.muted, fontSize: 13),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                key: const Key('shuqi-toc-retry'),
                onPressed: () => unawaited(_loadToc()),
                style: detailOutlineButtonStyle(
                  palette,
                  minimumSize: const Size(110, 40),
                ),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_tocLoading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _classicChapterRow(
    BuildContext context,
    HomePalette palette,
    ShuqiChapter chapter,
    int index, {
    required bool isLast,
  }) {
    final borderWidth = palette.eink ? 1.0 : 0.6;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: KeyedSubtree(
        key: contentAnchorKey('directory/chapter:${chapter.chapterId}'),
        child: Material(
          color: palette.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: isLast
                ? const BorderRadius.vertical(
                    bottom: Radius.circular(SettingsGroupCard.radius),
                  )
                : BorderRadius.zero,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: palette.line, width: borderWidth),
                right: BorderSide(color: palette.line, width: borderWidth),
                bottom: isLast
                    ? BorderSide(color: palette.line, width: borderWidth)
                    : BorderSide.none,
              ),
              borderRadius: isLast
                  ? const BorderRadius.vertical(
                      bottom: Radius.circular(SettingsGroupCard.radius),
                    )
                  : null,
            ),
            child: InkWell(
              key: ValueKey('shuqi-chapter-$index'),
              onTap: () => unawaited(_openChapter(index)),
              splashColor: palette.accentText.withValues(alpha: 0.08),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              chapter.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.ink,
                                fontSize: 14,
                                height: 1.35,
                              ),
                            ),
                          ),
                          if (index == _resumeIndex) _currentBadge(),
                          if (chapter.isVip) ...[
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accentText.withValues(
                                  alpha: palette.dark ? 0.16 : 0.08,
                                ),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'VIP',
                                style: TextStyle(
                                  color: palette.accentText,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!isLast)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: palette.line,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _classicCover(
    BuildContext context,
    HomePalette palette,
    ShuqiBook book,
  ) {
    const width = 82.0;
    const height = 114.0;
    final fallback = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(LucideIcons.book_open, size: 26, color: palette.muted),
    );
    if (book.coverUrl.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        book.coverUrl,
        width: width,
        height: height,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}
