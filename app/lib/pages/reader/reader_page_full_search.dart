part of '../reader_page.dart';

/// Full-book lookup uses the chapter cache/loader without changing the active
/// chapter, history or progress. Only choosing a hit enters reader navigation.
extension _ReaderPageFullSearch on _ReaderPageState {
  Future<void> _showFullSearch({
    String initialQuery = '',
    ReaderSearchOptions? initialOptions,
  }) async {
    if (_chapters.isEmpty) return;
    final generation = ++_readerNavigationGeneration;
    _pauseAutoTurn();
    _takeOverListening();
    _setControlsVisible(false);
    try {
      await _replacementStore.load();
    } catch (_) {
      if (mounted && generation == _readerNavigationGeneration) {
        _showMessage('替换设置暂时无法读取，请重试');
      }
      return;
    }
    if (!mounted || generation != _readerNavigationGeneration) return;
    final bookConfig = ReaderStyleStore.instance.book(widget.bookId);
    final storedSnapshot = _replacementStore.snapshot;
    final snapshot = bookConfig.flag('useReplaceRule', true)
        ? storedSnapshot
        : TextReplacementSnapshot(
            enabled: false,
            rules: storedSnapshot.rules,
            revision: storedSnapshot.revision,
          );
    final preset = _effectivePreset;
    var active = true;
    ReaderFullSearchPanelSelection? session;
    _readerPanelOpen = true;
    try {
      session = await showJellySheet<ReaderFullSearchPanelSelection>(
        context: context,
        reduceMotion: _reduceReaderMotion,
        useRawSystemInsets: true,
        surfaceWrapper: (child) => _readerOverlay(preset, child),
        builder: (_) => ReaderFullSearchPanel(
          chapters: _chapters,
          preset: preset,
          initialQuery: initialQuery,
          initialOptions:
              initialOptions ??
              _bookFindSession?.options ??
              const ReaderSearchOptions(),
          loadChapter: (chapter) async =>
              throw StateError('Search requires cancellation context'),
          loadChapterForSearch: (chapter, cancellation) async {
            if (!mounted || !active) throw StateError('Search closed');
            final loaded = await _chapterTextForSearch(chapter, cancellation);
            cancellation.throwIfCancelled();
            if (!mounted || !active) throw StateError('Search closed');
            final content = ChapterContent.fromCacheText(loaded.text);
            // Compose with the reader's actual source->display pipeline. This
            // does not request AI generation or invoke _replaceContent, which
            // owns cancellation state for the currently displayed chapter.
            final view = await AiReadingController.instance.viewFor(
              bookId: widget.bookId,
              chapterId: chapter.itemId,
              chapterTitle: chapter.title,
              content: content,
              customSnapshot: snapshot,
              temporaryOriginal: _aiTemporaryOriginal,
              previewSourceStart: chapter.itemId == _chapter.itemId
                  ? _aiPreviewSourceStart
                  : null,
              previewSourceEnd: chapter.itemId == _chapter.itemId
                  ? _aiPreviewSourceEnd
                  : null,
              replacementEngine: widget.replacementEngine,
              replacementContext: _replacementContext,
            );
            cancellation.throwIfCancelled();
            return ReaderContentConfig.transformReplacement(
              view.composition.replacement,
              bookConfig,
            );
          },
        ),
      );
    } finally {
      active = false;
      _releaseReaderPanelIfCurrent();
    }
    final selectedSession = session;
    if (!mounted ||
        selectedSession == null ||
        generation != _readerNavigationGeneration) {
      return;
    }
    final origin = _desktopAnchor();
    final selected = selectedSession.hits[selectedSession.selectedIndex];
    _bookFindSession = selectedSession;
    _chapterFindSession = null;
    final searchGeneration = ++_searchNavigationGeneration;
    ReaderTextSelection? validSelection;
    // Serialize with bookmarks as both use the same chapter navigation path.
    final previous = _bookmarkNavigationTask;
    final task = () async {
      try {
        await previous;
      } catch (_) {
        // A failed earlier navigation must not prevent the newest selection.
      }
      if (!mounted ||
          generation != _readerNavigationGeneration ||
          searchGeneration != _searchNavigationGeneration) {
        return;
      }
      validSelection = await _navigateFullSearchHit(
        selectedSession,
        selected,
        generation,
        searchGeneration: searchGeneration,
      );
    }();
    _bookmarkNavigationTask = task;
    try {
      await task;
    } catch (_) {
      if (mounted && generation == _readerNavigationGeneration) {
        _showMessage('搜索结果暂时无法打开，请重试');
      }
    } finally {
      if (identical(_bookmarkNavigationTask, task)) {
        _bookmarkNavigationTask = null;
      }
    }
    final selection = validSelection;
    if (mounted &&
        generation == _readerNavigationGeneration &&
        searchGeneration == _searchNavigationGeneration &&
        identical(_bookFindSession, selectedSession) &&
        selection != null) {
      _recordDesktopJump(origin);
      _setState(() => _searchHighlight = selection);
    }
  }

