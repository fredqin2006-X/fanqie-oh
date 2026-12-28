part of '../reader_page.dart';

/// Wenku8 navigation UI adapted to fqapp's measured chapter and source offsets.
/// Preview never loads another chapter or saves each intermediate slider stop.
extension _ReaderPageNavigation on _ReaderPageState {
  ReaderTextSelection? get _paintedSelection =>
      _selection ??
      _searchHighlight ??
      _locationHighlight ??
      _desktopCommentHighlight;

  double? get _chapterLocalFraction {
    if (_loading || !_progressReady || _chapterLayout == null) return null;
    if (_chapterPreviewFraction != null) return _chapterPreviewFraction;
    if (_nativeEpub) {
      final position = _epubPosition;
      if (position == null) return null;
      if (!_paged) {
        return position.maxScroll <= 0
            ? 0
            : (position.scroll / position.maxScroll).clamp(0.0, 1.0);
      }
      return position.pageCount <= 1
          ? 0
          : position.pageIndex / (position.pageCount - 1);
    }
    if (_paged) {
      final count = _chapterLayout!.pages.length;
      return count <= 1 ? 0 : (_pageIndex / (count - 1)).clamp(0.0, 1.0);
    }
    if (!_scrollController.hasClients) return null;
    final max = _joined
        ? _chapterLayout!.maxScroll
        : _scrollController.position.hasContentDimensions
        ? _scrollController.position.maxScrollExtent
        : _chapterLayout!.maxScroll;
    final offset = _joined
        ? _joinedKey.currentState?.position?.scroll ?? _lastPosition
        : _scrollController.offset;
    return max <= 0 ? 0 : (offset / max).clamp(0.0, 1.0);
  }

  int _currentReaderPageIndex(int count) {
    if (count <= 1) return 0;
    if (_pagePreviewIndex != null) {
      return _pagePreviewIndex!.clamp(0, count - 1);
    }
    if (_nativeEpub || _paged) {
      return _pageIndex.clamp(0, count - 1);
    }
    final layout = _chapterLayout;
    if (layout == null || layout.pages.isEmpty) {
      return _pageIndex.clamp(0, count - 1);
    }
    if (_scrollController.hasClients) {
      final max = _joined
          ? layout.maxScroll
          : _scrollController.position.hasContentDimensions
          ? _scrollController.position.maxScrollExtent
          : layout.maxScroll;
      final offset = _joined
          ? _joinedKey.currentState?.position?.scroll ?? _lastPosition
          : _scrollController.offset;
      if (max > 0 && offset >= max - 1) return count - 1;
    }
    return layout.pageForOffset(_textOffset).clamp(0, count - 1);
  }

  void _startChapterPagePreview(int page) {
    if (!mounted || _loading || !_progressReady) return;
    _pagePreviewStartPage = _currentReaderPageIndex(_readerPageCount ?? 1);
    _setChapterPreview(true);
    if (_progressPreviewActive) {
      _setState(() => _pagePreviewIndex = page);
    }
  }

  void _onChapterPageSliderChanged(int page) {
    if (!mounted || _loading || !_progressReady) return;
    if (!_progressPreviewActive) {
      _commitChapterPage(page);
      return;
    }
    if (_previewLoadGeneration != _loadGeneration) return;
    _applyChapterPage(page);
  }

