part of '../reader_page.dart';

/// Paging layout, scroll/progress persistence, chapter turns and e-ink refresh
/// bookkeeping.
extension _ReaderPageProgress on _ReaderPageState {
  /// True while the layout on screen may still belong to the previous page
  /// mode or slice job; callers must not write the reading anchor from it.
  bool get _layoutInTransition =>
      _foregroundLayoutJob != null ||
      (_chapterLayout != null && _layoutMode != _effectivePageMode);

  ReaderLayoutSpec _readerLayoutSpec(BoxConstraints constraints) =>
      ReaderLayoutSpec(
        viewport: constraints.biggest,
        textScaler: MediaQuery.textScalerOf(context),
        preferences: _displayPreferences.copyWith(
          pageMode: _effectivePageMode,
          style: _displayPreferences.style.update({
            'titleFontFamily': _titleFontFamily,
            '_removeSameTitle': ReaderStyleStore.instance
                .book(widget.bookId)
                .flag('removeSameTitle', true),
          }),
        ),
        fontFamily: _displayPreferences.builtinSerifFont
            ? 'Home Serif'
            : _fontFamily ?? Theme.of(context).textTheme.bodyLarge?.fontFamily,
      );

  /// Native EPUB uses the existing layout only as a source/display mapping.
  /// Visual typography is applied live by the WebView runtime, so changing
  /// font size, fonts, spacing, colors or theme must not measure the chapter
  /// again or rebuild its projection.
  ReaderChapterLayout _prepareNativeEpubLayout(BoxConstraints constraints) {
    final existing = _chapterLayout;
    if (existing != null &&
        _layoutIdeasRevision == _ideasRevision &&
        _layoutUnderlineRevision == _underlineRevision &&
        _layoutBubblesVisible == _preferences.showParagraphBubbles &&
        _layoutSceneRevision == _readerSceneRevision &&
        _layoutDisplayRevision == _aiRevision) {
      return existing;
    }
    return _prepareLayout(constraints, allowSliced: false)!;
  }

  bool _layoutRulesMatchStores(ReaderChapterLayout layout) =>
      layout.highlightRuleRevision ==
          ReaderHighlightRuleStore.instance.revision &&
      layout.characterRuleRevision == ReaderCharacterStore.instance.revision;

