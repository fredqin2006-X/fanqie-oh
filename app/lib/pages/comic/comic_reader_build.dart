part of '../comic_reader_page.dart';

/// 漫画阅读器的 scaffold / 顶栏 / 底栏与空错态。
///
/// 顶栏与底栏的按钮本身在 `widgets/comic/`，这里只负责把状态接上。
extension _ComicReaderBuild on _ComicReaderPageState {
  Widget _buildSurface(BuildContext context) {
    final empty = widget.chapters.isEmpty;
    final palette = HomePalette.of(context);
    final span = _spans.isEmpty ? null : _spanAt(_visiblePage);
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        foregroundColor: palette.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: const HomeBackButton(),
        title: Text(
          empty ? widget.title : _chapter.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: palette.ink),
        ),
        actions: empty
            ? null
            : [
                ComicReaderToolbar(
                  pagedMode: _pagedMode,
                  enabled: !_loading,
                  onReadingMode: () => unawaited(_showModePicker()),
                  onReload: _reloadChapter,
                  onDownload: () => unawaited(
                    ComicDownloadSheet.show(
                      context,
                      item: _shelfEntry,
                      chapters: widget.chapters,
                      currentIndex: _chapterIndex,
                      downloads: widget.downloads,
                    ),
                  ),
                  onDirectory: _showDirectory,
                  onSettings: () => unawaited(_showReadingSettings()),
                  shelfAction: ValueListenableBuilder<int>(
                    valueListenable: ShelfStore.instance.listenable,
                    builder: (context, _, _) {
                      final inShelfNow = inShelf(_shelfEntry);
                      return ComicChromeButton(
                        key: const Key('comic_reader_shelf_button'),
                        tooltip: inShelfNow ? '已在书架' : '加入书架',
                        icon: inShelfNow
                            ? LucideIcons.bookmark_check
                            : LucideIcons.bookmark_plus,
                        onPressed: () =>
                            unawaited(toggleShelf(context, _shelfEntry)),
                      );
                    },
                  ),
                ),
              ],
      ),
      bottomNavigationBar: empty
          ? null
          : ComicChapterBar(
              chapterIndex: _chapterIndex,
              chapterCount: widget.chapters.length,
              visiblePage: span == null ? 0 : _visiblePage - span.start,
              pageCount: span?.length ?? 0,
              onPrevious: _chapterIndex == 0
                  ? null
                  : () => _changeChapter(_chapterIndex - 1),
              onNext: _chapterIndex + 1 >= widget.chapters.length
                  ? null
                  : () => _changeChapter(_chapterIndex + 1),
            ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: _buildBody(palette, empty),
      ),
    );
  }

  Future<void> _showModePicker({bool asDefault = false}) async {
    final selected = asDefault ? _defaultMode : _comicMode;
    final picked = await showHomeSheet<ComicReadingMode>(
      context: context,
      title: asDefault ? '默认阅读模式' : '本漫画阅读模式',
      children: [
        for (final mode in ComicReadingMode.values)
          if (!asDefault || mode != ComicReadingMode.inherit)
            Builder(
              builder: (context) => ListTile(
                title: Text(mode.label),
                subtitle: mode == ComicReadingMode.inherit
                    ? Text('跟随全局设置：${_defaultMode.label}')
                    : null,
                selected: mode == selected,
                trailing: mode == selected
                    ? const Icon(LucideIcons.check)
                    : null,
                onTap: () => Navigator.of(context).pop(mode),
              ),
            ),
      ],
    );
    if (mounted && picked != null && picked != selected) {
      _changeReadingMode(picked, asDefault: asDefault);
    }
  }

  Future<void> _showReadingSettings() async {
    await _readingModesReady;
    if (!mounted) return;
    final pickDefault = await showHomeSheet<bool>(
      context: context,
      title: '阅读设置',
      children: [
        if (ReaderDevice.supportsOrientation)
          StatefulBuilder(
            builder: (context, refresh) => SwitchListTile(
              key: const ValueKey('reader-auto-rotate'),
              title: const Text('自动旋转'),
              value: _menuSettings?.autoRotate ?? true,
              onChanged: (enabled) async {
                final settings = (_menuSettings ?? const ReaderMenuSettings())
                    .withAutoRotate(enabled);
                refresh(() => _menuSettings = settings);
                _syncOrientation();
                try {
                  await settings.save();
                } catch (error) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text('阅读设置保存失败：$error')));
                  }
                }
              },
            ),
          ),
        Builder(
          builder: (context) => ListTile(
            title: const Text('默认阅读模式'),
            subtitle: Text(_defaultMode.label),
            trailing: const Icon(LucideIcons.chevron_right),
            onTap: () => Navigator.of(context).pop(true),
          ),
        ),
      ],
    );
    if (mounted && pickDefault == true) await _showModePicker(asDefault: true);
  }

  Widget _buildBody(HomePalette palette, bool empty) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: palette.ink));
    }
    if (_error != null) {
      return _errorView(canRetry: !empty);
    }
    final generation = _loadGeneration;
    return ValueListenableBuilder<int>(
      valueListenable: _stripRevision,
      builder: (context, revision, _) => ComicReaderViewport(
        images: _images,
        generation: generation,
        mode: _readingMode,
        ensurePageController: _ensurePageController,
        scrollController: _scroll,
        layoutFor: _layoutFor,
        takeLayoutCorrection: _takeLayoutCorrection,
        hasLayoutCorrection: () => _previousLayout != null,
        onPageChanged: _onPageChanged,
        onImageReady: (index, width, height) =>
            _updateImageSize(generation, index, width, height),
        onImageFailed: (index) => _imageFailed(generation, index),
        onOpenImage: _showImage,
        pageNumberAt: _pageNumberAt,
        chapterTail:
            _hasFollowingChapter &&
                (_pagedMode ||
                    _nextImageRequest != null ||
                    _nextChapterError != null)
            ? _buildChapterTail(palette)
            : null,
        providerFactory: widget.imageProviderFactory,
      ),
    );
  }

  Widget _buildChapterTail(HomePalette palette) {
    final error = _nextChapterError;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(16),
        child: error == null
            ? Text('正在加载下一章…', style: TextStyle(color: palette.muted))
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('下一章加载失败', style: TextStyle(color: palette.ink)),
                  Text(error, textAlign: TextAlign.center),
                  TextButton(
                    onPressed: () => unawaited(_joinNextChapter(retry: true)),
                    child: const Text('重试下一章'),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _errorView({required bool canRetry}) => HomeStateView(
    icon: canRetry ? LucideIcons.circle_alert : LucideIcons.inbox,
    title: canRetry ? '加载失败' : '暂无内容',
    message: _error,
    actionLabel: canRetry ? '重新加载本章' : null,
    actionIcon: canRetry ? LucideIcons.rotate_ccw : null,
    onAction: canRetry ? _reloadChapter : null,
    padding: const EdgeInsets.all(24),
    scrollable: true,
  );
}