  Future<void>? _applyChapterPage(int page) {
    final layout = _chapterLayout;
    if (layout == null || _loading || !_progressReady) return null;
    final count = _readerPageCount ?? layout.pages.length;
    if (count <= 0) return null;
    final target = page.clamp(0, count - 1);
    final fraction = count <= 1 ? 0.0 : (target / (count - 1)).clamp(0.0, 1.0);
    if (_nativeEpub) {
      final command = _epubController.command('page', {
        'index': target,
        'animate': false,
      });
      unawaited(command);
      _setState(() {
        _pageIndex = target;
        _pagePreviewIndex = target;
        _chapterPreviewFraction = fraction;
      });
      return command;
    }
    if (_paged) {
      if (layout.pages.isEmpty) return null;
      final clamped = target.clamp(0, layout.pages.length - 1);
      _pagedKey.currentState?.jumpToPage(clamped);
      _setState(() {
        _pageIndex = clamped;
        _textOffset = layout.pages[clamped].start;
        _pagePreviewIndex = clamped;
        _chapterPreviewFraction = fraction;
      });
      return null;
    }
    if (!_scrollController.hasClients || layout.pages.isEmpty) return null;
    final clamped = target.clamp(0, layout.pages.length - 1);
    final max = _joined
        ? layout.maxScroll
        : _scrollController.position.maxScrollExtent;
    final offset = clamped == layout.pages.length - 1
        ? max
        : layout.scrollForTextOffset(layout.pages[clamped].start);
    _jumpScroll(offset);
    _captureScrollProgress(updateTextOffset: true);
    _setState(() {
      _pageIndex = clamped;
      _pagePreviewIndex = clamped;
      _chapterPreviewFraction = fraction;
    });
    return null;
  }

  void _commitChapterPage(int page) {
    if (!mounted || _loading || !_progressReady) return;
    final startPage =
        _pagePreviewStartPage ?? _currentReaderPageIndex(_readerPageCount ?? 1);
    if (!_progressPreviewActive) _setChapterPreview(true);
    if (!_progressPreviewActive) return;
    final applied = _previewLoadGeneration == _loadGeneration;
    Future<void>? epubCommand;
    if (applied) {
      final target = page.clamp(0, math.max(1, _readerPageCount ?? 1) - 1);
      if (!(_nativeEpub && _pagePreviewIndex == target)) {
        epubCommand = _applyChapterPage(target);
      }
    }
    final moved = applied && _paged && !_nativeEpub && _pageIndex != startPage;
    _finishChapterPreview(recordEinkPageTurn: moved, epubCommand: epubCommand);
  }