  Future<ReaderTextSelection?> _navigateFullSearchHit(
    ReaderFullSearchPanelSelection session,
    ReaderFullSearchHit hit,
    int generation, {
    required int searchGeneration,
  }) async {
    bool isCurrent() =>
        mounted &&
        generation == _readerNavigationGeneration &&
        searchGeneration == _searchNavigationGeneration &&
        identical(_bookFindSession, session) &&
        session.selectedIndex >= 0 &&
        session.selectedIndex < session.hits.length &&
        identical(session.hits[session.selectedIndex], hit);

    if (!isCurrent()) return null;
    final target = _chapters.indexWhere((c) => c.itemId == hit.chapterId);
    if (target < 0) {
      _showMessage('目录中已找不到这条结果的章节');
      return null;
    }
    // Ordinary next/previous navigation is independent of the bookmark queue.
    // Wait for it before taking the lock, even if its destination is this hit.
    while (_chapterNavigationCompletion != null) {
      await _chapterNavigationCompletion!.future;
      if (!isCurrent()) return null;
    }
    if (!isCurrent()) return null;
    _takeOverListening();
    if (target != _index) {
      await _jumpToChapter(
        target,
        navigationGeneration: generation,
        isCurrent: isCurrent,
      );
    }
    if (!isCurrent()) return null;
    if (_chapter.itemId != hit.chapterId || _error != null) {
      _showMessage(_error != null ? '目标章节加载失败，请重试' : '搜索结果暂时无法打开，请重试');
      return null;
    }
    // Wait for chapter restore before positioning the selected hit.
    await _awaitChapterLayoutReady();
    if (!isCurrent()) return null;
    if (_nativeEpub) {
      final ready = await _awaitEpubReady(hit.chapterId);
      if (!ready || !isCurrent()) return null;
    }
    if (_chapter.itemId != hit.chapterId) {
      return null;
    }
    final layout = _chapterLayout;
    if (layout == null || !_progressReady || _loading) {
      _showMessage('正文尚未就绪，请稍后重新搜索');
      return null;
    }
    if (!hit.matchesSource(_replacement?.source ?? _chapterContent)) {
      _showMessage('正文已更新，请重新搜索');
      return null;
    }

    ReaderTextSelection? currentSelection() {
      final currentLayout = _chapterLayout;
      if (currentLayout == null ||
          !_progressReady ||
          _loading ||
          _chapter.itemId != hit.chapterId ||
          !hit.matchesSource(_replacement?.source ?? _chapterContent)) {
        return null;
      }
      final anchor = currentLayout.displayOffsetForSource(
        hit.sourceParagraphStart,
      );
      final block = currentLayout.blockAtOffset(anchor);
      // Use the source anchor to locate the paragraph, then its exact local
      // display range. A lossy source round trip of the hit itself can expand
      // an in-replacement match to the entire replacement.
      final range = block == null || block.isTitle || block.isImage
          ? null
          : hit.displayRange(block.text, block.start);
      if (range == null) return null;
      return ReaderTextSelection(start: range.start, end: range.end);
    }

    final selection = currentSelection();
    if (selection == null) {
      _showMessage('正文已更新，请重新搜索');
      return null;
    }
    await _landAtOffset(
      selection.start,
      end: selection.end,
      persistentHighlight: true,
      isCurrent: isCurrent,
    );
    if (!isCurrent()) return null;
    if (_chapter.itemId != hit.chapterId || _error != null) return null;
    final landedSelection = currentSelection();
    if (landedSelection == null ||
        landedSelection.start != selection.start ||
        landedSelection.end != selection.end) {
      _showMessage('正文已更新，请重新搜索');
      return null;
    }
    return landedSelection;
  }
}
