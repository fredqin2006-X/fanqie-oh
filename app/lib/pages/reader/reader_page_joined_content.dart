part of '../reader_page.dart';

class _JoinedLoadCancelled implements Exception {
  const _JoinedLoadCancelled();
}

extension _ReaderJoinedContent on _ReaderPageState {
  bool get _joined =>
      !_paged &&
      _preferences.textLayoutMode == ReaderTextLayoutMode.horizontal &&
      _preferences.scrollChapterMode == ReaderScrollChapterMode.joined;
  double _joinedScrollRemainder(ReaderLayoutSpec spec) {
    final previous = _chapterLayout;
    final position = _joinedKey.currentState?.position;
    if (!_joined || previous?.spec != spec || position?.index != _index) {
      return 0;
    }
    return position!.scroll - previous!.scrollForTextOffset(_textOffset);
  }

  void _scheduleJoinedAiRefresh() {
    if (!_joined) return;
    if (_nativeEpub) {
      _epubPreparedChapters.clear();
      _epubProjectionLayout = null;
      return;
    }
    _joinedAiRefreshTimer?.cancel();
    _joinedAiRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final state = _joinedKey.currentState;
      if (state != null) unawaited(state.refreshChapters());
    });
  }

  void _jumpScroll(double offset) {
    if (_joined && _joinedKey.currentState != null) {
      _joinedKey.currentState!.jumpToChapterOffset(_index, offset);
    } else if (_scrollController.hasClients) {
      final target = offset.clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    }
  }

  Future<JoinedReaderChapter> _loadJoinedChapter(
    int index,
    ReaderLayoutSpec spec, {
    bool Function()? isCancelled,
  }) async {
    final chapter = _chapters[index];
    while (true) {
      void ensureActive() {
        if (!mounted) throw StateError('Reader disposed');
        if (isCancelled?.call() ?? false) {
          throw const _JoinedLoadCancelled();
        }
      }

      try {
        ensureActive();
        final highlightRevision = ReaderHighlightRuleStore.instance.revision;
        final characterRevision = ReaderCharacterStore.instance.revision;
        final store = _underlineStore;
        final underlineRevision = store.changes.value;
        bool snapshotChanged() =>
            ReaderHighlightRuleStore.instance.revision != highlightRevision ||
            ReaderCharacterStore.instance.revision != characterRevision ||
            store.changes.value != underlineRevision;

        final ideasFuture = _joinedIdeas(chapter);
        final marksFuture = _joinedMarks(chapter);
        final loaded = await _chapterText(chapter);
        ensureActive();
        if (snapshotChanged()) continue;
        final content = ChapterContent.fromCacheText(loaded.text);
        if (!_nativeEpub &&
            content.withoutLeadingTitle(chapter.title).isEmpty) {
          throw ApiException('正文为空');
        }
        await _replacementStore.load();
        ensureActive();
        final bookConfig = ReaderStyleStore.instance.book(widget.bookId);
        final storedSnapshot = _replacementStore.snapshot;
        final snapshot = bookConfig.flag('useReplaceRule', true)
            ? storedSnapshot
            : TextReplacementSnapshot(
                enabled: false,
                rules: storedSnapshot.rules,
                revision: storedSnapshot.revision,
              );
        final view = await AiReadingController.instance.viewFor(
          bookId: widget.bookId,
          chapterId: chapter.itemId,
          chapterTitle: chapter.title,
          content: content,
          customSnapshot: snapshot,
          temporaryOriginal: _aiTemporaryOriginal,
          previewSourceStart: index == _index ? _aiPreviewSourceStart : null,
          previewSourceEnd: index == _index ? _aiPreviewSourceEnd : null,
          replacementEngine: widget.replacementEngine,
          replacementContext: _replacementContext,
        );
        ensureActive();
        final replacement = ReaderContentConfig.transformReplacement(
          view.composition.replacement,
          bookConfig,
        );
        final ideas = await ideasFuture;
        ensureActive();
        final marks = await marksFuture;
        ensureActive();
        if (snapshotChanged()) continue;
        final bubblesVisible = _preferences.showParagraphBubbles;
        final layout =
            _takePreparedLayoutFor(
              chapter: chapter,
              spec: spec,
              bubblesVisible: bubblesVisible,
              contentText: loaded.text,
              replacement: replacement,
              ideas: ideas,
              underlines: marks.ids,
              paragraphUnderlineColors: marks.paragraphColors,
            ) ??
            await _measureLayoutInSlices(
              _createChapterLayoutBuilder(
                chapter: chapter,
                content: content,
                replacement: replacement,
                spec: spec,
                ideas: ideas,
                underlines: marks.ids,
                underlineColors: marks.paragraphColors,
                bubblesVisible: bubblesVisible,
                bubbleBuilder: bubblesVisible
                    ? (paraIndex, count, variant) => ReaderParagraphBubble(
                        count: count,
                        metrics: ReaderBubbleMetrics.forFontSize(
                          spec.textScaler.scale(spec.bodyStyle.fontSize!),
                          variant: variant,
                        ),
                        preset: _effectivePreset,
                        // Read the live palette: a paint-only restyle rebuilds
                        // bubbles through this saved builder after colors change.
                        textColor: _displayPreferences.effectiveTextColor,
                        onTap: () => unawaited(
                          _showIdeas(
                            focusParaIndex: paraIndex,
                            sourceChapter: chapter,
                            sourceIdeas: ideas,
                          ),
                        ),
                      )
                    : null,
              ),
              isCancelled: () =>
                  !mounted ||
                  (isCancelled?.call() ?? false) ||
                  snapshotChanged(),
            );
        ensureActive();
        if (snapshotChanged()) continue;
        if (layout.highlightRuleRevision != highlightRevision ||
            layout.characterRuleRevision != characterRevision) {
          continue;
        }
        return JoinedReaderChapter(
          loaded.text,
          content,
          replacement,
          layout,
          ideas: ideas,
          underlines: marks.ids,
          paragraphUnderlineColors: {
            for (final entry in marks.paragraphColors.entries)
              entry.key: Color(entry.value),
          },
          rangeUnderlines: marks.ranges,
          displayRevision: view.composition.displayRevision,
          sceneRevision: _readerSceneRevision,
          aiView: view,
        );
      } on _JoinedLoadCancelled {
        if (!mounted) throw StateError('Reader disposed');
        if (isCancelled?.call() ?? false) rethrow;
        // Rule or underline state changed while this chapter was loading.
        // Restart with a fresh snapshot so stale decorations never publish.
        continue;
      }
    }
  }

  Future<ReaderChapterLayout> _measureLayoutInSlices(
    ReaderChapterLayoutBuilder builder, {
    bool Function()? isCancelled,
  }) async {
    final watch = Stopwatch()..start();
    while (true) {
      if (!mounted) throw StateError('Reader disposed');
      if (isCancelled?.call() ?? false) throw const _JoinedLoadCancelled();
      watch.reset();
      while (!builder.isDone && watch.elapsedMilliseconds < 5) {
        builder.step(maxElements: 6);
        if (isCancelled?.call() ?? false) {
          throw const _JoinedLoadCancelled();
        }
      }
      if (builder.isDone) return builder.result!;
      if (!mounted) throw StateError('Reader disposed');
      if (isCancelled?.call() ?? false) throw const _JoinedLoadCancelled();
      final frame = Completer<void>();
      WidgetsBinding.instance.scheduleFrameCallback((_) {
        if (!frame.isCompleted) frame.complete();
      });
      WidgetsBinding.instance.scheduleFrame();
      await frame.future;
    }
  }

  Future<ChapterIdeas> _joinedIdeas(Chapter chapter) async {
    if (!_paragraphCommentsEnabled) return ChapterIdeas.empty;
    if (widget.localOnly ||
        widget.ideasLoader == null && widget.chapterCache != null) {
      return ChapterIdeas.empty;
    }
    final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
    final cached = _ideasCache[cacheKey];
    if (cached?.version == chapter.version) return cached!.ideas;
    try {
      final ideas = await (widget.ideasLoader ?? _defaultIdeas)(chapter.itemId);
      if (mounted) {
        _ideasCache[cacheKey] = (version: chapter.version, ideas: ideas);
        while (_ideasCache.length > 12) {
          _ideasCache.remove(_ideasCache.keys.first);
        }
      }
      return ideas;
    } catch (_) {
      return ChapterIdeas.empty;
    }
  }

  Future<
    ({
      Set<int> ids,
      Map<int, int> paragraphColors,
      List<ReaderRangeUnderline> ranges,
    })
  >
  _joinedMarks(Chapter chapter) async {
    if (widget.underlineStore == null && !ReaderUnderlineStore.hiveReady) {
      return (
        ids: <int>{},
        paragraphColors: <int, int>{},
        ranges: <ReaderRangeUnderline>[],
      );
    }
    final store = _underlineStore;
    final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
    ({
      Set<int> ids,
      Map<int, int> paragraphColors,
      List<ReaderRangeUnderline> ranges,
    })?
    last;
    for (var attempt = 0; attempt < 8; attempt++) {
      if (!mounted) break;
      final revision = store.changes.value;
      final cached = _underlineCache[cacheKey];
      if (cached?.version == chapter.version && cached?.revision == revision) {
        return (
          ids: cached!.ids,
          paragraphColors: cached.paragraphColors,
          ranges: cached.ranges,
        );
      }
      try {
        final saved = await store.load(widget.bookId, chapter.itemId);
        final ranges = await store.loadRanges(widget.bookId, chapter.itemId);
        if (store.changes.value != revision) continue;
        final ids = {for (final mark in saved.values) mark.id};
        final paragraphColors = {
          for (final mark in saved.values)
            if (mark.color != null) mark.id: mark.color!,
        };
        last = (ids: ids, paragraphColors: paragraphColors, ranges: ranges);
        if (mounted && store.changes.value == revision) {
          _underlineCache[cacheKey] = (
            revision: revision,
            version: chapter.version,
            ids: ids,
            paragraphColors: paragraphColors,
            ranges: ranges,
          );
          while (_underlineCache.length > 12) {
            _underlineCache.remove(_underlineCache.keys.first);
          }
        }
        return last;
      } catch (_) {
        if (store.changes.value != revision) continue;
        return (
          ids: <int>{},
          paragraphColors: <int, int>{},
          ranges: <ReaderRangeUnderline>[],
        );
      }
    }
    return last ??
        (
          ids: <int>{},
          paragraphColors: <int, int>{},
          ranges: <ReaderRangeUnderline>[],
        );
  }

  Future<JoinedReaderChapter?> _refreshJoinedChapterMarks(
    int index,
    ReaderLayoutSpec spec,
    JoinedReaderChapter current,
    bool Function() isCancelled,
  ) async {
    if (!mounted || isCancelled() || index < 0 || index >= _chapters.length) {
      return null;
    }
    final chapter = _chapters[index];
    final marks = await _joinedMarks(chapter);
    if (!mounted || isCancelled()) return null;
    final paragraphColors = {
      for (final entry in marks.paragraphColors.entries)
        entry.key: Color(entry.value),
    };
    final underlinesChanged =
        !setEquals(marks.ids, current.underlines) ||
        !mapEquals(paragraphColors, current.paragraphUnderlineColors);
    final rangesChanged = !_sameRangeUnderlines(
      marks.ranges,
      current.rangeUnderlines,
    );
    if (!underlinesChanged && !rangesChanged) return null;
    if (!underlinesChanged) {
      return current.withMarks(rangeUnderlines: marks.ranges);
    }
    return _loadJoinedChapter(index, spec, isCancelled: isCancelled);
  }

  void _onJoinedPosition(JoinedReaderPosition position, {int? sourceOffset}) {
    if (!mounted || !_joined || !_progressReady || _changingChapter) return;
    if (_layoutInTransition) return;
    final changed = position.index != _index;
    if (position.index != _index) {
      _resetAutoRead();
      _settleReadTime();
      _pauseListenFollow();
      _closeSelectionBar(clearSelection: true);
      _clearLocationHighlight();
      _replacementCancellation?.cancel();
      AiReadingController.instance.cancelPrefetch();
      final chapter = position.chapter;
      _setState(() {
        _index = position.index;
        ++_loadGeneration;
        _progressPreviewActive = false;
        _pendingChapterPreview = null;
        _chapterPreviewFraction = null;
        _pagePreviewIndex = null;
        _pagePreviewStartPage = null;
        _previewLoadGeneration = null;
        _content = chapter.text;
        _chapterContent = chapter.content;
        _replacement = chapter.replacement;
        _aiView = chapter.aiView;
        _aiRevision = chapter.displayRevision;
        _layoutDisplayRevision = chapter.displayRevision;
        _aiPreviewSourceStart = null;
        _aiPreviewSourceEnd = null;
        _keepChapterEndAnchor = false;
        _chapterLayout = chapter.layout;
        _ideas = chapter.ideas;
        _followDesktopChapter(joinedIdeas: chapter.ideas);
        _underlines = chapter.underlines;
        _paragraphUnderlineColors = {
          for (final entry in chapter.paragraphUnderlineColors.entries)
            entry.key: entry.value.toARGB32(),
        };
        _rangeUnderlines = chapter.rangeUnderlines;
        _layoutIdeasRevision = ++_ideasRevision;
        _layoutUnderlineRevision = ++_underlineRevision;
        _layoutSceneRevision = chapter.sceneRevision;
        if (chapter.sceneRevision != _readerSceneRevision) {
          final oldOffset = sourceOffset == null
              ? chapter.layout.textOffsetAtScroll(position.scroll)
              : chapter.layout.displayOffsetForSource(sourceOffset);
          _savedPosition = {
            'chapterId': _chapter.itemId,
            'positionVersion': 2,
            'textOffset': chapter.layout.sourceOffsetForDisplay(oldOffset),
          };
          _needsRestore = true;
          _requestedStartAtEnd = false;
          _progressReady = false;
        }
        _narrationRange = null;
      });
      _saveTimer?.cancel();
    }
    _lastPosition = position.scroll;
    _lastMaxScroll = position.chapter.layout.maxScroll;
    if (_settingsPreviewSourceOffset == null) {
      _textOffset = sourceOffset == null
          ? position.chapter.layout.textOffsetAtScroll(position.scroll)
          : position.chapter.layout.displayOffsetForSource(sourceOffset);
    }
    if (changed && sourceOffset == null) unawaited(_persistProgress());
  }

  Widget _buildJoinedContent(
    ReaderChapterLayout layout,
    ReaderSelectionScope scope,
  ) {
    final adjacentScopes = <ReaderChapterLayout, ReaderSelectionScope>{};
    return ReaderJoinedScroll(
      key: _joinedKey,
      controller: _scrollController,
      index: _index,
      chapter: JoinedReaderChapter(
        _content,
        _chapterContent,
        _replacement,
        layout,
        ideas: _ideas,
        underlines: _underlines,
        paragraphUnderlineColors: {
          for (final entry in _paragraphUnderlineColors.entries)
            entry.key: Color(entry.value),
        },
        rangeUnderlines: _rangeUnderlines,
        displayRevision: _aiRevision,
        sceneRevision: _layoutSceneRevision,
        aiView: _currentAiView,
      ),
      chapterCount: _chapters.length,
      showParagraphBubbles: _preferences.showParagraphBubbles,
      loader: _loadJoinedChapter,
      cancellableLoader: (index, spec, isCancelled) =>
          _loadJoinedChapter(index, spec, isCancelled: isCancelled),
      marksRefresher: _refreshJoinedChapterMarks,
      onChapterComments: (index, chapter) => unawaited(
        _showIdeas(
          focusParaIndex: chapter.ideas.paragraphs.last.paraIndex,
          sourceChapter: _chapters[index],
          sourceIdeas: chapter.ideas,
        ),
      ),
      onPosition: (position) {
        // Rebuilding the highlight reports the top visible chapter again.
        // Keep the selected chapter active until the mouse selection ends
        // or the reader actually scrolls.
        if (_mouseSelection &&
            _selection != null &&
            _mouseSelectionScroll == _scrollController.offset) {
          return;
        }
        _onJoinedPosition(position);
      },
      onDragStart: () {
        _closeSelectionBar(clearSelection: true);
        _hideControlsOnDrag();
      },
      blockBuilder: (index, chapterLayout, block) {
        final active = index == _index;
        bool activate() {
          if (_index == index) return true;
          final state = _joinedKey.currentState;
          final chapter = state?.chapterAt(index);
          if (state == null || chapter == null) return false;
          _onJoinedPosition(
            JoinedReaderPosition(
              index,
              chapter,
              (_scrollController.offset - state.chapterStart(index)).clamp(
                0,
                double.infinity,
              ),
              state.chapterStart(index),
            ),
          );
          return _index == index && _progressReady;
        }

        return ReaderBlockContent(
          block: block,
          spec: chapterLayout.spec,
          imageProviderFactory: widget.imageProviderFactory,
          // Adjacent chapters need dialogue marks too, but must not register
          // their paragraph indices in the active chapter's selection map.
          selectionScope: active
              ? scope
              : _preferences.dialogueHighlight || isMediaDesktop
              ? adjacentScopes.putIfAbsent(
                  chapterLayout,
                  () => _marksScopeFor(
                    _effectivePreset,
                    chapterLayout,
                    active: false,
                    activateForMouse: activate,
                  ),
                )
              : null,
          selection: active ? _paintedSelection : null,
          rangeUnderlines: active ? _displayRangeUnderlines : const [],
          narrationRange: active ? _narrationRange : null,
          onParagraphLongPress: (block, global) {
            if (!activate()) return;
            unawaited(_onParagraphLongPress(block, global));
          },
          onParagraphLongPressMoveUpdate: active
              ? _onParagraphLongPressMoveUpdate
              : null,
          onParagraphLongPressEnd: active ? _onParagraphLongPressEnd : null,
        );
      },
    );
  }
}