  ReaderChapterLayout? _prepareLayout(
    BoxConstraints constraints, {
    bool allowSliced = true,
  }) {
    final spec = _readerLayoutSpec(constraints);
    if (_chapterLayout?.spec == spec &&
        _chapterLayout!.spec.sameVisual(spec) &&
        _layoutRulesMatchStores(_chapterLayout!) &&
        _layoutMode == _effectivePageMode &&
        _layoutIdeasRevision == _ideasRevision &&
        _layoutUnderlineRevision == _underlineRevision &&
        _layoutBubblesVisible == _preferences.showParagraphBubbles &&
        _layoutSceneRevision == _readerSceneRevision &&
        _layoutDisplayRevision == _aiRevision) {
      return _chapterLayout!;
    }
    _resetAutoRead();
    // Reuse the measured text layout only when nothing that feeds it changed.
    // Switching page mode keeps the same spec and page-insensitive measurements,
    // so it must not re-measure — but bubbles or 划线 must.
    // The bubble switch gates the data itself (not just the builder):
    // the layout reserves placeholder space from bubbleCount, so a null
    // builder alone would leave an empty gap at the paragraph end.
    final bubblesVisible = _preferences.showParagraphBubbles;
    final reusable =
        _chapterLayout?.spec == spec &&
        _layoutRulesMatchStores(_chapterLayout!) &&
        _layoutIdeasRevision == _ideasRevision &&
        _layoutUnderlineRevision == _underlineRevision &&
        _layoutBubblesVisible == bubblesVisible &&
        _layoutSceneRevision == _readerSceneRevision &&
        _layoutDisplayRevision == _aiRevision;
    final previous = _chapterLayout;
    double? heightChangeRemainder;
    if (!_paged &&
        !_needsRestore &&
        previous != null &&
        _layoutRulesMatchStores(previous) &&
        previous.spec != spec &&
        previous.spec.hasSameLayoutExceptHeight(spec) &&
        _layoutIdeasRevision == _ideasRevision &&
        _layoutUnderlineRevision == _underlineRevision &&
        _layoutBubblesVisible == bubblesVisible &&
        _layoutSceneRevision == _readerSceneRevision &&
        _layoutDisplayRevision == _aiRevision) {
      final joinedPosition = _joinedKey.currentState?.position;
      final scroll = _joined
          ? (joinedPosition?.index == _index ? joinedPosition?.scroll : null)
          : (_scrollController.hasClients ? _scrollController.offset : null);
      if (scroll != null) {
        heightChangeRemainder =
            scroll - previous.scrollForTextOffset(_textOffset);
      }
    }
    final layoutChapter = _chapter;
    final layoutIdeas = _ideas;
    var layout = reusable
        ? _chapterLayout!.withVisualSpec(spec)
        : _takePreparedLayout(spec, bubblesVisible);
    if (layout == null) {
      if (allowSliced) {
        layout = _stepForegroundLayout(
          spec,
          bubblesVisible,
          layoutChapter,
          layoutIdeas,
        );
        if (layout == null) return null;
      } else {
        final builder = _createChapterLayoutBuilder(
          chapter: layoutChapter,
          content: _chapterContent,
          replacement: _replacement,
          spec: spec,
          ideas: layoutIdeas,
          underlines: _underlines,
          underlineColors: _paragraphUnderlineColors,
          bubblesVisible: bubblesVisible,
          bubbleBuilder: bubblesVisible
              ? (paraIndex, count, variant) => _buildParagraphBubble(
                  paraIndex,
                  count,
                  variant,
                  sourceChapter: layoutChapter,
                  sourceIdeas: layoutIdeas,
                )
              : null,
        );
        builder.measureAll();
        layout = builder.result!;
      }
    }
    _layoutIdeasRevision = _ideasRevision;
    _layoutUnderlineRevision = _underlineRevision;
    _layoutBubblesVisible = bubblesVisible;
    _layoutSceneRevision = _readerSceneRevision;
    _layoutDisplayRevision = _aiRevision;
    final initialRestore = _needsRestore;
    // Joined content preserves its visible anchor during layout. Restoring a
    // second time after paint would cancel the user's ongoing drag or fling.
    final joinedAnchor =
        _joined &&
        _joinedKey.currentState != null &&
        !initialRestore &&
        _chapterLayout?.spec == spec;
    final stablePreviewOffset = _settingsPreviewSourceOffset;
    final restored = stablePreviewOffset != null
        ? (
            textOffset: layout.displayOffsetForSource(stablePreviewOffset),
            scroll: layout.scrollForTextOffset(
              layout.displayOffsetForSource(stablePreviewOffset),
            ),
          )
        : initialRestore
        ? layout.restore(
            _savedPosition,
            chapterId: _chapter.itemId,
            startAtEnd: _requestedStartAtEnd,
            paged: _paged,
          )
        : (
            textOffset: _textOffset,
            scroll:
                layout.scrollForTextOffset(_textOffset) +
                (heightChangeRemainder ?? _joinedScrollRemainder(spec)),
          );
    // 阅读页可能在起播之后才打开：会话的结构性通知早于这份排版到达，若只等
    // 下一次通知，高亮（以及「高亮在屏」这条判据）会晚一拍。排版一就位就
    // 直接算一次，构建阶段不能 setState，所以只赋值。
    final narration = _narrationLayoutRange(layout);
    _narrationRange = _preferences.narrationHighlight ? narration : null;
    _layoutMode = _effectivePageMode;
    // Late paragraph bubbles can add pages. Keep a backward chapter entry
    // anchored to the text end, not the first layout's last-page start.
    _textOffset =
        (initialRestore && _requestedStartAtEnd && _paged) ||
            (_keepChapterEndAnchor && _paged)
        ? layout.textLength
        : restored.textOffset;
    if (_paged && _textOffset < layout.textLength) {
      layout = layout.withPageStartAt(_textOffset);
    }
    _chapterLayout = layout;
    _desktopComments?.rememberQuote(_chapter, layout);
    _pageIndex = layout.pageForOffset(_textOffset);
    _needsRestore = false;
    _progressReady = false;
    final revision = ++_layoutRevision;
    final generation = _loadGeneration;
    // Layout and restoration must both finish before a new snapshot may save.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _loadGeneration ||
          revision != _layoutRevision ||
          !identical(layout, _chapterLayout)) {
        return;
      }
      if (_nativeEpub) return;
      if (!_paged && !joinedAnchor) {
        if (!_scrollController.hasClients) return;
        _jumpScroll(restored.scroll);
      }
      _setState(() => _progressReady = true);
      if (_appActive && !_sessionActive) {
        _sessionActive = true;
        _readStart = DateTime.now();
      }
      unawaited(_persistProgress(createHistory: initialRestore));
      if (widget.listenOnOpen && !_initialListenHandled) {
        _initialListenHandled = true;
        if (_appActive &&
            ModalRoute.isCurrentOf(context) == true &&
            widget.startIndex >= 0 &&
            widget.startIndex < widget.chapters.length &&
            _chapter.itemId == widget.chapters[widget.startIndex].itemId) {
          unawaited(_openListening(fromPage: true));
        }
      }
    });
    // Keep what we just measured: flipping back to this chapter should not
    // measure it again. The entry carries the same inputs _takePreparedLayout
    // validates, so a stale entry can never be used.
    _rememberPreparedLayout(layout, spec, bubblesVisible);
    return layout;
  }

  /// Stores the layout measured for the chapter currently on screen so the
  /// reader can come back to it without a full re-measure.
  void _rememberPreparedLayout(
    ReaderChapterLayout layout,
    ReaderLayoutSpec spec,
    bool bubblesVisible,
  ) {
    if (_nativeEpub) return;
    final key = _preparedLayoutKey(_chapter, spec, bubblesVisible);
    _preparedLayouts.remove(key);
    _preparedLayouts[key] = _PreparedChapterLayout(
      chapterId: _chapter.itemId,
      version: _chapter.version,
      spec: spec,
      bubblesVisible: bubblesVisible,
      contentText: _content,
      replacement: _replacement,
      replacementSignature: _replacementSignature(_replacement),
      ideas: _ideas,
      underlines: _underlines,
      paragraphUnderlineColors: _paragraphUnderlineColors,
      layout: layout,
    );
    while (_preparedLayouts.length > 3) {
      _preparedLayouts.remove(_preparedLayouts.keys.first);
    }
  }

  /// Takes a layout measured ahead of time for this chapter, if every input
  /// it was built from still matches. A stale entry is dropped and the caller
  /// falls back to measuring now.
  ReaderChapterLayout? _takePreparedLayout(
    ReaderLayoutSpec spec,
    bool bubblesVisible,
  ) => _takePreparedLayoutFor(
    chapter: _chapter,
    spec: spec,
    bubblesVisible: bubblesVisible,
    contentText: _content,
    replacement: _replacement,
    ideas: _ideas,
    underlines: _underlines,
    paragraphUnderlineColors: _paragraphUnderlineColors,
  );

  ReaderChapterLayout? _takePreparedLayoutFor({
    required Chapter chapter,
    required ReaderLayoutSpec spec,
    required bool bubblesVisible,
    required String contentText,
    required TextReplacementResult? replacement,
    required ChapterIdeas ideas,
    required Set<int> underlines,
    required Map<int, int> paragraphUnderlineColors,
  }) {
    if (_preparedLayouts.isEmpty) return null;
    final key = _preparedLayoutKey(chapter, spec, bubblesVisible);
    final prepared = _preparedLayouts.remove(key);
    if (prepared == null) return null;
    if (prepared.chapterId != chapter.itemId ||
        prepared.version != chapter.version ||
        prepared.spec != spec ||
        prepared.contentText != contentText ||
        prepared.replacementSignature != _replacementSignature(replacement) ||
        !_sameChapterIdeas(prepared.ideas, ideas) ||
        !setEquals(prepared.underlines, underlines) ||
        !mapEquals(
          prepared.paragraphUnderlineColors,
          paragraphUnderlineColors,
        )) {
      return null;
    }
    if (prepared.layout.spec != spec ||
        !_layoutRulesMatchStores(prepared.layout)) {
      return null;
    }
    return prepared.layout.withVisualSpec(spec);
  }

  void _onScroll() {
    _saveTimer?.cancel();
    // While a sliced foreground layout is pending, the old layout can still be
    // on screen in the new page mode; its scroll offset must not overwrite the
    // reading position before the fresh layout restores it.
    if (!_progressReady || _paged || _layoutInTransition) return;
    _desktopFontAnchor = null;
    if (_progressPreviewActive || _settingsPreviewActive) {
      _captureScrollProgress(updateTextOffset: !_settingsPreviewActive);
      return;
    }
    if (_einkEpdActive && _scrollController.hasClients) {
      final position = _scrollController.position;
      _recordEinkScroll(
        (position.pixels - _einkLastScrollOffset).abs(),
        position.viewportDimension,
      );
      _einkLastScrollOffset = position.pixels;
    }
    _captureScrollProgress(updateTextOffset: true);
    unawaited(_maybeAiPrefetch());
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      _settleReadTime();
      unawaited(_persistProgress());
    });
  }

  /// Settles the reading-time delta since the last event, legado-style:
  /// the time between this event and the previous one counts as reading.
  void _settleReadTime() {
    if (!_sessionActive ||
        _content.isEmpty ||
        shuqiBookIdFromReaderId(widget.bookId) != null) {
      return;
    }
    final now = DateTime.now();
    final delta = now.difference(_readStart).inMilliseconds / 1000;
    if (delta >= 1) {
      unawaited(
        _readerStore
            .accumulateReadTime(widget.bookId, 'book', delta)
            .catchError((_) {}),
      );
    }
    _readStart = now;
  }

  void _captureScrollProgress({bool updateTextOffset = false}) {
    if (_nativeEpub) return;
    // A held layout from another page mode keeps the previous anchor; its
    // scroll offset belongs to the new mode and must not replace it.
    if (_layoutInTransition) return;
    final layout = _chapterLayout;
    if (_paged) {
      if (layout != null) {
        _lastPosition = layout.scrollForTextOffset(_textOffset);
        _lastMaxScroll = layout.maxScroll;
      }
      return;
    }
    if (!_scrollController.hasClients) return;
    _lastPosition = _joined
        ? _joinedKey.currentState?.position?.scroll ?? _lastPosition
        : _scrollController.offset;
    _lastMaxScroll = _joined
        ? layout?.maxScroll ?? 0
        : layout?.maxScroll ?? _scrollController.position.maxScrollExtent;
    if (updateTextOffset && layout != null) {
      _textOffset = layout.textOffsetAtScroll(_lastPosition);
    }
  }

  void _onPageChanged(int page) {
    if (_nativeEpub) {
      unawaited(_epubController.command('page', {'index': page}));
      return;
    }
    // Layout restoration and explicit location jumps also report a page. They
    // already own the exact text anchor; only a real page change replaces it.
    if (!_progressReady ||
        _changingChapter ||
        _layoutInTransition ||
        page == _pageIndex) {
      return;
    }
    if (_autoRead.isActive) _resetAutoRead();
    // Turning the page cancels the selection: the handles belong to the text,
    // the action bar's anchor would be stale. Reselecting is one long press.
    _closeSelectionBar(clearSelection: true);
    _clearLocationHighlight();
    if (_settingsPreviewSourceOffset == null) {
      _setState(() {
        _pageIndex = page;
        _textOffset = _chapterLayout!.pages[page].start;
      });
    } else {
      _setState(() => _pageIndex = page);
    }
    if (_progressPreviewActive || _settingsPreviewActive) return;
    _keepChapterEndAnchor = false;
    // Coalesce progress writes and AI prefetch during consecutive turns.
    // Chapter changes and disposal still save directly.
    _saveTimer?.cancel();
    void save() {
      if (!mounted) return;
      if (_pagedKey.currentState?.isTurning ?? false) {
        _saveTimer = Timer(const Duration(milliseconds: 250), save);
        return;
      }
      _settleReadTime();
      unawaited(_persistProgress());
      unawaited(_maybeAiPrefetch());
    }

    if (einkModeNotifier.value ||
        _preferences.pageTurnStyle == ReaderPageTurnStyle.none) {
      save();
    } else {
      _saveTimer = Timer(const Duration(milliseconds: 250), save);
    }
    // 分页模式的实际翻页：累加墨水屏刷新计数（覆盖音量键/自动翻页/点按翻页）。
    _recordEinkPageTurn();
  }

  bool get _einkTheme =>
      einkModeNotifier.value ||
      _preferences.themePreset == ReaderThemePreset.eink;

  bool get _einkEpdActive =>
      _preferencesReady && _routeCurrent && _deviceActive && _einkTheme;

  EinkRefreshMode get _effectiveEinkRefreshMode {
    final caps = EinkRefreshService.instance.cachedCapabilities;
    if (caps == null) return EinkRefreshMode.system;
    return caps.resolveEffectiveMode(_preferences.einkRefreshMode);
  }

  void _syncEinkRefreshMode() {
    if (!_einkEpdActive) {
      _releaseEinkRefreshMode();
      return;
    }
    final desired = _preferences.einkRefreshMode;
    if (_requestedEinkRefreshMode == desired) return;
    _requestedEinkRefreshMode = desired;
    _einkScrollSettleTimer?.cancel();
    _einkScrollDistance = 0;
    _einkLastScrollOffset = _scrollController.hasClients
        ? _scrollController.offset
        : 0;
    unawaited(EinkRefreshService.instance.setMode(desired));
  }

  void _releaseEinkRefreshMode() {
    _einkScrollSettleTimer?.cancel();
    if (_requestedEinkRefreshMode == null) return;
    _requestedEinkRefreshMode = null;
    unawaited(EinkRefreshService.instance.restore());
  }

  void _recordEinkScroll(double delta, double viewport) {
    if (_einkScrollTurnsInFlight > 0) return;
    final mode = _effectiveEinkRefreshMode;
    if (mode != EinkRefreshMode.full) {
      if (mode == EinkRefreshMode.system && !einkModeNotifier.value) return;
      _einkScrollDistance += delta;
      if (viewport <= 0 || _einkScrollDistance < viewport * 3) return;
      if (mode == EinkRefreshMode.system) {
        _einkScrollDistance = 0;
        unawaited(EinkRefreshService.instance.requestRefresh());
        return;
      }
    }
    _einkScrollSettleTimer?.cancel();
    _einkScrollSettleTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || !_einkEpdActive || _paged) return;
      _einkScrollDistance = 0;
      unawaited(EinkRefreshService.instance.refreshIfSupported());
    });
  }

  void _refreshEinkContent() {
    if (_effectiveEinkRefreshMode == EinkRefreshMode.system) {
      if (einkModeNotifier.value) {
        unawaited(EinkRefreshService.instance.requestRefresh());
      }
      return;
    }
    _einkScrollSettleTimer?.cancel();
    if (_einkRefreshScheduled) return;
    _einkRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _einkRefreshScheduled = false;
      if (!mounted || !_einkEpdActive) return;
      unawaited(EinkRefreshService.instance.refreshIfSupported());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 墨水屏：弹窗/菜单关闭后刷一次，清掉弹窗残影。非墨水屏不做事。
  ///
  /// 只走厂商全刷接口，绝不走软件白闪回退：关闭弹窗并不改变正文，盖白帧会
  /// 把正文整页闪没（#172）。无厂商接口设备留给下一次真正的内容变化（切章、
  /// 翻页、滚够三屏）去清残影。
  void _maybeEinkRefresh() {
    if (!_einkTheme || !_deviceActive) return;
    unawaited(EinkRefreshService.instance.refreshIfSupported());
  }

  /// 墨水屏翻页刷新调度：
  /// - 全刷清残影和快刷：按「整屏刷新」间隔调用厂商全刷，0 表示关闭翻页全刷；
  /// - 跟随系统：沿用原有行为（全局墨水屏下翻够 N 页触发全刷/软件白闪）。
  void _recordEinkPageTurn() {
    if (!_einkEpdActive) return;
    final mode = _effectiveEinkRefreshMode;
    if (mode == EinkRefreshMode.system && !einkModeNotifier.value) return;
    final interval = _preferences.einkRefreshInterval;
    if (interval <= 0) return;
    _einkPageCounter++;
    if (_einkPageCounter >= interval) {
      _einkPageCounter = 0;
      _refreshEinkContent();
    }
  }

  Future<void> _pageBoundary(int direction) async {
    if (!_progressReady || _changingChapter || _loading) return;
    if (direction < 0) {
      if (_index == 0) {
        _showMessage('已是第一页', pageBoundary: true);
      } else {
        await _prev(startAtEnd: true, fromGesture: _autoReadResumeAfterGesture);
      }
    } else {
      await _next(fromGesture: _autoReadResumeAfterGesture);
    }
  }

  /// Captures the page on screen so a chapter boundary can animate. Returns
  /// null when paging is off or the reader is set to turn without animation.
  ReaderChapterTurn? _captureChapterTurn(int direction) {
    if (_nativeEpub ||
        !_paged ||
        _autoReadCommitting ||
        einkModeNotifier.value ||
        (_preferences.pageTurnStyle.usesPageShader &&
            _preferences.themePreset == ReaderThemePreset.eink) ||
        _preferences.pageTurnStyle == ReaderPageTurnStyle.none) {
      return null;
    }
    final layout = _chapterLayout;
    if (layout == null || layout.pages.isEmpty) return null;
    return ReaderChapterTurn(
      direction: direction,
      page: layout.pages[_pageIndex.clamp(0, layout.pages.length - 1)],
      spec: layout.spec,
      bookmarked:
          AppUiScope.isClassic(context) &&
          _bookmarkedPagesFor(layout).contains(_pageIndex),
      bookmarkColor: _effectivePreset.selectionAccentColor,
      rippleOriginY: _pagedKey.currentState?.rippleOriginY ?? 0.5,
      chrome: ReaderPageChromeSnapshot(
        chapterTitle: _displayChapterTitle,
        chapterIndex: _index,
        chapterCount: _chapters.length,
        pageIndex: _pageIndex,
        pageCount: _readerPageCount,
        progress: _chapterProgress(),
      ),
      queuedDirections:
          _pagedKey.currentState?.pendingTurnDirections ?? <int>[],
    );
  }

  /// The boundary slide finished: drop the overlay so the rebuilt pagination
  /// shows through. The chapter switch itself was already committed.
  void _onChapterTurnCompleted(ReaderChapterTurn turn) {
    if (!mounted || !identical(_chapterTurnRequest, turn)) return;
    final pendingIdeas = _pendingTurnIdeas;
    final pendingUnderlines = _pendingTurnUnderlines;
    _pendingTurnIdeas = null;
    _pendingTurnUnderlines = null;
    _setState(() {
      _chapterTurnRequest = null;
      if (pendingIdeas != null) {
        _ideas = pendingIdeas;
        ++_ideasRevision;
      }
      if (pendingUnderlines != null) {
        final underlinesChanged =
            !setEquals(_underlines, pendingUnderlines.ids) ||
            !mapEquals(
              _paragraphUnderlineColors,
              pendingUnderlines.paragraphColors,
            );
        _underlines = pendingUnderlines.ids;
        _paragraphUnderlineColors = pendingUnderlines.paragraphColors;
        _rangeUnderlines = pendingUnderlines.ranges;
        if (underlinesChanged) ++_underlineRevision;
      }
    });
  }

  Future<void> _maybeAiPrefetch() async {
    if (!_progressReady || _loading || _error != null) return;
    final controller = AiReadingController.instance;
    final effective = controller.settings.resolve(widget.bookId);
    if (!effective.enabled || !effective.prefetchEnabled) return;
    // Turning AI display off is also a signal to stop spending on chapters
    // the reader may never display in optimized mode.
    if (effective.displayMode != AiDisplayMode.aiOptimized) return;
    // 与 maybePrefetch 保持同一门槛：未同意/本机停用时不拉评论也不预取。
    if (!controller.settings.device.hasCloudConsent ||
        controller.settings.device.deviceDisabled) {
      return;
    }
    if (_index + 1 >= _chapters.length) return;
    final progress = _paged
        ? ((_readerPageCount ?? 1) > 1
              ? _pageIndex / ((_readerPageCount ?? 1) - 1)
              : 0.0)
        : (_lastMaxScroll > 0
              ? (_lastPosition / _lastMaxScroll).clamp(0.0, 1.0)
              : 0.0);
    // 进度未到阈值时不排预取，避免每滚动一次都拉正文和读者评论。
    if (progress < effective.prefetchTriggerRatio) return;
    final sourceIndex = _index;
    final ahead = effective.maxPrefetchChapters.clamp(1, 3);
    for (var offset = 1; offset <= ahead; offset++) {
      if (!mounted || _index != sourceIndex || !_routeCurrent) return;
      final index = _index + offset;
      if (index >= _chapters.length) break;
      final next = _chapters[index];
      final key = '${widget.bookId}\u0000${next.itemId}';
      if (!_aiPrefetchScheduled.add(key)) continue;
      unawaited(
        _prefetchOne(
          key: key,
          sourceIndex: sourceIndex,
          orderRevision: _chapterOrderRevision,
          chapter: next,
          progress: progress,
        ),
      );
    }
  }

  Future<void> _prefetchOne({
    required String key,
    required int sourceIndex,
    required int orderRevision,
    required Chapter chapter,
    required double progress,
  }) async {
    try {
      final loaded = await _chapterText(chapter);
      if (!mounted ||
          _index != sourceIndex ||
          !_routeCurrent ||
          orderRevision != _chapterOrderRevision) {
        return;
      }
      final content = ChapterContent.fromCacheText(loaded.text);
      // 预取的结果要和用户自己点校对时一致，所以同样带上读者留言；评论改
      // 成惰性加载，只有真正要发模型请求（未命中正式缓存等）时才拉取。
      await AiReadingController.instance.maybePrefetch(
        bookId: widget.bookId,
        nextChapterId: chapter.itemId,
        nextChapterTitle: chapter.title,
        nextContent: content,
        nextChapterVersion: chapter.version,
        chapterProgress: progress,
        commentsLoader: () => _chapterReaderComments(
          itemId: chapter.itemId,
          version: chapter.version,
          content: content,
          title: chapter.title,
        ),
      );
    } catch (_) {
      // Prefetch is opportunistic; reading stays on the current chapter.
    } finally {
      _aiPrefetchScheduled.remove(key);
    }
  }

  Future<void> _persistProgress({
    bool createHistory = false,
    bool lifecycleFlush = false,
  }) async {
    if (!_progressReady || _progressPreviewActive || _settingsPreviewActive) {
      return;
    }
    // The scrollable may already be detached when the reader is disposed.
    _captureScrollProgress();
    final joined = _joined ? _joinedKey.currentState?.position : null;
    final index = joined?.index ?? _index;
    final chapterId = _chapters[index].itemId;
    final position = _lastPosition;
    final max = joined?.chapter.layout.maxScroll ?? _lastMaxScroll;
    final progress = _chapterProgress(
      position: position,
      maxScroll: max,
      index: index,
    );
    final shuqiId = shuqiBookIdFromReaderId(widget.bookId);
    final item = widget.shelfItem;
    final source = item?.source ?? (shuqiId != null ? shuqiSourceId : 'fanqie');
    final contentId = shuqiId ?? item?.id ?? widget.bookId;
    final isLastChapter = _chapters.isNotEmpty && index >= _chapters.length - 1;
    final onPagedLastPage =
        (_paged || _nativeEpub) &&
        _chapterLayout != null &&
        _chapterLayout!.pages.isNotEmpty &&
        _pageIndex >= _chapterLayout!.pages.length - 1;
    final completed = isLastChapter && (onPagedLastPage || progress >= 1.0);
    final entry = {
      'id': widget.bookId,
      'kind': 'book',
      'title': widget.title,
      'bookId': widget.bookId,
      if (source != 'fanqie') ...{'contentId': contentId, 'source': source},
      'chapterId': chapterId,
      'episode': index,
      // 总章数：书架靠「第 N/M 章」区分「读到末尾」与「全书读完」
      // （issue #110 第 3 条）。官方存的是 itemCounts，见 ChaseUpdateModel。
      'chapterCount': _chapters.length,
      'position': position,
      'maxScroll': max,
      'positionVersion': 2,
      'textOffset': joined != null
          ? joined.chapter.layout.sourceOffsetForDisplay(
              joined.chapter.layout.textOffsetAtScroll(joined.scroll),
            )
          : _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? _textOffset,
      'progress': progress,
      if (completed) 'completed': true,
      'cover': widget.cover,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    await _history.save(
      entry,
      createHistory: createHistory,
      skipUnchanged: lifecycleFlush,
    );
  }

  double _pagedProgressFor(
    ReaderChapterLayout layout,
    int pageIndex, {
    int? chapterIndex,
  }) {
    if (_chapters.isEmpty) return 0;
    if (chapterIndex == null &&
        identical(layout, _chapterLayout) &&
        pageIndex == _pageIndex) {
      return _chapterProgress();
    }
    final offset = layout.pages.isEmpty
        ? 0
        : layout.pages[pageIndex.clamp(0, layout.pages.length - 1)].start;
    final fraction = layout.sourceTextLength > 0
        ? layout.sourceOffsetForDisplay(offset) / layout.sourceTextLength
        : 0.0;
    return ((chapterIndex ?? _index) + fraction) / _chapters.length;
  }

  double _chapterProgress({double? position, double? maxScroll, int? index}) {
    if (_chapters.isEmpty) return 0;
    if (_nativeEpub) {
      final layout = _chapterLayout;
      final fraction = layout != null && layout.sourceTextLength > 0
          ? layout.sourceOffsetForDisplay(_textOffset) / layout.sourceTextLength
          : 0.0;
      return ((index ?? _index) + fraction.clamp(0.0, 1.0)) / _chapters.length;
    }
    if (_joined) {
      position ??= _joinedKey.currentState?.position?.scroll ?? _lastPosition;
      maxScroll ??= _chapterLayout?.maxScroll ?? 0;
    }
    if (_paged) {
      final layout = _chapterLayout;
      final fraction = layout != null && layout.sourceTextLength > 0
          ? layout.sourceOffsetForDisplay(_textOffset) / layout.sourceTextLength
          : 0.0;
      return ((index ?? _index) + fraction) / _chapters.length;
    }
    final vertical =
        _preferences.textLayoutMode == ReaderTextLayoutMode.vertical;
    final denominator =
        maxScroll ??
        (_scrollController.hasClients
            ? (vertical
                  ? (_chapterLayout?.maxScroll ??
                        _scrollController.position.maxScrollExtent)
                  : _scrollController.position.maxScrollExtent)
            : 0);
    final fraction = denominator > 0
        ? (position ??
                  (_scrollController.hasClients
                      ? _scrollController.offset
                      : 0)) /
              denominator
        : 0.0;
    return ((index ?? _index) + fraction.clamp(0.0, 1.0)) / _chapters.length;
  }

  /// Goes to the previous chapter.
  ///
  /// [startAtEnd] exists for the *continuous reading* paths only: paging past
  /// the first page of a chapter, overscrolling at the top, or a tap zone that
  /// means "back one chapter while scrolling". Those land on the previous
  /// chapter's end so reading continues where it left off.
  ///
  /// An explicit「上一章」controls (toolbar button, chapter slider arrow, menu
  /// row) must NOT pass it: the official client addresses chapters as
  /// `Y(chapterId, 0, …)` — always the chapter start — and landing on the last
  /// page while「下一章」lands on the first made the pair feel broken
  /// (issue #110).
  Future<void> _prev({
    bool startAtEnd = false,
    bool fromGesture = false,
  }) async {
    final automatic = _autoReadCommitting;
    final autoReadRevision = _autoReadRevision;
    if (!_autoReadCommitting) {
      if (fromGesture) {
        _pauseAutoReadForGesture();
      } else {
        _pauseAutoTurn();
      }
    }
    final generation = ++_readerNavigationGeneration;
    if (_index <= 0 || _changingChapter) return;
    // 用户主动换章 = 不想被朗读拽回去，否则轮询 100ms 后又跳回正在播的那章。
    _pauseListenFollow();
    _finishChapterPreview();
    _changingChapter = true;
    final completion = _chapterNavigationCompletion = Completer<void>();
    try {
      _settleReadTime();
      await _persistProgress();
      if (!mounted ||
          (automatic &&
              (!_autoRead.isActive ||
                  autoReadRevision != _autoReadRevision ||
                  generation != _readerNavigationGeneration))) {
        return;
      }
      final turn = _captureChapterTurn(-1);
      _setState(() {
        _index--;
        _followDesktopChapter();
      });
      await _load(startAtEnd: startAtEnd, chapterTurn: turn);
    } finally {
      _changingChapter = false;
      _chapterNavigationCompletion = null;
      completion.complete();
      if (!automatic) _resumeAutoReadAfterMenu();
    }
  }

  Future<void> _next({bool fromGesture = false}) async {
    final automatic = _autoReadCommitting;
    final autoReadRevision = _autoReadRevision;
    if (!_autoReadCommitting) {
      if (fromGesture) {
        _pauseAutoReadForGesture();
      } else {
        _pauseAutoTurn();
      }
    }
    final generation = ++_readerNavigationGeneration;
    if (_changingChapter) return;
    if (_index >= _chapters.length - 1) {
      if (automatic) {
        _showMessage('已是最后一章', pageBoundary: true);
      } else {
        unawaited(_maybeOfferBookEndRecommendation());
      }
      return;
    }
    // 同 [_prev]：主动翻到下一章也要退出跟随。
    _pauseListenFollow();
    _finishChapterPreview();
    _changingChapter = true;
    final completion = _chapterNavigationCompletion = Completer<void>();
    try {
      _settleReadTime();
      await _persistProgress();
      if (!mounted ||
          (automatic &&
              (!_autoRead.isActive ||
                  autoReadRevision != _autoReadRevision ||
                  generation != _readerNavigationGeneration))) {
        return;
      }
      final turn = _captureChapterTurn(1);
      _setState(() {
        _index++;
        _followDesktopChapter();
      });
      await _load(chapterTurn: turn);
    } finally {
      _changingChapter = false;
      _chapterNavigationCompletion = null;
      completion.complete();
      if (!automatic) _resumeAutoReadAfterMenu();
    }
  }

  Future<void> _jumpToChapter(
    int index, {
    bool followListening = false,
    int? navigationGeneration,
    bool Function()? isCurrent,
  }) async {
    if (isCurrent?.call() == false) return;
    if (!followListening) {
      if (!_autoReadCommitting) _pauseAutoTurn();
      _pauseListenFollow();
      if (navigationGeneration == null) ++_readerNavigationGeneration;
    }
    if (_changingChapter ||
        index == _index ||
        index < 0 ||
        index >= _chapters.length) {
      return;
    }
    _changingChapter = true;
    final completion = _chapterNavigationCompletion = Completer<void>();
    try {
      // 闸门要排在结算/存盘**前面**：被闩锁挡住的这次跟随切章什么都没做，
      // 而在后面的话轮询每 100ms 都会存一次进度。
      if (followListening &&
          (!_routeCurrent ||
              !_appActive ||
              _controlsVisible ||
              !_preferences.listeningFollow ||
              _autoRead.isActive ||
              DateTime.now().isBefore(_listenFollowPausedUntil) ||
              !ListeningSession.instance.matches(
                widget.bookId,
                _chapters[index].itemId,
              ))) {
        return;
      }
      _settleReadTime();
      await _persistProgress();
      if (!mounted ||
          (navigationGeneration != null &&
              navigationGeneration != _readerNavigationGeneration) ||
          isCurrent?.call() == false) {
        return;
      }
      _setState(() {
        _index = index;
        _followDesktopChapter();
      });
      await _load();
    } finally {
      _changingChapter = false;
      _chapterNavigationCompletion = null;
      completion.complete();
      if (!followListening) _resumeAutoReadAfterMenu();
    }
  }

  Future<void> _turnPage(
    int direction, {
    bool automatic = false,
    bool fromKey = false,
  }) async {
    if (fromKey &&
        _paged &&
        (_changingChapter ||
            _loading ||
            (_pagedKey.currentState?.isTurning ?? false))) {
      return;
    }
    if (!automatic) {
      _pauseAutoReadForGesture();
      if (_autoRead.isActive) _resetAutoRead();
      _autoReadManualTurns++;
    }
    final fullScrollTurn =
        !_paged &&
        _einkEpdActive &&
        _effectiveEinkRefreshMode == EinkRefreshMode.full;
    if (fullScrollTurn) {
      _einkScrollSettleTimer?.cancel();
      _einkScrollTurnsInFlight++;
    }
    try {
      if (_loading || !_progressReady || _changingChapter) {
        final turn = _chapterTurnRequest;
        if (!automatic &&
            _paged &&
            !einkModeNotifier.value &&
            _preferences.pageTurnStyle != ReaderPageTurnStyle.none &&
            !_preferences.instantSwipeTurn) {
          if (turn != null && turn.queuedDirections.length < 3) {
            turn.queuedDirections.add(direction.sign);
          } else if (turn == null &&
              (_pagedKey.currentState?.awaitingChapter ?? false)) {
            // Progress is saved before the chapter snapshot exists. The old
            // pager still owns accepted input until that snapshot is taken.
            await _pagedKey.currentState?.turnPage(direction);
          }
        }
        return;
      }
      if (_nativeEpub) {
        if (!automatic) _takeOverListening();
        final position = _epubPosition;
        final atStart =
            position != null &&
            (_paged ? position.pageIndex == 0 : position.scroll <= 2);
        final atEnd =
            position != null &&
            (_paged
                ? position.pageIndex >= position.pageCount - 1
                : position.scroll >= position.maxScroll - 2);
        if (direction < 0 && atStart) {
          await _prev(startAtEnd: true, fromGesture: !automatic);
          return;
        }
        if (direction > 0 && atEnd) {
          await _next(fromGesture: !automatic);
          return;
        }
        await (direction < 0
            ? _epubController.previousPage()
            : _epubController.nextPage());
        if (fullScrollTurn &&
            mounted &&
            _epubPosition?.scroll != position?.scroll) {
          _recordEinkPageTurn();
        }
        return;
      }
      if (_paged) {
        await _pagedKey.currentState?.turnPage(
          direction,
          animate: !automatic,
          fromKey: fromKey,
        );
        return;
      }
      // 滚动模式的离散翻页（音量键/点按边缘/自动翻页）记一次，连续拖拽不计入。
      if (!automatic) {
        _closeSelectionBar(clearSelection: true);
        _clearLocationHighlight();
      }
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      const boundaryTolerance = 2.0;
      if (direction < 0 &&
          position.pixels <= position.minScrollExtent + boundaryTolerance) {
        await _prev(startAtEnd: true, fromGesture: !automatic);
        return;
      }
      if (direction > 0 &&
          position.pixels >= position.maxScrollExtent - boundaryTolerance) {
        await _next(fromGesture: !automatic);
        return;
      }

      if (!fullScrollTurn) _recordEinkPageTurn();
      final delta = position.viewportDimension * 0.86 * direction;
      final target = (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (einkModeNotifier.value || (automatic && _autoRead.eink)) {
        _scrollController.jumpTo(target);
      } else {
        await _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
      if (fullScrollTurn && mounted) _recordEinkPageTurn();
    } finally {
      if (fullScrollTurn) _einkScrollTurnsInFlight--;
      if (!automatic) {
        _autoReadManualTurns--;
        _scheduleAutoReadGestureResume();
      }
    }
  }

  void _desktopScroll(PointerSignalEvent signal) {
    if (!_paged ||
        signal is! PointerScrollEvent ||
        signal.scrollDelta.dy == 0) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(signal, (_) {
      final now = DateTime.now();
      if (now.difference(_desktopWheelAt).inMilliseconds < 180) return;
      _desktopWheelAt = now;
      _takeOverListening();
      unawaited(_turnPage(signal.scrollDelta.dy > 0 ? 1 : -1));
    });
  }
}