  void _cancelChapterPagePreview() {
    if (!_progressPreviewActive) return;
    final generation = _previewLoadGeneration;
    final startPage = _pagePreviewStartPage;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_progressPreviewActive) return;
      final sameChapter = generation == _loadGeneration;
      if (sameChapter) _keepChapterEndAnchor = false;
      _setState(() {
        _progressPreviewActive = false;
        _pendingChapterPreview = null;
        _chapterPreviewFraction = null;
        _pagePreviewIndex = null;
        _pagePreviewStartPage = null;
        _previewLoadGeneration = null;
      });
      if (!sameChapter) return;
      if (_paged &&
          !_nativeEpub &&
          startPage != null &&
          _pageIndex != startPage) {
        _recordEinkPageTurn();
      }
      if (!_nativeEpub) {
        _captureScrollProgress(updateTextOffset: true);
        _settleReadTime();
        unawaited(_persistProgress());
        unawaited(_maybeAiPrefetch());
      } else {
        unawaited(_persistProgress());
      }
    });
  }

  void _setChapterPreview(bool active) {
    if (!mounted) return;
    if (!active) {
      _finishChapterPreview();
      return;
    }
    if (_chapterLocalFraction == null) return;
    _pauseAutoTurn();
    _takeOverListening();
    _closeSelectionBar(clearSelection: true);
    _clearLocationHighlight();
    _saveTimer?.cancel();
    _pagePreviewStartPage ??= _currentReaderPageIndex(_readerPageCount ?? 1);
    _setState(() {
      _progressPreviewActive = true;
      _previewLoadGeneration = _loadGeneration;
    });
  }

  void _previewChapterFraction(double value) {
    if (!_progressPreviewActive) _setChapterPreview(true);
    if (!_progressPreviewActive) return;
    _pendingChapterPreview = value.clamp(0.0, 1.0);
    if (_chapterPreviewScheduled) return;
    _chapterPreviewScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _chapterPreviewScheduled = false;
      if (!mounted || !_progressPreviewActive) return;
      final pending = _pendingChapterPreview;
      _pendingChapterPreview = null;
      if (pending != null && _previewLoadGeneration == _loadGeneration) {
        _applyChapterFraction(pending);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void>? _applyChapterFraction(double value) {
    final layout = _chapterLayout;
    if (layout == null || _loading || !_progressReady) return null;
    final fraction = value.clamp(0.0, 1.0);
    if (_nativeEpub) {
      final command = _epubController.command('fraction', {
        'fraction': fraction,
        'animate': false,
      });
      unawaited(command);
      _setState(() => _chapterPreviewFraction = fraction);
      return command;
    }
    if (_paged) {
      if (layout.pages.isEmpty) return null;
      final target = (fraction * (layout.pages.length - 1)).round();
      _pagedKey.currentState?.jumpToPage(target);
      _setState(() {
        _pageIndex = target;
        _textOffset = layout.pages[target].start;
        _chapterPreviewFraction = fraction;
      });
      return null;
    } else {
      if (!_scrollController.hasClients) return null;
      final max = _joined
          ? layout.maxScroll
          : _scrollController.position.maxScrollExtent;
      _jumpScroll(max * fraction);
      _captureScrollProgress(updateTextOffset: true);
    }
    _setState(() => _chapterPreviewFraction = fraction);
    return null;
  }

  void _commitChapterFraction(double value) {
    if (!mounted || _loading || !_progressReady) return;
    final startPage =
        _pagePreviewStartPage ?? _currentReaderPageIndex(_readerPageCount ?? 1);
    // Semantic increments do not send a pointer-start callback.
    if (!_progressPreviewActive) _setChapterPreview(true);
    if (!_progressPreviewActive) return;
    final applied = _previewLoadGeneration == _loadGeneration;
    _pendingChapterPreview = null;
    Future<void>? epubCommand;
    if (applied) {
      epubCommand = _applyChapterFraction(value.clamp(0.0, 1.0));
    }
    final moved = applied && _paged && !_nativeEpub && _pageIndex != startPage;
    _finishChapterPreview(recordEinkPageTurn: moved, epubCommand: epubCommand);
  }

  void _finishChapterPreview({
    bool recordEinkPageTurn = false,
    Future<void>? epubCommand,
  }) {
    if (!_progressPreviewActive) return;
    final generation = _previewLoadGeneration;
    final sameChapter = generation == _loadGeneration;
    final pending = _pendingChapterPreview;
    _pendingChapterPreview = null;
    if (mounted && pending != null && sameChapter) {
      epubCommand ??= _applyChapterFraction(pending);
    }
    if (!mounted) return;
    if (sameChapter) _keepChapterEndAnchor = false;
    final latchEpubFraction = _nativeEpub && sameChapter && epubCommand != null;
    _setState(() {
      _progressPreviewActive = false;
      if (!latchEpubFraction) _chapterPreviewFraction = null;
      _pagePreviewIndex = null;
      _pagePreviewStartPage = null;
      _previewLoadGeneration = null;
    });
    if (recordEinkPageTurn) _recordEinkPageTurn();
    if (_nativeEpub) {
      void settleEpub() {
        if (!mounted || generation != _loadGeneration) return;
        if (_chapterPreviewFraction != null && !_progressPreviewActive) {
          _setState(() => _chapterPreviewFraction = null);
        }
        unawaited(_persistProgress());
      }

      if (epubCommand != null) {
        unawaited(epubCommand.whenComplete(settleEpub));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => settleEpub());
        WidgetsBinding.instance.ensureVisualUpdate();
      }
      return;
    }
    // Joined scroll reports its actual chapter position after layout. Save that
    // position, not an old frame's cached value.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _loadGeneration) return;
      _captureScrollProgress(updateTextOffset: true);
      _settleReadTime();
      unawaited(_persistProgress());
      unawaited(_maybeAiPrefetch());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _canFindInChapter =>
      _routeCurrent && !_findSheetOpen && !_loading && _progressReady;

  KeyEventResult _handleFindShortcut(FocusNode node, KeyEvent event) {
    final shortcut = isMacOSDesktop
        ? const SingleActivator(
            LogicalKeyboardKey.keyF,
            meta: true,
            includeRepeats: false,
          )
        : const SingleActivator(
            LogicalKeyboardKey.keyF,
            control: true,
            includeRepeats: false,
          );
    if (!_canFindInChapter ||
        _chapterLayout == null ||
        !shortcut.accepts(event, HardwareKeyboard.instance)) {
      return KeyEventResult.ignored;
    }
    unawaited(_showFind(focusQuery: true));
    return KeyEventResult.handled;
  }

  Future<void> _showFind({
    bool focusQuery = false,
    String? initialQuery,
    ReaderSearchOptions? initialOptions,
    int? targetParagraph,
    int? targetOffset,
  }) async {
    final layout = _chapterLayout;
    if (!_canFindInChapter || layout == null) return;
    final generation = ++_readerNavigationGeneration;
    final chapterId = _chapter.itemId;
    final replacement = _replacement;
    final sceneRevision = _layoutSceneRevision;
    // 重复/标点/读者反馈入口会携带段落下标与段内偏移：结果列表优先把该段中
    // 最接近该偏移的命中排在前面；用户直接关掉查找面板时回退定位到该段。
    final textBlocks = [
      for (final block in layout.blocks)
        if (!block.isTitle && !block.isImage) block,
    ];
    // AI 快照的段落下标只对应正文块；查找面板仍可搜索代码块与表格，
    // 因此把快照下标映射到 textBlocks 后再交给面板。
    final snapshotBlocks = readerSnapshotBlocks(layout);
    final targetBlock =
        targetParagraph != null &&
            targetParagraph >= 0 &&
            targetParagraph < snapshotBlocks.length
        ? snapshotBlocks[targetParagraph]
        : null;
    final preferredParagraph = targetBlock == null
        ? null
        : textBlocks.indexOf(targetBlock);
    int? targetDisplayOffset;
    if (targetBlock != null) {
      final snapshot = _currentAiView?.snapshot;
      if (snapshot != null) {
        targetDisplayOffset = layout.displayOffsetForSnapshotParagraph(
          targetParagraph!,
          targetOffset ?? 0,
          snapshot.paragraphBlockIndices,
        );
      }
    }
    final preferredOffset = targetBlock == null
        ? null
        : targetDisplayOffset ??
              targetBlock.start +
                  (targetOffset ?? 0).clamp(0, targetBlock.text.length);
    final previousFocus = isMediaDesktop
        ? FocusManager.instance.primaryFocus
        : null;
    _stopAutoTurn();
    _findSheetOpen = true;
    _readerPanelOpen = true;
    _setControlsVisible(false);
    final preset = _effectivePreset;
    final ReaderFindPanelSelection? session;
    try {
      session = await showJellySheet<ReaderFindPanelSelection>(
        context: context,
        reduceMotion: _reduceReaderMotion,
        useRawSystemInsets: true,
        surfaceWrapper: (child) => _readerOverlay(preset, child),
        builder: (_) => ReaderFindPanel(
          paragraphs: [
            for (final block in textBlocks)
              ReaderFindParagraph(start: block.start, text: block.text),
          ],
          preset: preset,
          autofocus: focusQuery,
          initialQuery:
              initialQuery ?? _chapterFindSession?.query ?? _readerSearchQuery,
          initialOptions:
              initialOptions ??
              _chapterFindSession?.options ??
              _readerSearchOptions,
          preferredParagraph: preferredParagraph,
          preferredOffset: preferredOffset,
        ),
      );
    } finally {
      _findSheetOpen = false;
      _releaseReaderPanelIfCurrent();
      // The sheet unfocuses the reader before pushing its route. Restore the
      // same node when it closes so the next shortcut reaches the reader.
      if (mounted &&
          ModalRoute.isCurrentOf(context) != false &&
          previousFocus?.context?.mounted == true) {
        previousFocus!.requestFocus();
      }
    }
    if (!mounted || _chapter.itemId != chapterId) return;
    if (session == null) {
      if (targetParagraph != null) {
        final current = _chapterLayout;
        if (current != null &&
            identical(replacement, _replacement) &&
            sceneRevision == _layoutSceneRevision) {
          final blocks = readerSnapshotBlocks(current);
          if (targetParagraph >= 0 && targetParagraph < blocks.length) {
            final block = blocks[targetParagraph];
            await _landAtOffset(block.start, end: block.end);
            if (mounted) _showMessage('已定位到所在段落');
          }
        }
      }
      return;
    }
    // Geometry changes do not change display-text offsets. Mapping a match
    // through source offsets would expand a hit inside a replacement to the
    // entire replacement, so retain its exact range while the text is stable.
    await WidgetsBinding.instance.endOfFrame;
    if (_nativeEpub && !await _awaitEpubReady(chapterId)) return;
    if (!mounted ||
        _chapter.itemId != chapterId ||
        generation != _readerNavigationGeneration) {
      return;
    }
    final current = _chapterLayout;
    if (current == null ||
        !identical(replacement, _replacement) ||
        sceneRevision != _layoutSceneRevision) {
      _showMessage('正文已更新，请重新查找');
      return;
    }
    final origin = _desktopAnchor();
    final selected = session.matches[session.selectedIndex];
    _chapterFindSession = session;
    _bookFindSession = null;
    _readerSearchQuery = session.query;
    _readerSearchOptions = session.options;
    final searchGeneration = ++_searchNavigationGeneration;
    await _landAtOffset(
      selected.start,
      end: selected.end,
      persistentHighlight: true,
      isCurrent: () => _isCurrentSearchNavigation(searchGeneration),
    );
    if (!_isCurrentSearchNavigation(searchGeneration)) return;
    _recordDesktopJump(origin);
    _setState(
      () => _searchHighlight = ReaderTextSelection(
        start: selected.start,
        end: selected.end,
      ),
    );
  }

  Future<void> _moveSearchResult(int delta) async {
    final chapterSession = _chapterFindSession;
    if (chapterSession != null && chapterSession.matches.isNotEmpty) {
      final count = chapterSession.matches.length;
      final index = (chapterSession.selectedIndex + delta + count) % count;
      final next = ReaderFindPanelSelection(
        query: chapterSession.query,
        options: chapterSession.options,
        matches: chapterSession.matches,
        selectedIndex: index,
      );
      _chapterFindSession = next;
      final searchGeneration = ++_searchNavigationGeneration;
      final match = next.matches[index];
      await _landAtOffset(
        match.start,
        end: match.end,
        persistentHighlight: true,
        isCurrent: () => _isCurrentSearchNavigation(searchGeneration),
      );
      if (_isCurrentSearchNavigation(searchGeneration)) {
        _setState(
          () => _searchHighlight = ReaderTextSelection(
            start: match.start,
            end: match.end,
          ),
        );
      }
      return;
    }
    final bookSession = _bookFindSession;
    if (bookSession == null || bookSession.hits.isEmpty) return;
    final count = bookSession.hits.length;
    final index = (bookSession.selectedIndex + delta + count) % count;
    final nextSession = ReaderFullSearchPanelSelection(
      query: bookSession.query,
      options: bookSession.options,
      hits: bookSession.hits,
      selectedIndex: index,
    );
    _bookFindSession = nextSession;
    final generation = ++_readerNavigationGeneration;
    final searchGeneration = ++_searchNavigationGeneration;
    final selection = await _navigateFullSearchHit(
      nextSession,
      nextSession.hits[index],
      generation,
      searchGeneration: searchGeneration,
    );
    if (_isCurrentSearchNavigation(searchGeneration) &&
        generation == _readerNavigationGeneration &&
        identical(_bookFindSession, nextSession) &&
        selection != null) {
      _setState(() => _searchHighlight = selection);
    }
  }

  Future<void> _reopenSearchResults() async {
    final chapterSession = _chapterFindSession;
    if (chapterSession != null) {
      await _showFind(
        initialQuery: chapterSession.query,
        initialOptions: chapterSession.options,
      );
      return;
    }
    final bookSession = _bookFindSession;
    if (bookSession != null) {
      await _showFullSearch(
        initialQuery: bookSession.query,
        initialOptions: bookSession.options,
      );
    }
  }

  void _closeSearchSession() {
    ++_searchNavigationGeneration;
    _locationHighlightTimer?.cancel();
    _setState(() {
      _chapterFindSession = null;
      _bookFindSession = null;
      _searchHighlight = null;
      _locationHighlight = null;
    });
  }

  bool _isCurrentSearchNavigation(int generation) =>
      mounted && generation == _searchNavigationGeneration;

  Future<ReaderBookmark?> _addBookmark({ReaderTextSelection? selection}) async {
    final layout = _chapterLayout;
    if (_loading || !_progressReady || layout == null) return null;
    _captureScrollProgress(updateTextOffset: true);
    final offset = selection?.start ?? _textOffset;
    final block = layout.blockAtOffset(offset);
    // The chapter top is the title block, so excerpting from the current
    // offset alone would store the chapter title instead of body text. Keep
    // the saved position and take the excerpt from the first body paragraph.
    ReaderContentBlock? excerptBlock;
    if (selection == null && (block?.isTitle ?? false)) {
      for (final candidate in layout.blocks) {
        if (candidate.start < offset ||
            candidate.isTitle ||
            candidate.isImage ||
            candidate.lines.isEmpty) {
          continue;
        }
        excerptBlock = candidate;
        break;
      }
    }
    final start = excerptBlock?.start ?? offset;
    final end = selection?.end ?? excerptBlock?.end ?? block?.end ?? offset;
    final excerpt = layout.textInRange(start, end).trim();
    final bookmark = ReaderBookmark(
      bookId: widget.bookId,
      chapterId: _chapter.itemId,
      title: _chapter.title,
      text: excerpt.length > 240 ? excerpt.substring(0, 240) : excerpt,
      sourceOffset: layout.sourceOffsetForDisplay(offset),
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _bookmarkStore.add(bookmark, preserveExisting: true);
    return bookmark;
  }

  Future<void> _addCurrentBookmark() async {
    try {
      final mark = await _addBookmark();
      if (mounted) _showMessage(mark == null ? '正文尚未就绪，请稍后添加书签' : '已添加书签');
    } catch (_) {
      if (mounted) _showMessage('书签保存失败，请重试');
    }
  }

  Future<void> _shareBook() async {
    if (widget.localOnly || _readerBookIsImported) return;
    final outcome = await SharePlusLite.share(
      title: widget.title,
      text:
          '${widget.title}\nhttps://fanqienovel.com/page/${Uri.encodeComponent(widget.bookId)}',
    );
    if (mounted && outcome == ShareLaunchOutcome.unavailable) {
      _showMessage('暂时无法打开系统分享面板');
    }
  }

  Future<void> _showClassicMore() async {
    _pauseAutoTurn();
    _readerPanelOpen = true;
    final preset = _effectivePreset;
    final Object? action;
    try {
      action = await showModalBottomSheet<Object>(
        context: context,
        useRootNavigator: true,
        useSafeArea: true,
        isScrollControlled: true,
        backgroundColor: preset.paletteOf(context).panelColor,
        constraints: const BoxConstraints(maxWidth: 560),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        sheetAnimationStyle: _reduceReaderMotion
            ? AnimationStyle.noAnimation
            : null,
        builder: (sheetContext) => _readerOverlay(
          preset,
          SafeArea(
            top: false,
            child: FutureBuilder<BookDetail>(
              future: _loadReaderBookDetail(),
              builder: (context, snapshot) => ReaderClassicMoreSheet(
                title: widget.title,
                author: snapshot.data?.author.name.isNotEmpty == true
                    ? snapshot.data!.author.name
                    : _shelfEntry.author,
                onAuthor:
                    _canOpenReaderAuthor &&
                        snapshot.data?.author.id.trim().isNotEmpty == true
                    ? () => Navigator.pop(sheetContext, snapshot.data!.author)
                    : null,
                cover: widget.cover,
                preset: preset,
                canBookmark:
                    !_loading && _progressReady && _chapterLayout != null,
                canSearch: _chapters.isNotEmpty,
                canDetails: _canOpenReaderDetails,
                canRefreshChapter: _canRefreshCurrentOnlineChapter,
                refreshingChapter: _refreshingCurrentChapter,
              ),
            ),
          ),
        ),
      );
    } finally {
      _releaseReaderPanelIfCurrent();
    }
    if (!mounted) return;
    switch (action) {
      case 'details':
        await _openReaderDetails();
      case BookAuthor author:
        await _openReaderAuthor(author);
      case 'bookmarks':
        await _showBookmarks();
      case 'bookmark':
        await _addCurrentBookmark();
      case 'search':
        await _showFullSearch();
      case 'refresh-chapter':
        await _refreshCurrentOnlineChapter();
    }
  }

  Future<void> _showBookmarks() async {
    final generation = ++_readerNavigationGeneration;
    _pauseAutoTurn();
    _readerPanelOpen = true;
    _setControlsVisible(false);
    final preset = _effectivePreset;
    final ReaderBookmark? mark;
    try {
      mark = await showJellySheet<ReaderBookmark>(
        context: context,
        reduceMotion: _reduceReaderMotion,
        useRawSystemInsets: true,
        surfaceWrapper: (child) => _readerOverlay(preset, child),
        builder: (_) => ReaderBookmarksPanel(
          bookId: widget.bookId,
          preset: preset,
          store: _bookmarkStore,
          onAdd: _addBookmark,
        ),
      );
    } finally {
      _releaseReaderPanelIfCurrent();
    }
    final selectedMark = mark;
    if (!mounted ||
        selectedMark == null ||
        generation != _readerNavigationGeneration) {
      return;
    }
    final previous = _bookmarkNavigationTask;
    final task = () async {
      try {
        await previous;
      } catch (_) {
        // A failed earlier navigation must not poison the latest request.
      }
      if (!mounted || generation != _readerNavigationGeneration) return;
      final origin = _desktopAnchor();
      await _navigateBookmark(selectedMark, generation);
      if (generation == _readerNavigationGeneration) _recordDesktopJump(origin);
    }();
    _bookmarkNavigationTask = task;
    try {
      await task;
    } catch (_) {
      if (mounted && generation == _readerNavigationGeneration) {
        _showMessage('书签暂时无法打开，请重试');
      }
    } finally {
      if (identical(task, _bookmarkNavigationTask)) {
        _bookmarkNavigationTask = null;
      }
    }
  }

  Future<void> _navigateBookmark(ReaderBookmark mark, int generation) async {
    final target = _chapters.indexWhere((c) => c.itemId == mark.chapterId);
    if (target < 0) {
      _showMessage('目录中已找不到这条书签的章节');
      return;
    }
    _takeOverListening();
    if (target != _index) {
      await _jumpToChapter(target, navigationGeneration: generation);
    }
    if (!mounted ||
        generation != _readerNavigationGeneration ||
        _chapter.itemId != mark.chapterId ||
        _error != null) {
      return;
    }
    // Chapter loading completes before the layout's restore callback. Wait for
    // that actual frame, otherwise its restore would overwrite the bookmark.
    await _awaitChapterLayoutReady();
    if (_nativeEpub && !await _awaitEpubReady(mark.chapterId)) return;
    if (!mounted ||
        generation != _readerNavigationGeneration ||
        _chapter.itemId != mark.chapterId) {
      return;
    }
    final layout = _chapterLayout;
    if (layout == null || !_progressReady) {
      _showMessage('正文尚未就绪，请稍后打开书签');
      return;
    }
    final offset = layout.displayOffsetForSource(mark.sourceOffset);
    final block = layout.blockAtOffset(offset);
    await _landAtOffset(offset, end: block?.end);
  }

  Future<void> _landAtOffset(
    int offset, {
    double? joinedScroll,
    int? end,
    bool persistentHighlight = false,
    bool Function()? isCurrent,
  }) async {
    final layout = _chapterLayout;
    if (layout == null || !_progressReady || _loading) return;
    _takeOverListening();
    _closeSelectionBar(clearSelection: true);
    final start = offset.clamp(0, layout.textLength);
    if (_nativeEpub) {
      await _epubGoDisplayOffset(start);
      if (!mounted || isCurrent?.call() == false) return;
    } else if (_paged) {
      _pagedKey.currentState?.followPage(layout.pageForOffset(start));
    } else {
      _jumpScroll(joinedScroll ?? layout.scrollForTextOffset(start));
    }
    // Reuse the non-layout-affecting selection paint, not its handles/menu.
    _locationHighlightTimer?.cancel();
    _setState(() {
      // followPage may synchronously report the destination page and replace
      // _textOffset with its start. Keep the exact hit as the restore anchor:
      // late paragraph bubbles can push this hit onto a different page.
      _textOffset = start;
      _keepChapterEndAnchor = false;
      if (_paged && !_nativeEpub) _pageIndex = layout.pageForOffset(start);
      final stop = (end ?? start + 1).clamp(start, layout.textLength);
      _locationHighlight = stop > start
          ? ReaderTextSelection(start: start, end: stop)
          : null;
    });
    if (persistentHighlight) {
      _locationHighlightTimer = null;
    } else {
      _locationHighlightTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) _clearLocationHighlight();
      });
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        isCurrent?.call() == false ||
        !identical(_chapterLayout, layout)) {
      return;
    }
    _captureScrollProgress(updateTextOffset: true);
    await _persistProgress();
  }

  /// Waits until the foreground chapter layout is measured (including sliced
  /// layouts) and its post-frame restore/ready callback has run. Navigation
  /// callers that land at an offset need the layout, not just the loaded text.
  Future<void> _awaitChapterLayoutReady() async {
    if (_nativeEpub) {
      await WidgetsBinding.instance.endOfFrame;
      return;
    }
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (mounted) {
      if (_error != null) return;
      // An empty replaced body renders its notice without laying out text or
      // posting the layout-ready frame; waiting for that frame would stall
      // navigation until the timeout.
      if (_replacement?.bodyIsEmpty(_chapter.title) == true) return;
      if (!_loading &&
          _progressReady &&
          _chapterLayout != null &&
          _foregroundLayoutJob == null) {
        return;
      }
      if (DateTime.now().isAfter(deadline)) return;
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  Widget _readerOverlay(ReaderThemePreset preset, Widget child) =>
      RawSystemInsets(
        child: Theme(
          data: preset.theme(Theme.of(context)),
          child: PerformanceScope(
            preferences: preset.isEink
                ? const PerformancePreferences(enabled: true)
                : PerformanceScope.of(context),
            explicitReduceMotion: _reduceReaderMotion,
            child: child,
          ),
        ),
      );

  void _clearLocationHighlight() {
    _locationHighlightTimer?.cancel();
    if (_locationHighlight != null) {
      _setState(() => _locationHighlight = null);
    }
  }
}
