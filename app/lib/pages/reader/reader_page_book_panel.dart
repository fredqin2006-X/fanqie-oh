part of '../reader_page.dart';

extension _ReaderBookPanel on _ReaderPageState {
  bool get _readerBookIsImported =>
      ImportedBookStore.isLocalBookId(widget.bookId) ||
      ImportedBookStore.isLocalBookId(_shelfEntry.id);

  bool get _canOpenReaderDetails =>
      !_readerBookIsImported && (_usesCore || isShuqiItem(_shelfEntry));

  bool get _usesCore => PluginManager.instance.usesCore(_shelfEntry.source);

  bool get _canOpenReaderAuthor => !_readerBookIsImported && _usesCore;

  Future<BookDetail> _loadReaderBookDetail() async {
    final supplied = widget.bookDetail;
    if (supplied != null) return supplied;
    final loader = widget.bookDetailLoader;
    if (_readerBookIsImported ||
        (loader == null && (widget.localOnly || !_usesCore))) {
      final book = _shelfEntry;
      return BookDetail(
        bookId: book.id,
        title: book.title,
        cover: book.cover,
        author: BookAuthor(name: book.author),
        abstract: book.intro,
        tags: book.categories,
        creationStatus: book.creationStatus,
        wordNumber: book.wordNumber,
        source: book.source,
      );
    }
    try {
      return await (_readerBookDetailFuture ??= loader != null
          ? loader()
          : ApiClient.instance.bookDetail(_shelfEntry.id));
    } catch (_) {
      _readerBookDetailFuture = null;
      rethrow;
    }
  }

  Future<void> _refreshPageBookmarks() async {
    final generation = ++_pageBookmarksGeneration;
    try {
      final records = await _bookmarkStore.loadBook(widget.bookId);
      if (mounted && generation == _pageBookmarksGeneration) {
        _setState(() => _pageBookmarks = records);
      }
    } catch (_) {
      // The notes panel exposes retryable storage errors; a decorative ribbon
      // must not fabricate an empty state or interrupt reading.
    }
  }

  Set<int> _bookmarkedPagesFor(ReaderChapterLayout layout) => {
    for (final mark in _pageBookmarks)
      if (mark.chapterId == _chapter.itemId)
        layout.pageForOffset(layout.displayOffsetForSource(mark.sourceOffset)),
  };

  List<ReaderBookmark> get _visiblePageBookmarks {
    final layout = _chapterLayout;
    if (layout == null || !_progressReady || _loading) return const [];
    return _pageBookmarks
        .where((mark) {
          if (mark.chapterId != _chapter.itemId) return false;
          if (_nativeEpub) {
            final position = _epubPosition;
            return position != null &&
                mark.sourceOffset >= position.textOffset &&
                mark.sourceOffset <
                    math.max(position.endOffset, position.textOffset + 1);
          }
          final offset = layout.displayOffsetForSource(mark.sourceOffset);
          if (_paged) return layout.pageForOffset(offset) == _pageIndex;
          final block = layout.blockAtOffset(offset);
          if (block == null) return false;
          final current =
              _joinedKey.currentState?.position?.scroll ??
              (_scrollController.hasClients ? _scrollController.offset : 0.0);
          final local = offset - block.start;
          ReaderTextLine? line;
          for (final candidate in block.lines) {
            if (candidate.start > local) break;
            line = candidate;
          }
          final top =
              (layout.spec.isVertical
                  ? layout.spec.paddingRight
                  : layout.spec.verticalPadding) +
              block.top +
              (line?.top ?? 0);
          final bottom = top + (line?.height ?? block.height);
          final viewportExtent = layout.spec.isVertical
              ? layout.spec.viewport.width
              : layout.spec.viewport.height;
          return bottom > current && top < current + viewportExtent;
        })
        .toList(growable: false);
  }

  bool get _currentPageBookmarked => _visiblePageBookmarks.isNotEmpty;

  Future<void> _removeVisiblePageBookmarks() async {
    // Capture the exact records before any await. A later page turn cannot
    // redirect deletion to a different page or erase that chapter's bookmarks.
    final records = _visiblePageBookmarks;
    if (records.isEmpty) return;
    final chapterId = _chapter.itemId;
    try {
      for (final record in records) {
        await _bookmarkStore.remove(record.key);
      }
      await _refreshPageBookmarks();
      if (mounted && chapterId == _chapter.itemId) _showMessage('删除书签成功');
    } catch (_) {
      await _refreshPageBookmarks();
      if (mounted) _showMessage('书签删除失败，请重试');
    }
  }

  Future<void> _openReaderAuthor(BookAuthor author) async {
    if (!mounted || !_canOpenReaderAuthor || author.id.trim().isEmpty) return;
    _setControlsVisible(false);
    _releaseSystemBarsForChildRoute();
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              AuthorPage(authorId: author.id, fallbackName: author.name),
        ),
      );
    } finally {
      _finishChildRouteNavigation();
    }
  }

  Future<void> _openReaderDetails() async {
    if (!mounted || !_canOpenReaderDetails) return;
    _setControlsVisible(false);
    _releaseSystemBarsForChildRoute();
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => isShuqiItem(_shelfEntry)
              ? ShuqiDetailPage(
                  bookId: _shelfEntry.id,
                  initialTitle: widget.title,
                  initialCover: widget.cover,
                )
              : DetailPage(item: _shelfEntry, autoOpenReader: false),
        ),
      );
    } finally {
      _finishChildRouteNavigation();
    }
  }

  Future<void> _runBookNoteNavigation(
    String chapterId,
    int generation,
    Future<void> Function() land,
  ) async {
    final previous = _bookmarkNavigationTask;
    final task = () async {
      try {
        await previous;
      } catch (_) {}
      if (!mounted || generation != _readerNavigationGeneration) return;
      final target = _chapters.indexWhere((c) => c.itemId == chapterId);
      if (target < 0) {
        _showMessage('目录中已找不到这条记录的章节');
        return;
      }
      final origin = _desktopAnchor();
      if (target != _index) {
        await _jumpToChapter(target, navigationGeneration: generation);
      }
      await _awaitChapterLayoutReady();
      if (_nativeEpub && !await _awaitEpubReady(chapterId)) return;
      if (!mounted ||
          generation != _readerNavigationGeneration ||
          _chapter.itemId != chapterId ||
          _error != null) {
        return;
      }
      await land();
      if (generation == _readerNavigationGeneration) _recordDesktopJump(origin);
    }();
    _bookmarkNavigationTask = task;
    try {
      await task;
    } catch (_) {
      if (mounted && generation == _readerNavigationGeneration) {
        _showMessage('记录暂时无法打开，请重试');
      }
    } finally {
      if (identical(task, _bookmarkNavigationTask)) {
        _bookmarkNavigationTask = null;
      }
    }
  }
}
