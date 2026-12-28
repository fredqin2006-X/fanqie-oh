part of '../reader_page.dart';

/// Chapter text loading, caching and text replacement.
extension _ReaderPageChapterLoading on _ReaderPageState {
  TextReplacementStore get _replacementStore =>
      widget.replacementStore ?? TextReplacementStore.instance;

  AiChapterView? get _currentAiView {
    final view = _aiView;
    if (_loading ||
        view == null ||
        _chapters.isEmpty ||
        view.bookId != widget.bookId ||
        view.chapterId != _chapter.itemId ||
        !identical(view.composition.replacement.source, _chapterContent)) {
      return null;
    }
    return view;
  }

  TextReplacementContext get _replacementContext => TextReplacementContext(
    bookId: widget.bookId,
    bookTitle: widget.title,
    bookSource: _shelfEntry.source,
    bookAuthor: _shelfEntry.author,
  );

  String get _displayChapterTitle =>
      _replacement?.displayTitle ?? _chapter.title;

  /// 阅读器当前生效的自定义替换快照：受本书「使用替换规则」开关控制。
  TextReplacementSnapshot get _effectiveReplacementSnapshot {
    final storedSnapshot = _replacementStore.snapshot;
    return ReaderStyleStore.instance
            .book(widget.bookId)
            .flag('useReplaceRule', true)
        ? storedSnapshot
        : TextReplacementSnapshot(
            enabled: false,
            rules: storedSnapshot.rules,
            revision: storedSnapshot.revision,
          );
  }

  Future<TextReplacementResult> _replaceContent(
    ChapterContent content,
    String title,
  ) async {
    _replacementCancellation?.cancel();
    final cancellation = _replacementCancellation =
        TextReplacementCancellation();
    final chapterId = _chapter.itemId;
    final generation = _loadGeneration;
    await _replacementStore.load();
    final controller = AiReadingController.instance;
    while (true) {
      final snapshot = _effectiveReplacementSnapshot;
      final view = await controller.viewFor(
        bookId: widget.bookId,
        chapterId: chapterId,
        chapterTitle: title,
        content: content,
        customSnapshot: snapshot,
        temporaryOriginal: _aiTemporaryOriginal,
        previewSourceStart: _aiPreviewSourceStart,
        previewSourceEnd: _aiPreviewSourceEnd,
        replacementEngine: widget.replacementEngine,
        replacementContext: _replacementContext,
      );
      if (cancellation.cancelled ||
          !mounted ||
          generation != _loadGeneration ||
          chapterId != _chapter.itemId) {
        return ReaderContentConfig.transformReplacement(
          view.composition.replacement,
          ReaderStyleStore.instance.book(widget.bookId),
        );
      }
      if (snapshot.revision != _replacementStore.snapshot.revision) continue;
      _aiView = view;
      _aiRevision = view.composition.displayRevision;
      _maybeAutoRequestAi(content, title, view);
      return ReaderContentConfig.transformReplacement(
        view.composition.replacement,
        ReaderStyleStore.instance.book(widget.bookId),
      );
    }
  }

  void _maybeAutoRequestAi(
    ChapterContent content,
    String title,
    AiChapterView view,
  ) {
    if (view.composition.formal != null) return;
    if (!view.aiEnabled || !view.consent) return;
    if (view.mode != AiDisplayMode.aiOptimized) return;
    final key =
        '${widget.bookId}|${_chapter.itemId}|${view.snapshot.canonicalHash}';
    if (_aiAutoRequestedKey == key) return;
    _aiAutoRequestedKey = key;
    unawaited(_requestAi(content, title, showBudgetPrompt: false));
  }

  Future<AiTaskResult?> _requestAi(
    ChapterContent content,
    String title, {
    bool forceRefresh = false,
    bool showBudgetPrompt = true,
    bool notifyErrors = true,
  }) async {
    final controller = AiReadingController.instance;
    final itemId = _chapter.itemId;
    final version = _chapter.version;
    // 读者留言会作为参考数据一起发给模型，用来定位作者可能写错的地方。
    // 惰性加载：请求被开关/授权/缓存门槛挡下时不会发评论请求。
    Future<List<AiReaderComment>> loadComments() => _chapterReaderComments(
      itemId: itemId,
      version: version,
      content: content,
      title: title,
      ideas: _ideas,
    );
    final result = await controller.requestChapter(
      bookId: widget.bookId,
      chapterId: itemId,
      chapterTitle: title,
      content: content,
      chapterVersion: version,
      forceRefresh: forceRefresh,
      commentsLoader: loadComments,
    );
    if (!mounted) return null;
    if (result?.needsBudgetConfirmation == true) {
      if (!showBudgetPrompt) {
        _showMessage('预算已达上限，打开 AI 校对面板可确认本次请求');
        return result;
      }
      final confirmed = await showAiBudgetDialog(
        context,
        result?.budgetMessage ?? '本次请求将超出预算',
      );
      if (!mounted || !confirmed) return null;
      return controller.requestChapter(
        bookId: widget.bookId,
        chapterId: itemId,
        chapterTitle: title,
        content: content,
        chapterVersion: version,
        forceRefresh: forceRefresh,
        confirmedOverBudget: true,
        commentsLoader: loadComments,
      );
    }
    if (notifyErrors && result != null && !result.ok && result.error != null) {
      _showMessage(result.error!);
    }
    return result;
  }

  void _openAiEditDetails(AiEditSpan span) {
    final snapshot = _currentAiView?.snapshot;
    if (snapshot == null) return;
    unawaited(
      showAiEditDetailSheet(
        context,
        bookId: widget.bookId,
        chapterId: _chapter.itemId,
        snapshot: snapshot,
        span: span,
        preset: _effectivePreset,
        onChanged: () {
          _aiRevision = -1;
          unawaited(_onAiChanged());
        },
      ),
    );
  }

  Future<void> _showAiPanel() async {
    final view = _currentAiView;
    if (view == null) {
      _showMessage('本章还在加载，稍后再打开 AI 校对');
      return;
    }
    await showAiReaderSheet(
      context,
      controller: AiReadingController.instance,
      view: view,
      preset: _effectivePreset,
      bookId: widget.bookId,
      bookTitle: widget.title,
      chapterId: _chapter.itemId,
      chapterTitle: _chapter.title,
      temporaryOriginal: _aiTemporaryOriginal,
      onPreviewBlocked: (blocked) {
        Navigator.pop(context);
        _setState(() {
          _aiPreviewSourceStart = blocked.span.sourceStart;
          _aiPreviewSourceEnd = blocked.span.sourceEnd;
          _aiRevision = -1;
        });
        unawaited(_onAiChanged());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(days: 1),
            content: const Text('正在临时预览被拦截的 AI 修改'),
            action: SnackBarAction(
              label: '退出预览',
              onPressed: () {
                _aiPreviewSourceStart = null;
                _aiPreviewSourceEnd = null;
                _aiRevision = -1;
                unawaited(_onAiChanged());
              },
            ),
          ),
        );
      },
      onRefresh: (forceRefresh) => _requestAi(
        _chapterContent,
        _chapter.title,
        forceRefresh: forceRefresh,
        notifyErrors: false,
      ),
      onModeChanged: (mode) async {
        _aiTemporaryOriginal = false;
        await AiReadingController.instance.setBookDisplayMode(
          widget.bookId,
          mode,
        );
        _aiRevision = -1;
        await _onAiChanged();
      },
      onTemporaryOriginalChanged: (value) async {
        _aiTemporaryOriginal = value;
        _aiRevision = -1;
        await _onAiChanged();
      },
      onOpenEdit: _openAiEditDetails,
      onOpenQualityIssue: (issue) {
        // 面板自己会先关闭，等这一帧过去再弹查找面板，避免两个弹层打架。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(
            _showFind(
              initialQuery: issue.searchText,
              targetParagraph: issue.paragraphIndex,
              targetOffset: issue.start,
            ),
          );
        });
      },
      onOpenPunctuationIssue: (issue) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(
            _showFind(
              initialQuery: issue.searchText,
              targetParagraph: issue.paragraphIndex,
              targetOffset: issue.start,
            ),
          );
        });
      },
      commentHintsLoader: view.aiEnabled && view.consent
          ? () => _loadAiCommentHints()
          : null,
      previousParagraphsLoader: _previousChapterParagraphs,
      onOpenCommentHint: (hint) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(
            _showFind(
              initialQuery: hint.searchText,
              targetParagraph: hint.paragraphIndex,
              targetOffset: hint.start,
            ),
          );
        });
      },
      onSaveCommentHint: (hint) =>
          _saveCommentHintAsFeedback(view.snapshot, hint),
      customSnapshot: _effectiveReplacementSnapshot,
      replacementEngine: widget.replacementEngine,
      replacementContext: _replacementContext,
    );
  }

  /// 把面板里一条读者反馈记成反馈用例；评论来源不会再随提示词优化外发。
  Future<void> _saveCommentHintAsFeedback(
    AiChapterSnapshot snapshot,
    AiCommentHint hint,
  ) async {
    await AiFeedbackService.instance.addFromReaderComment(
      bookId: widget.bookId,
      chapterId: _chapter.itemId,
      snapshot: snapshot,
      paragraphIndex: hint.paragraphIndex,
      start: hint.start,
      end: hint.end,
      comment: hint.comment,
      isAuthor: hint.isAuthor,
    );
  }

  /// 本章的读者反馈候选：面板用。
  ///
  /// 面板只列「引文在正文里唯一命中」的那些，读者才能一键定位到原文。
  Future<List<AiCommentHint>> _loadAiCommentHints() async {
    final paragraphs = _currentAiView?.snapshot.paragraphs ?? const <String>[];
    if (paragraphs.isEmpty) return const <AiCommentHint>[];
    final quotes = await _loadChapterQuotes(
      itemId: _chapter.itemId,
      version: _chapter.version,
      ideas: _ideas,
      maxParagraphs: kAiCommentHintMaxParagraphs,
    );
    if (quotes.isEmpty) return const <AiCommentHint>[];
    return extractAiCommentHints(
      paragraphs: paragraphs,
      comments: quotes,
      bookAuthorId: await _bookAuthorId(),
    );
  }

  /// 交给模型的读者留言：全部留言都带，命中了引文的再加上引文。
  ///
  /// 读者报错时未必会规规矩矩引一句原文，那种留言同样有用，只是没有可定位
  /// 的引文——这时只带段号，让模型自己去读那一段。上游段评编号会先换算成
  /// 快照段落下标，映射不到时不带段号，避免让模型定位到错误段落。
  Future<List<AiReaderComment>> _chapterReaderComments({
    required String itemId,
    required String version,
    required ChapterContent content,
    required String title,
    ChapterIdeas? ideas,
  }) async {
    final AiChapterSnapshot snapshot;
    try {
      snapshot = AiChapterSnapshotBuilder.fromContent(content, title);
    } on AiSnapshotException {
      return const <AiReaderComment>[];
    }
    if (snapshot.paragraphs.isEmpty) return const <AiReaderComment>[];
    final quotes = await _loadChapterQuotes(
      itemId: itemId,
      version: version,
      ideas: ideas,
    );
    if (quotes.isEmpty) return const <AiReaderComment>[];
    return buildAiReaderComments(
      paragraphs: snapshot.paragraphs,
      quotes: quotes,
      upstreamParaIndexMap: aiSnapshotParaIndexMap(content, snapshot),
      bookAuthorId: await _bookAuthorId(),
    );
  }

  /// 本书作者账号：用来判断读者留言是不是作者本人发的。
  ///
  /// 上游的 `is_author` 标志只说明评论者在某本书里挂过作者标签，别的书的
  /// 作者同样是 true，不能拿来判断「本书作者」。真正的判断要拿本书作者的
  /// 账号来比，因此这里只认调用方带来的书籍详情；拿不到就不标注，也不为此
  /// 额外发网络请求。
  Future<String> _bookAuthorId() async {
    final supplied = widget.bookDetail?.author.id.trim() ?? '';
    if (supplied.isNotEmpty) return supplied;
    if (widget.bookDetailLoader == null) return '';
    try {
      return (await _loadReaderBookDetail()).author.id.trim();
    } catch (_) {
      return '';
    }
  }

  /// 本章的读者评论正文：面板与校对请求共用同一份，不重复请求。
  ///
  /// 复用阅读器已经拉到的段评清单，只补评论正文；调用方自带数据、本地书
  /// 或非番茄书源都不去碰网络。缓存规则（版本 / 段落上限 / 空结果不缓存）见
  /// [AiChapterCommentsCache]。
  Future<List<AiCommentQuote>> _loadChapterQuotes({
    required String itemId,
    required String version,
    ChapterIdeas? ideas,
    int maxParagraphs = kAiCommentFetchMaxParagraphs,
  }) async {
    if (widget.localOnly) return const <AiCommentQuote>[];
    if (!aiChapterHasFanqieComments(widget.bookId)) {
      return const <AiCommentQuote>[];
    }
    if (widget.ideasLoader != null || widget.chapterCache != null) {
      return const <AiCommentQuote>[];
    }
    return _aiCommentsCache.load(
      api: ApiClient.instance,
      bookId: widget.bookId,
      itemId: itemId,
      version: version,
      ideas: ideas,
      maxParagraphs: maxParagraphs,
    );
  }

  /// 上一章的正文：跨章重复只做报告，不交给模型改写。
  Future<List<String>> _previousChapterParagraphs() async {
    final index = _index;
    if (index <= 0) return const <String>[];
    final previous = _chapters[index - 1];
    var text = _chapterCache[previous.itemId];
    if (text == null) {
      final cache = widget.chapterCache ?? ChapterCacheStore.instance;
      text = await cache.read(
        bookId: widget.bookId,
        chapterId: previous.itemId,
      );
    }
    if (text == null || text.isEmpty) return const <String>[];
    return aiParagraphsFromChapterText(text, chapterTitle: previous.title);
  }

  Future<void> _onAiChanged() async {
    _tocAiStatusesFuture = null;
    if (_aiChangeRunning) {
      _aiChangeQueued = true;
      return;
    }
    _aiChangeRunning = true;
    try {
      do {
        _aiChangeQueued = false;
        await _runAiChangedOnce();
      } while (_aiChangeQueued && mounted);
    } finally {
      _aiChangeRunning = false;
    }
  }

  void _scheduleAiRetry(Duration delay) {
    _aiDeferTimer?.cancel();
    _aiDeferTimer = Timer(delay, () {
      if (mounted) unawaited(_onAiChanged());
    });
  }

  int _aiAnchorOffset() {
    final fromLayout = _chapterLayout?.sourceOffsetForDisplay(
      _textOffset,
      bias: TextBoundaryBias.start,
    );
    if (fromLayout != null) return fromLayout;
    final saved = _savedPosition?['textOffset'];
    if (saved is int) return saved;
    return _textOffset;
  }

  Future<void> _runAiChangedOnce() async {
    if (!mounted || _loading || _error != null) return;
    final controller = AiReadingController.instance;
    final liveStatus = controller.statusFor(widget.bookId, _chapter.itemId);
    final view = _currentAiView;
    final needsStatusRefresh =
        (liveStatus.running && view?.status != '校对中') ||
        (liveStatus.error != null && view?.lastError != liveStatus.error);
    final known = controller.knownDisplayRevision(
      widget.bookId,
      _chapter.itemId,
      view?.snapshot.canonicalHash,
    );
    if (!needsStatusRefresh && known != null && known == _aiRevision) {
      // No composition change for this chapter. A prefetch status for another
      // chapter still gets the joined-window refresh below.
      _scheduleJoinedAiRefresh();
      return;
    }
    final previousRevision = _aiRevision;
    if (_selection != null || _narrationRange != null) {
      _aiRefreshTimer?.cancel();
      _aiRefreshTimer = Timer(const Duration(milliseconds: 500), () {
        if (mounted) unawaited(_onAiChanged());
      });
      return;
    }
    // Do not replace the page under a PageView animation. The turn callback
    // commits the new page first; only then is it safe to read its anchor.
    if (_paged && (_pagedKey.currentState?.isTurning ?? false)) {
      _scheduleAiRetry(const Duration(milliseconds: 260));
      return;
    }
    // System TTS keeps an audio queue built from the old display text. Applying
    // a new layout mid-sentence would make the wash point at shifted text.
    // Hold the visual update until playback stops or pauses.
    final listening = ListeningSession.instance;
    if (listening.matchesBook(widget.bookId) &&
        listening.matchesChapter(_chapter.itemId)) {
      if (listening.playing) {
        _aiDeferredForListening = true;
        _scheduleAiRetry(const Duration(milliseconds: 600));
        return;
      }
      // Paused TTS still owns an audio queue built from the old text. Stop it
      // before replacing the page; resuming would otherwise read stale text.
      await AudioPlaybackScope.stopSystemTtsForBook(context, widget.bookId);
      if (!mounted) return;
    }
    final beforeAnchor = _aiAnchorOffset();
    final result = await _replaceContent(_chapterContent, _chapter.title);
    if (!mounted || _loading || _error != null) return;
    // A chapter switch may have landed while composing.
    if (result.source != _chapterContent) return;
    // Composition exposes a content-derived display revision. Prefetch status,
    // stream progress, or another chapter's bookkeeping must not clear the
    // reader layout: only a different final display does.
    if (_aiRevision == previousRevision && previousRevision != -1) {
      _aiDeferredForListening = false;
      _scheduleJoinedAiRefresh();
      return;
    }
    // The user may have turned a page while composing. Anchor on the page
    // currently on screen, not the page that was current when composition
    // started. When the previous pass already tore down the layout, fall back
    // to the saved source offset so a queued AI revision cannot reset to 0.
    _closeSearchSession();
    final anchor = _chapterLayout == null
        ? (_savedPosition?['textOffset'] as int?) ?? beforeAnchor
        : _aiAnchorOffset();
    _setState(() {
      _replacement = result;
      _chapterLayout = null;
      _layoutDisplayRevision = _aiRevision;
      _savedPosition = <String, dynamic>{
        'chapterId': _chapter.itemId,
        'positionVersion': 2,
        'textOffset': anchor.clamp(0, result.source.legacyText.length),
      };
      _needsRestore = true;
      _textOffset = anchor;
      _progressReady = false;
      // The old narration range points into the pre-AI text. Keep the wash
      // off until the next listening tick remaps it.
      _narrationRange = null;
    });
    if (result.error != null) {
      _showMessage('本章替换失败，已显示原文：${result.error}');
    }
    _aiDeferredForListening = false;
    _scheduleJoinedAiRefresh();
  }

  Chapter get _chapter => _chapters[_index];

  String? _editedChapterText(String chapterId) =>
      ReaderStyleStore.instance.chapterContentEdit(widget.bookId, chapterId);

  ChapterCache get _diskCache =>
      widget.chapterCache ?? ChapterCacheStore.instance;
  bool get _canRefreshCurrentOnlineChapter =>
      _chapters.isNotEmpty &&
      !_loading &&
      _error == null &&
      (widget.canRefreshChapter ?? !widget.localOnly) &&
      !_readerBookIsImported &&
      !_nativeEpub &&
      _editedChapterText(_chapter.itemId) == null;

  bool get _refreshingCurrentChapter =>
      _manualChapterRefreshes.contains(_chapter.itemId);

  CachedBook get _cachedBook => CachedBook(
    id: widget.bookId,
    title: widget.title,
    cover: widget.cover,
    chapters: _sourceChapters,
  );

  Future<void> _load({
    bool startAtEnd = false,
    ReaderChapterTurn? chapterTurn,
    Map<String, dynamic>? restorePosition,
  }) async {
    if (_chapters.isEmpty) return;
    _resetAutoRead();
    _cancelVideoOpen();
    _locationHighlightTimer?.cancel();
    _locationHighlight = null;
    _searchHighlight = null;
    _chapterFindSession = null;
    _progressPreviewActive = false;
    _pendingChapterPreview = null;
    _chapterPreviewFraction = null;
    _pagePreviewIndex = null;
    _pagePreviewStartPage = null;
    AiReadingController.instance.cancelPrefetch();
    _aiPreviewSourceStart = null;
    _aiPreviewSourceEnd = null;
    final generation = ++_loadGeneration;
    _replacementCancellation?.cancel();
    ++_replacementGeneration;
    final chapter = _chapter;
    _saveTimer?.cancel();
    _setState(() {
      _loading = true;
      _progressReady = false;
      _error = null;
      _content = '';
      _replacement = null;
      _aiView = null;
      _aiRevision = -1;
      _chapterContent = ChapterContent(blocks: const []);
      _chapterLayout = null;
      _foregroundLayoutJob = null;
      _layoutMode = null;
      _textOffset = 0;
      _pageIndex = 0;
      _needsRestore = true;
      _requestedStartAtEnd = startAtEnd;
      _sessionActive = false;
      _chapterTurnRequest = chapterTurn;
      _pendingTurnIdeas = null;
      _pendingTurnUnderlines = null;
      // Keep sliced work that still belongs to a neighbour of the chapter we
      // are moving to; only drop what can no longer be used.
      _prunePrebuildForCurrentChapter();
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);

    try {
      final loaded = await _chapterText(chapter);
      await _preferencesFuture;
      if (!mounted || generation != _loadGeneration) return;
      Map<String, dynamic>? saved;
      try {
        saved = restorePosition ?? await _history.load(widget.bookId);
        if (saved?['kind'] != null && saved?['kind'] != 'book') saved = null;
      } catch (_) {
        // History storage must not prevent an available chapter from opening.
      }
      if (!mounted || generation != _loadGeneration) return;
      // Cache updates may arrive while preferences/history are being read.
      final text =
          _editedChapterText(chapter.itemId) ??
          _chapterCache[chapter.itemId] ??
          loaded.text;
      final content = _parsedChapterBody(chapter, text);
      if (!_nativeEpub && content.withoutLeadingTitle(chapter.title).isEmpty) {
        throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
      }
      final replacement = await _replaceContent(content, chapter.title);
      if (!mounted || generation != _loadGeneration) return;
      final latestText =
          _editedChapterText(chapter.itemId) ?? _chapterCache[chapter.itemId];
      if (latestText != null && latestText != text) {
        await _load(
          startAtEnd: startAtEnd,
          chapterTurn: chapterTurn,
          restorePosition: restorePosition,
        );
        return;
      }
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final cachedIdeas = _paragraphCommentsEnabled
          ? _ideasCache[cacheKey]
          : null;
      final cachedUnderlines = _underlineCache[cacheKey];
      final currentUnderlineRevision = _underlineStore.changes.value;
      final ideas = cachedIdeas?.version == chapter.version
          ? cachedIdeas!.ideas
          : ChapterIdeas.empty;
      final underlines =
          cachedUnderlines?.version == chapter.version &&
              cachedUnderlines?.revision == currentUnderlineRevision
          ? cachedUnderlines
          : null;
      _setState(() {
        _replacement = replacement;
        _content = text;
        _chapterContent = content;
        _savedPosition = saved;
        _loading = false;
        _keepChapterEndAnchor = startAtEnd;
        // Reuse the last known decorations when the same chapter version is
        // opened again. This keeps the first layout identical to the final one;
        // refetching below may still update them if the data changed.
        _ideas = ideas;
        if (ideas.isNotEmpty) _resolveDesktopDiscussion(ideas);
        _underlines = underlines?.ids ?? const {};
        _paragraphUnderlineColors = underlines?.paragraphColors ?? const {};
        _rangeUnderlines = underlines?.ranges ?? const [];
        if (cachedIdeas != null) ++_ideasRevision;
        if (underlines != null) ++_underlineRevision;
        _selection = null;
        _selectionBarOpen = false;
      });
      // 墨水屏切章刷一次：弹窗/翻页之外的残影来源。首章打开不闪
      // （_lastEinkRefreshChapterId 在 initState 已记为首章）。
      if (_einkEpdActive && _lastEinkRefreshChapterId != chapter.itemId) {
        _lastEinkRefreshChapterId = chapter.itemId;
        _refreshEinkContent();
      }
      if (replacement.error != null) {
        _showMessage('本章替换失败，已显示原文：${replacement.error}');
      }
      unawaited(_prefetchAround(_index));
      if (_paragraphCommentsEnabled) {
        unawaited(_loadIdeas(chapter, generation));
      }
      unawaited(_loadUnderlines());
      if (!loaded.fetched && content.needsRefresh()) {
        unawaited(
          _refreshCachedChapterWithImages(chapter, content, generation),
        );
      }
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      _stopAutoTurn();
      _setState(() {
        _error = userFacingError(e);
        _loading = false;
        _chapterTurnRequest = null;
      });
    }
  }

  /// Parses a chapter body once per version and reuses it: the same text is
  /// parsed again when the reader comes back to this chapter.
  ChapterContent _parsedChapterBody(Chapter chapter, String text) {
    final key = '${chapter.itemId}@${chapter.version}';
    final cached = _preparedContents.remove(key);
    if (cached != null && cached.text == text) {
      _preparedContents[key] = cached;
      return cached.content;
    }
    final content = ChapterContent.fromCacheText(text);
    _preparedContents[key] = (text: text, content: content);
    while (_preparedContents.length > 4) {
      _preparedContents.remove(_preparedContents.keys.first);
    }
    return content;
  }

  Future<_LoadedChapter> _chapterText(
    Chapter chapter, {
    bool readDiskCache = true,
  }) async {
    final id = chapter.itemId;
    await ReaderStyleStore.instance.load();
    final edited = _editedChapterText(id);
    if (edited != null) return (text: edited, fetched: false);
    final cached = _chapterCache.remove(id);
    if (cached != null) {
      _chapterCache[id] = cached;
      return (text: cached, fetched: false);
    }
    final pending = _chapterRequests[id];
    if (pending != null) return pending;

    final request = _loadChapterText(chapter, readDiskCache: readDiskCache);
    _chapterRequests[id] = request;
    try {
      return await request;
    } finally {
      if (identical(_chapterRequests[id], request)) {
        _chapterRequests.remove(id);
      }
    }
  }

  bool get _usesChapterDiskCache =>
      !ImportedBookStore.isLocalBookId(widget.bookId) &&
      (!widget.localOnly ||
          widget.chapterCache != null ||
          widget.bookId.startsWith('shuqi:'));

  ChapterIllustrationScope? _illustrationScopeFor(Chapter chapter) {
    final cache = _diskCache;
    if (!_usesChapterDiskCache || cache is! ChapterCacheStore) return null;
    return (cache: cache, bookId: widget.bookId, chapterId: chapter.itemId);
  }

  Future<void> _refreshCachedChapterWithImages(
    Chapter chapter,
    ChapterContent content,
    int generation,
  ) async {
    final scope = _illustrationScopeFor(chapter);
    if (scope != null &&
        content.hasImages &&
        !content.needsRefresh(refreshImageUrls: false)) {
      try {
        if (await scope.cache.hasOfflineIllustrations(
          scope.bookId,
          scope.chapterId,
          content.images.map((image) => image.url),
        )) {
          return;
        }
      } catch (_) {
        // An unavailable local image store leaves the regular refresh intact.
      }
    }
    if (mounted && generation == _loadGeneration) {
      await _refreshCachedChapter(chapter);
    }
  }

  Future<String?> _readChapterDiskCache(Chapter chapter) async {
    if (!_usesChapterDiskCache) return null;
    try {
      final cached = await _diskCache.read(
        bookId: widget.bookId,
        chapterId: chapter.itemId,
      );
      if (cached != null &&
          cached.trim().isNotEmpty &&
          !ChapterContent.fromCacheText(
            cached,
          ).withoutLeadingTitle(chapter.title).isEmpty) {
        return cached;
      }
    } catch (_) {
      // A storage failure must not prevent online reading.
    }
    return null;
  }

  Future<_LoadedChapter> _chapterTextForSearch(
    Chapter chapter,
    ReaderFullSearchCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    if (!mounted) throw StateError('Reader closed');
    await ReaderStyleStore.instance.load();
    cancellation.throwIfCancelled();
    if (!mounted) throw StateError('Reader closed');
    final edited = _editedChapterText(chapter.itemId);
    if (edited != null) return (text: edited, fetched: false);
    // Imported books use their private files. A shared reader request already
    // owns its network slot, so neither path should wait for search pacing.
    if (!_usesChapterDiskCache ||
        _chapterCache.containsKey(chapter.itemId) ||
        _chapterRequests.containsKey(chapter.itemId)) {
      return _chapterText(chapter);
    }
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    final cached = await _readChapterDiskCache(chapter);
    cancellation.throwIfCancelled();
    if (!mounted) throw StateError('Reader closed');
    final latestEdited = _editedChapterText(chapter.itemId);
    if (latestEdited != null) return (text: latestEdited, fetched: false);
    if (cached != null &&
        revision == (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
      _rememberChapter(chapter.itemId, cached);
      return (text: cached, fetched: false);
    }
    if (_chapterCache.containsKey(chapter.itemId) ||
        _chapterRequests.containsKey(chapter.itemId)) {
      return _chapterText(chapter);
    }
    // Do not register a cancelable wait in _chapterRequests: the foreground
    // reader can join that map and must not inherit a search cancellation.
    await cancellation.beforeNetworkFetch();
    cancellation.throwIfCancelled();
    if (!mounted) throw StateError('Reader closed');
    // Recheck memory/shared work after waiting, but do not put another disk
    // read between the network slot and the actual request start.
    return _chapterText(chapter, readDiskCache: false);
  }

  Future<String> _fetchChapter(Chapter chapter) async {
    final loader = widget.chapterLoader;
    final ChapterContent content;
    if (loader == null) {
      if (widget.bookId.startsWith('shuqi:') ||
          ImportedBookStore.isLocalBookId(widget.bookId)) {
        throw const ApiException('此来源的章节未缓存，请从书籍详情重新打开');
      }
      if (!_usesCore) {
        final plugin = PluginManager.instance.resolvePluginForItemSource(
          _shelfEntry.source,
        );
        if (plugin == null || !plugin.supportsContent) {
          throw const ApiException('原书源不可用或不支持正文，请检查插件');
        }
        final res = await PluginManager.instance.content(
          plugin,
          _shelfEntry.id,
          chapter.itemId,
        );
        content = ChapterContent.fromPlainText(
          res.paragraphs.join('\n'),
          illustrationsChecked: true,
        );
      } else {
        final request = _chapterRequestHandles.start(chapter.itemId);
        try {
          content = await ApiClient.instance.withCancellation(
            request,
            () => ApiClient.instance.chapterContent(chapter.itemId),
          );
        } finally {
          _chapterRequestHandles.finish(chapter.itemId, request);
        }
      }
    } else {
      final text = await loader(chapter);
      content = ChapterContent.isStructuredCache(text)
          ? ChapterContent.fromCacheText(text)
          : ChapterContent.fromPlainText(text, illustrationsChecked: true);
    }
    if (content.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
    }
    return content.toCacheText();
  }

  Future<void> _refreshCachedChapter(Chapter chapter) async {
    if (_editedChapterText(chapter.itemId) != null ||
        _manualChapterRefreshes.contains(chapter.itemId) ||
        widget.localOnly ||
        ImportedBookStore.isLocalBookId(widget.bookId)) {
      return;
    }
    final pending = _chapterRefreshes[chapter.itemId];
    if (pending != null) return pending;
    final request = _upgradeChapter(chapter);
    _chapterRefreshes[chapter.itemId] = request;
    try {
      await request;
    } finally {
      if (identical(_chapterRefreshes[chapter.itemId], request)) {
        _chapterRefreshes.remove(chapter.itemId);
      }
    }
  }

  /// Explicitly fetches the chapter the reader is showing, bypassing memory
  /// and disk caches. Cache persistence happens before the visible text is
  /// replaced, so a failed request or write leaves the old chapter readable.
  Future<void> _refreshCurrentOnlineChapter() async {
    if (!_canRefreshCurrentOnlineChapter) return;
    final chapter = _chapter;
    if (_manualChapterRefreshes.contains(chapter.itemId)) return;

    final loadGeneration = _loadGeneration;
    // Reserve a newer cache generation immediately. This makes a prefetch,
    // automatic cache upgrade, or foreground cache read already in flight
    // discard its older result when it completes.
    final revision = (_chapterCacheRevisions[chapter.itemId] ?? 0) + 1;
    _chapterCacheRevisions[chapter.itemId] = revision;
    _manualChapterRefreshes.add(chapter.itemId);
    _setState(() {});
    _showMessage('正在刷新本章…');
    var cacheWritten = false;
    try {
      // Keep this request independent from prefetch/upgrade request handles.
      // Superseding their tracker slot could make an older foreground load
      // retry and steal the slot back from the user's explicit refresh.
      final loader = widget.chapterLoader;
      final ChapterContent fetched;
      if (loader == null) {
        fetched = _usesCore
            ? await ApiClient.instance.chapterContent(chapter.itemId)
            : ChapterContent.fromCacheText(await _fetchChapter(chapter));
      } else {
        final loadedText = await loader(chapter);
        fetched = ChapterContent.isStructuredCache(loadedText)
            ? ChapterContent.fromCacheText(loadedText)
            : ChapterContent.fromPlainText(
                loadedText,
                illustrationsChecked: true,
              );
      }
      final text = fetched.toCacheText();
      if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
        throw const ApiException('本章暂无可显示正文，未替换现有内容');
      }
      final previousText =
          _chapterCache[chapter.itemId] ??
          (chapter.itemId == _chapter.itemId ? _content : null);
      final previous = previousText == null
          ? null
          : ChapterContent.fromCacheText(previousText);
      final complete = fetched.preferCompleteCache(previous);
      if (!identical(complete, fetched)) {
        throw const ApiException('刷新返回的正文不完整，已保留现有内容');
      }
      if (!mounted ||
          loadGeneration != _loadGeneration ||
          chapter.itemId != _chapter.itemId ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0) ||
          _editedChapterText(chapter.itemId) != null) {
        return;
      }

      // Conversion can fail independently of fetching. Prepare it before the
      // disk commit so that failure leaves both the old body and cache intact.
      final previousAiView = _aiView;
      final previousAiRevision = _aiRevision;
      final replacementGeneration = ++_replacementGeneration;
      final replacement = await _replaceContent(fetched, chapter.title);
      final preparedAiView = _aiView;
      void restoreAiView() {
        if (identical(_aiView, preparedAiView)) {
          _aiView = previousAiView;
          _aiRevision = previousAiRevision;
        }
      }

      bool isCurrent() =>
          mounted &&
          loadGeneration == _loadGeneration &&
          replacementGeneration == _replacementGeneration &&
          chapter.itemId == _chapter.itemId &&
          revision == (_chapterCacheRevisions[chapter.itemId] ?? 0) &&
          _editedChapterText(chapter.itemId) == null;
      if (!isCurrent()) {
        restoreAiView();
        return;
      }

      if (_usesChapterDiskCache) {
        try {
          await _ensureCatalog();
          if (!isCurrent()) {
            restoreAiView();
            return;
          }
          await _diskCache.write(
            bookId: widget.bookId,
            chapterId: chapter.itemId,
            title: chapter.title,
            text: text,
          );
          cacheWritten = true;
        } catch (_) {
          restoreAiView();
          rethrow;
        }
      }

      if (!isCurrent()) {
        restoreAiView();
        return;
      }
      if (text == _content && _chapterCache[chapter.itemId] == text) {
        restoreAiView();
      } else {
        await _onChapterContentAvailable(
          chapter,
          text,
          preparedContent: fetched,
          preparedReplacement: replacement,
        );
        if (!identical(_chapterContent, fetched)) {
          restoreAiView();
        }
      }
      if (mounted &&
          loadGeneration == _loadGeneration &&
          chapter.itemId == _chapter.itemId &&
          _chapterCache[chapter.itemId] == text) {
        _showMessage('本章已刷新');
      }
    } catch (error) {
      if (mounted &&
          loadGeneration == _loadGeneration &&
          chapter.itemId == _chapter.itemId &&
          revision == (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        _showMessage(
          cacheWritten
              ? '正文已获取，但当前页面未能完成更新'
              : error is ApiException
              ? error.message
              : '刷新本章失败，已保留原文和阅读进度',
        );
      }
    } finally {
      _manualChapterRefreshes.remove(chapter.itemId);
      if (mounted) _setState(() {});
    }
  }

  Future<void> _upgradeChapter(Chapter chapter) async {
    if (_editedChapterText(chapter.itemId) != null) return;
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    final writeToken = _chapterCacheWriteToken();
    try {
      final text = await _fetchChapter(chapter);
      if (!mounted ||
          _editedChapterText(chapter.itemId) != null ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        return;
      }
      final content = ChapterContent.fromCacheText(text);
      // This request only refreshes an existing cache, even if its memory
      // entry was evicted while fetching. Partial content cannot improve it.
      if (!content.illustrationsChecked) return;
      var catalogReady = true;
      try {
        await _ensureCatalog(writeToken: writeToken);
      } catch (_) {
        catalogReady = false;
      }
      if (!mounted ||
          _editedChapterText(chapter.itemId) != null ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        return;
      }
      final update = _onChapterContentAvailable(chapter, text);
      // The callback publishes its raw cache revision synchronously before
      // awaiting conversion. A newer batch may supersede it during that await.
      final publishedRevision = _chapterCacheRevisions[chapter.itemId] ?? 0;
      await update;
      if (!catalogReady ||
          !mounted ||
          _editedChapterText(chapter.itemId) != null ||
          publishedRevision != (_chapterCacheRevisions[chapter.itemId] ?? 0) ||
          _chapterCache[chapter.itemId] != text) {
        return;
      }
      try {
        await _writeFetchedChapter(chapter, text, writeToken: writeToken);
      } catch (_) {
        // A disk failure does not hide newly fetched illustrations.
      }
    } catch (_) {
      // Legacy text remains immediately readable, including while offline.
    }
  }

  void _rememberChapter(String id, String text) {
    _chapterCache.remove(id);
    _chapterCache[id] = text;
    while (_chapterCache.length > 5) {
      _chapterCache.remove(
        _chapterCache.keys.firstWhere((id) => id != _chapter.itemId),
      );
    }
  }

  // Note: 批量补图与预取共享缓存版本，迟到旧结果不能覆盖新图文；见
  // .agents/notes/implemented/bug-fix/2026-09-10-reader-illustrations.md
  Future<void> _onChapterContentAvailable(
    Chapter chapter,
    String text, {
    ChapterContent? preparedContent,
    TextReplacementResult? preparedReplacement,
  }) async {
    // A cache hit must not invalidate an in-flight signature refresh.
    if (!mounted ||
        _editedChapterText(chapter.itemId) != null ||
        _chapterCache[chapter.itemId] == text) {
      return;
    }
    final fetched = preparedContent ?? ChapterContent.fromCacheText(text);
    final cached = _chapterCache[chapter.itemId];
    final previous = cached == null
        ? null
        : ChapterContent.fromCacheText(cached);
    final content = fetched.preferCompleteCache(previous);
    if (!identical(content, fetched)) return;
    _chapterCacheRevisions.update(
      chapter.itemId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    _rememberChapter(chapter.itemId, text);
    // The same chapter may have been left and reopened while this one
    // deduplicated refresh was pending. Its identity still makes it current.
    if (_loading || chapter.itemId != _chapter.itemId || text == _content) {
      return;
    }
    final generation = ++_replacementGeneration;
    final loadGeneration = _loadGeneration;
    final replacement =
        preparedReplacement ?? await _replaceContent(content, chapter.title);
    if (!mounted ||
        _editedChapterText(chapter.itemId) != null ||
        generation != _replacementGeneration ||
        loadGeneration != _loadGeneration ||
        chapter.itemId != _chapter.itemId ||
        _chapterCache[chapter.itemId] != text) {
      return;
    }
    final hasImages = _chapterContent.hasImages;
    final restoring = _needsRestore;
    final offset = hasImages
        ? _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? _textOffset
        : _chapterLayout?.legacyOffsetForText(_textOffset) ?? _textOffset;
    _closeSearchSession();
    _setState(() {
      if (restoring) {
        // A fast refresh may finish before the old cache's first layout.
        // Preserve the history/start-at-end request until it is restored.
        if (!hasImages && _savedPosition?['positionVersion'] == 2) {
          _savedPosition = {...?_savedPosition, 'positionVersion': 1};
        }
      } else {
        _savedPosition = {
          'chapterId': chapter.itemId,
          'positionVersion': hasImages ? 2 : 1,
          'textOffset': offset,
        };
        _requestedStartAtEnd = false;
      }
      _content = text;
      _chapterContent = content;
      _replacement = replacement;
      _selection = null;
      _chapterLayout = null;
      _layoutMode = null;
      _needsRestore = true;
      _progressReady = false;
    });
  }

  ChapterCacheWriteToken? _chapterCacheWriteToken() {
    final cache = _diskCache;
    return _usesChapterDiskCache && cache is ChapterCacheWriteFence
        ? (cache as ChapterCacheWriteFence).writeToken(widget.bookId)
        : null;
  }

  Future<void> _writeFetchedChapter(
    Chapter chapter,
    String text, {
    required ChapterCacheWriteToken? writeToken,
  }) async {
    final cache = _diskCache;
    if (cache is ChapterCacheWriteFence && writeToken != null) {
      await (cache as ChapterCacheWriteFence).writeIfCurrent(
        token: writeToken,
        bookId: widget.bookId,
        chapterId: chapter.itemId,
        title: chapter.title,
        text: text,
      );
      return;
    }
    await cache.write(
      bookId: widget.bookId,
      chapterId: chapter.itemId,
      title: chapter.title,
      text: text,
    );
  }

  Future<void> _ensureCatalog({ChapterCacheWriteToken? writeToken}) {
    final cache = _diskCache;
    final token = writeToken ?? _chapterCacheWriteToken();
    final sameToken =
        _catalogWriteToken?.bookId == token?.bookId &&
        _catalogWriteToken?.clearRevision == token?.clearRevision &&
        _catalogWriteToken?.bookRevision == token?.bookRevision;
    final current = _catalogFuture;
    if (current != null && sameToken) return current;

    late final Future<void> operation;
    operation = (() async {
      try {
        if (cache is ChapterCacheWriteFence && token != null) {
          await (cache as ChapterCacheWriteFence).saveBookIfCurrent(
            _cachedBook,
            token: token,
          );
        } else {
          await cache.saveBook(_cachedBook);
        }
      } catch (_) {
        if (identical(_catalogFuture, operation)) {
          _catalogFuture = null;
          _catalogWriteToken = null;
        }
        rethrow;
      }
    })();
    _catalogFuture = operation;
    _catalogWriteToken = token;
    return operation;
  }

  Future<_LoadedChapter> _loadChapterText(
    Chapter chapter, {
    bool readDiskCache = true,
  }) async {
    final edited = _editedChapterText(chapter.itemId);
    if (edited != null) return (text: edited, fetched: false);
    final writeToken = _chapterCacheWriteToken();
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    bool superseded() =>
        _editedChapterText(chapter.itemId) != null ||
        revision != (_chapterCacheRevisions[chapter.itemId] ?? 0);
    String? text = readDiskCache ? await _readChapterDiskCache(chapter) : null;
    if (superseded()) return _latestChapterText(chapter);
    final fetched = text == null;
    if (fetched) {
      try {
        text = await _fetchChapter(chapter);
      } catch (_) {
        if (superseded()) return _latestChapterText(chapter);
        rethrow;
      }
      if (superseded()) return _latestChapterText(chapter);
      var chapterSuperseded = false;
      if (mounted && _usesChapterDiskCache) {
        try {
          await _ensureCatalog(writeToken: writeToken);
          if (superseded()) {
            chapterSuperseded = true;
          } else if (mounted) {
            await _writeFetchedChapter(chapter, text, writeToken: writeToken);
          }
        } catch (_) {
          // Cache management reports storage errors; keep the fetched text usable.
        }
      }
      if (chapterSuperseded) return _latestChapterText(chapter);
    }
    if (superseded()) return _latestChapterText(chapter);
    if (mounted) _rememberChapter(chapter.itemId, text);
    return (text: text, fetched: fetched);
  }

  Future<_LoadedChapter> _latestChapterText(Chapter chapter) async {
    final edited = _editedChapterText(chapter.itemId);
    if (edited != null) return (text: edited, fetched: false);
    final cached = _chapterCache[chapter.itemId];
    return cached == null
        ? _loadChapterText(chapter)
        : (text: cached, fetched: false);
  }

  Future<void> _prefetchAround(int index) async {
    final count = _preferences.neighborChapterPrefetchCount;
    if (!mounted ||
        !_routeCurrent ||
        count <= 0 ||
        index < 0 ||
        index >= _chapters.length) {
      return;
    }
    final generation = ++_chapterPrefetchGeneration;
    final first = (index - count).clamp(0, _chapters.length - 1);
    final last = (index + count).clamp(0, _chapters.length - 1);
    for (var neighbor = first; neighbor <= last; neighbor++) {
      if (!mounted ||
          !_routeCurrent ||
          generation != _chapterPrefetchGeneration) {
        break;
      }
      if (neighbor == index) continue;
      final chapter = _chapters[neighbor];
      // Text, paragraph ideas and saved marks all feed the pre-built layout,
      // so fetch them together and let the builder measure the bubbles once.
      await Future.wait<void>([
        _quietly(_chapterText(chapter).then((_) {})),
        _prefetchChapterIdeas(chapter, generation),
        _prefetchChapterUnderlines(chapter, generation),
      ]);
    }
    // Text is in memory now; measure the next chapter's layout in slices so
    // switching to it does not do the whole chapter in one frame.
    unawaited(_scheduleLayoutPrebuildAround(index, generation));
  }

  /// Awaits [future] and swallows failures: neighbour prefetching is
  /// opportunistic and the foreground load reports its own errors.
  Future<void> _quietly(Future<void> future) async {
    try {
      await future;
    } catch (_) {
      // Intentionally ignored.
    }
  }

  /// Fetches paragraph ideas for a neighbour chapter so the sliced pre-build
  /// measures the paragraph bubbles in the same pass. Mirrors [_loadIdeas]'s
  /// availability guards; failures stay silent because ideas are decoration.
  Future<void> _prefetchChapterIdeas(Chapter chapter, int generation) async {
    // Joined scrolling loads adjacent ideas itself; do not fetch twice.
    if (_joined) return;
    if (!_paragraphCommentsEnabled) return;
    if (widget.localOnly) return;
    final loader = widget.ideasLoader;
    if (loader == null && !_usesCore) return;
    if (loader == null && widget.chapterCache != null) return;
    try {
      final ideas = await (loader ?? _defaultIdeas)(
        chapter.itemId,
      ).timeout(const Duration(seconds: 2));
      if (!mounted || generation != _chapterPrefetchGeneration) return;
      if (!_paragraphCommentsEnabled) return;
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final previous = _ideasCache[cacheKey];
      if (previous?.version == chapter.version &&
          _sameChapterIdeas(previous!.ideas, ideas)) {
        return;
      }
      _ideasCache[cacheKey] = (version: chapter.version, ideas: ideas);
      while (_ideasCache.length > 12) {
        _ideasCache.remove(_ideasCache.keys.first);
      }
    } catch (_) {
      // Decoration only; the on-screen load reports its own result.
    }
  }

  /// Fetches saved underline marks for a neighbour chapter so the pre-build
  /// includes them. Without this the first visit applies them after the
  /// boundary animation, which re-measures the whole chapter.
  Future<void> _prefetchChapterUnderlines(
    Chapter chapter,
    int generation,
  ) async {
    // Joined scrolling loads adjacent marks itself; do not fetch twice.
    if (_joined) return;
    if (widget.underlineStore == null && !ReaderUnderlineStore.hiveReady) {
      return;
    }
    final store = _underlineStore;
    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!mounted || generation != _chapterPrefetchGeneration) return;
        final revision = store.changes.value;
        final saved = await store.load(widget.bookId, chapter.itemId);
        final ranges = await store.loadRanges(widget.bookId, chapter.itemId);
        if (!mounted || generation != _chapterPrefetchGeneration) return;
        if (store.changes.value != revision) continue;
        final ids = {for (final entry in saved.values) entry.id};
        final paragraphColors = {
          for (final entry in saved.values)
            if (entry.color != null) entry.id: entry.color!,
        };
        final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
        final previous = _underlineCache[cacheKey];
        final unchanged =
            previous?.version == chapter.version &&
            previous?.revision == revision &&
            setEquals(previous!.ids, ids) &&
            mapEquals(previous.paragraphColors, paragraphColors) &&
            _sameRangeUnderlines(previous.ranges, ranges);
        if (unchanged) return;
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
        return;
      }
    } catch (_) {
      // Marks are decoration; the on-screen load retries when opened.
    }
  }

  String _replacementSignature(TextReplacementResult? result) {
    if (result == null) return 'null';
    final out = StringBuffer()
      ..write(result.displayTitle ?? '')
      ..write('\u0000');
    for (final block in result.source.blocks) {
      out
        ..write('\u0001')
        ..write(block.readerText);
    }
    for (final block in result.content.blocks) {
      out
        ..write('\u0002')
        ..write(block.readerText);
    }
    return out.toString();
  }

  /// Replacement for a chapter that is not the one on screen: the same
  /// pipeline as [_replaceContent] without touching the live AI view.
  Future<TextReplacementResult> _replaceContentQuiet(
    Chapter chapter,
    ChapterContent content,
  ) async {
    await _replacementStore.load();
    final controller = AiReadingController.instance;
    while (true) {
      final snapshot = _effectiveReplacementSnapshot;
      final view = await controller.viewFor(
        bookId: widget.bookId,
        chapterId: chapter.itemId,
        chapterTitle: chapter.title,
        content: content,
        customSnapshot: snapshot,
        replacementEngine: widget.replacementEngine,
        replacementContext: _replacementContext,
      );
      if (snapshot.revision != _replacementStore.snapshot.revision) continue;
      return ReaderContentConfig.transformReplacement(
        view.composition.replacement,
        ReaderStyleStore.instance.book(widget.bookId),
      );
    }
  }

  ReaderChapterLayoutBuilder _createChapterLayoutBuilder({
    required Chapter chapter,
    required ChapterContent content,
    required TextReplacementResult? replacement,
    required ReaderLayoutSpec spec,
    required ChapterIdeas ideas,
    required Set<int> underlines,
    required Map<int, int> underlineColors,
    required bool bubblesVisible,
    required Widget Function(
      int paraIndex,
      int count,
      ParagraphBubbleVariant variant,
    )?
    bubbleBuilder,
  }) => ReaderChapterLayoutBuilder(
    title: chapter.title,
    content: content,
    replacement: replacement,
    spec: spec,
    inlineImages: _readerSceneImages(chapter.itemId),
    inlineImageHeight: _readerSceneHeight,
    illustrationScope: _illustrationScopeFor(chapter),
    paragraphBubbles: bubblesVisible ? ideas.bubbleCounts : const {},
    paragraphBubbleVariants: bubblesVisible ? ideas.bubbleVariants : const {},
    underlinedParagraphs: underlines,
    paragraphUnderlineColors: {
      for (final entry in underlineColors.entries)
        entry.key: Color(entry.value),
    },
    defaultParagraphUnderlineColor: _effectivePreset.selectionUnderlineColor,
    bubbleBuilder: bubbleBuilder,
  );

  bool _foregroundLayoutJobMatches(
    _PreparedLayoutJob job,
    String key,
    ReaderLayoutSpec spec,
    bool bubblesVisible,
    Chapter chapter,
    ChapterIdeas ideas,
  ) =>
      job.key == key &&
      job.chapterId == chapter.itemId &&
      job.version == chapter.version &&
      job.spec == spec &&
      job.bubblesVisible == bubblesVisible &&
      job.contentText == _content &&
      job.replacementSignature == _replacementSignature(_replacement) &&
      _sameChapterIdeas(job.ideas, ideas) &&
      setEquals(job.underlines, _underlines) &&
      mapEquals(job.paragraphUnderlineColors, _paragraphUnderlineColors);

  bool _foregroundJobStillValid(_PreparedLayoutJob job) {
    if (_loading || _chapters.isEmpty || _index >= _chapters.length) {
      return false;
    }
    final chapter = _chapters[_index];
    return _foregroundLayoutJobMatches(
      job,
      _preparedLayoutKey(chapter, job.spec, job.bubblesVisible),
      job.spec,
      _preferences.showParagraphBubbles,
      chapter,
      _ideas,
    );
  }

  /// Measures the foreground chapter in small slices instead of blocking one
  /// build frame with a whole-chapter `measureAll()`. Small chapters still
  /// finish in the same call; large ones finish from post-frame slices while
  /// the loading/outgoing surface stays on screen.
  ReaderChapterLayout? _stepForegroundLayout(
    ReaderLayoutSpec spec,
    bool bubblesVisible,
    Chapter chapter,
    ChapterIdeas ideas,
  ) {
    final key = _preparedLayoutKey(chapter, spec, bubblesVisible);
    var job = _foregroundLayoutJob;
    if (job != null &&
        !_foregroundLayoutJobMatches(
          job,
          key,
          spec,
          bubblesVisible,
          chapter,
          ideas,
        )) {
      _foregroundLayoutJob = null;
      job = null;
    }
    if (job == null) {
      final builder = _createChapterLayoutBuilder(
        chapter: chapter,
        content: _chapterContent,
        replacement: _replacement,
        spec: spec,
        ideas: ideas,
        underlines: _underlines,
        underlineColors: _paragraphUnderlineColors,
        bubblesVisible: bubblesVisible,
        bubbleBuilder: bubblesVisible
            ? (paraIndex, count, variant) => _buildParagraphBubble(
                paraIndex,
                count,
                variant,
                sourceChapter: chapter,
                sourceIdeas: ideas,
              )
            : null,
      );
      job = _PreparedLayoutJob(
        key: key,
        chapterId: chapter.itemId,
        version: chapter.version,
        spec: spec,
        bubblesVisible: bubblesVisible,
        contentText: _content,
        replacement: _replacement,
        replacementSignature: _replacementSignature(_replacement),
        ideas: ideas,
        underlines: _underlines,
        paragraphUnderlineColors: _paragraphUnderlineColors,
        builder: builder,
      );
      _foregroundLayoutJob = job;
    }
    final activeJob = job;
    final watch = Stopwatch()..start();
    while (!activeJob.builder.isDone && watch.elapsedMilliseconds < 6) {
      activeJob.builder.step(maxElements: 6);
    }
    if (activeJob.builder.isDone) {
      _foregroundLayoutJob = null;
      return activeJob.builder.result!.withVisualSpec(spec);
    }
    _scheduleForegroundLayoutPump();
    return null;
  }

  void _scheduleForegroundLayoutPump() {
    if (_foregroundLayoutPumpScheduled) return;
    _foregroundLayoutPumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _foregroundLayoutPumpScheduled = false;
      _pumpForegroundLayout();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pumpForegroundLayout() {
    if (!mounted) {
      _foregroundLayoutJob = null;
      return;
    }
    final job = _foregroundLayoutJob;
    if (job == null) return;
    if (!_foregroundJobStillValid(job)) {
      _foregroundLayoutJob = null;
      return;
    }
    final watch = Stopwatch()..start();
    while (!job.builder.isDone && watch.elapsedMilliseconds < 5) {
      job.builder.step(maxElements: 6);
    }
    if (!job.builder.isDone) {
      _scheduleForegroundLayoutPump();
      return;
    }
    if (!_foregroundJobStillValid(job)) {
      _foregroundLayoutJob = null;
      return;
    }
    _foregroundLayoutJob = null;
    _preparedLayouts[job.key] = _PreparedChapterLayout.fromJob(
      job,
      job.builder.result!.withVisualSpec(job.spec),
    );
    while (_preparedLayouts.length > 3) {
      _preparedLayouts.remove(_preparedLayouts.keys.first);
    }
    _setState(() {});
  }

  /// Queues both neighbours of [index] for a sliced layout pre-build.
  /// The next chapter goes first: it is the direction most readers take, and
  /// going back one chapter must hit the cache as well.
  /// Drops sliced pre-build work that no longer belongs to a neighbour of the
  /// chapter now on screen. Work for the chapters on either side survives a
  /// chapter switch instead of being discarded and started over.
  void _prunePrebuildForCurrentChapter() {
    if (_nativeEpub) return;
    final count = _preferences.neighborChapterPrefetchCount;
    bool isNeighbour(String chapterId) {
      if (count <= 0) return false;
      final first = (_index - count).clamp(0, _chapters.length - 1);
      final last = (_index + count).clamp(0, _chapters.length - 1);
      for (var i = first; i <= last; i++) {
        if (i != _index && _chapters[i].itemId == chapterId) return true;
      }
      return false;
    }

    final job = _preparedLayoutJob;
    if (job != null && !isNeighbour(job.chapterId)) {
      _preparedLayoutJob = null;
    }
    _layoutPrebuildQueue.removeWhere((chapter) => !isNeighbour(chapter.itemId));
  }

  Future<void> _scheduleLayoutPrebuildAround(int index, int generation) async {
    // Joined scrolling builds adjacent chapters in its own loader; neighbour
    // pre-build entries cannot be consumed there.
    if (_nativeEpub || _joined) return;
    // The spec of the chapter that just finished loading is usually available
    // already; only wait for a frame when it is not.
    var spec = _chapterLayout?.spec;
    if (spec == null) {
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || generation != _chapterPrefetchGeneration) return;
      spec = _chapterLayout?.spec;
    }
    if (spec == null) return;
    final bubblesVisible = _preferences.showParagraphBubbles;
    for (final candidate in <int>[index + 1, index - 1]) {
      if (candidate < 0 || candidate >= _chapters.length) continue;
      final chapter = _chapters[candidate];
      final key = _preparedLayoutKey(chapter, spec, bubblesVisible);
      if (_preparedLayouts.containsKey(key)) continue;
      if (_preparedLayoutJob?.key == key) continue;
      if (_layoutPrebuildQueue.any(
        (queued) => queued.itemId == chapter.itemId,
      )) {
        continue;
      }
      _layoutPrebuildQueue.add(chapter);
    }
    _schedulePreparedLayoutPump();
  }

  Future<void> _startLayoutPrebuild(Chapter chapter) async {
    if (!mounted || _nativeEpub || _joined) return;
    final spec = _chapterLayout?.spec;
    if (spec == null) return;
    final bubblesVisible = _preferences.showParagraphBubbles;
    final key = _preparedLayoutKey(chapter, spec, bubblesVisible);
    if (_preparedLayouts.containsKey(key)) return;
    final sceneRevision = _readerSceneRevision;
    final highlightRevision = ReaderHighlightRuleStore.instance.revision;
    final characterRevision = ReaderCharacterStore.instance.revision;
    final underlineStore = _underlineStore;
    final underlineRevision = underlineStore.changes.value;
    bool snapshotStillValid() =>
        mounted &&
        _readerSceneRevision == sceneRevision &&
        ReaderHighlightRuleStore.instance.revision == highlightRevision &&
        ReaderCharacterStore.instance.revision == characterRevision &&
        underlineStore.changes.value == underlineRevision;
    bool isNeighbour() => _isLayoutPrebuildNeighbour(chapter);
    String text;
    try {
      final loaded = await _chapterText(chapter);
      if (!snapshotStillValid() || !isNeighbour()) return;
      text =
          _editedChapterText(chapter.itemId) ??
          _chapterCache[chapter.itemId] ??
          loaded.text;
    } catch (_) {
      return;
    }
    final content = _parsedChapterBody(chapter, text);
    TextReplacementResult replacement;
    try {
      replacement = await _replaceContentQuiet(chapter, content);
    } catch (_) {
      return;
    }
    if (!mounted || _preparedLayoutJob != null) return;
    // A viewport/font/rule change while the text was loading invalidates the
    // spec, scene and pre-build key. The 段评 switch may also have flipped.
    if (!snapshotStillValid() ||
        !isNeighbour() ||
        _chapterLayout?.spec != spec ||
        _preferences.showParagraphBubbles != bubblesVisible ||
        _preparedLayoutKey(chapter, spec, bubblesVisible) != key ||
        _preparedLayouts.containsKey(key)) {
      return;
    }
    final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
    final cachedIdeas = bubblesVisible ? _ideasCache[cacheKey] : null;
    final ideas = cachedIdeas?.version == chapter.version
        ? cachedIdeas!.ideas
        : ChapterIdeas.empty;
    final cachedUnderlines = _underlineCache[cacheKey];
    if (cachedUnderlines != null &&
        cachedUnderlines.revision != underlineStore.changes.value) {
      return;
    }
    final underlines = cachedUnderlines?.version == chapter.version
        ? cachedUnderlines
        : null;
    final builder = _createChapterLayoutBuilder(
      chapter: chapter,
      content: content,
      replacement: replacement,
      spec: spec,
      ideas: ideas,
      underlines: underlines?.ids ?? const {},
      underlineColors: underlines?.paragraphColors ?? const {},
      bubblesVisible: bubblesVisible,
      bubbleBuilder: bubblesVisible
          ? (paraIndex, count, variant) => _buildParagraphBubble(
              paraIndex,
              count,
              variant,
              sourceChapter: chapter,
              sourceIdeas: ideas,
            )
          : null,
    );
    _preparedLayoutJob = _PreparedLayoutJob(
      key: key,
      chapterId: chapter.itemId,
      version: chapter.version,
      spec: spec,
      bubblesVisible: bubblesVisible,
      contentText: text,
      replacement: replacement,
      replacementSignature: _replacementSignature(replacement),
      ideas: ideas,
      underlines: underlines?.ids ?? const {},
      paragraphUnderlineColors: underlines?.paragraphColors ?? const {},
      builder: builder,
    );
  }

  bool _isLayoutPrebuildNeighbour(Chapter chapter) {
    final count = _preferences.neighborChapterPrefetchCount;
    if (count <= 0 || _chapters.isEmpty) return false;
    final first = (_index - count).clamp(0, _chapters.length - 1);
    final last = (_index + count).clamp(0, _chapters.length - 1);
    for (var i = first; i <= last; i++) {
      if (i == _index) continue;
      final candidate = _chapters[i];
      if (candidate.itemId == chapter.itemId &&
          candidate.version == chapter.version) {
        return true;
      }
    }
    return false;
  }

  String _preparedLayoutKey(
    Chapter chapter,
    ReaderLayoutSpec spec,
    bool bubblesVisible,
  ) =>
      '${chapter.itemId}@${chapter.version}@${spec.hashCode}@$bubblesVisible@$_readerSceneRevision@${ReaderHighlightRuleStore.instance.revision}@${ReaderCharacterStore.instance.revision}';

  bool _preparedJobStillValid(_PreparedLayoutJob job) {
    if (!mounted || _nativeEpub || _joined || _chapters.isEmpty) return false;
    if (_chapterLayout?.spec != job.spec ||
        _preferences.showParagraphBubbles != job.bubblesVisible) {
      return false;
    }
    Chapter? chapter;
    for (final candidate in _chapters) {
      if (candidate.itemId == job.chapterId &&
          candidate.version == job.version) {
        chapter = candidate;
        break;
      }
    }
    if (chapter == null || !_isLayoutPrebuildNeighbour(chapter)) return false;
    return _preparedLayoutKey(chapter, job.spec, job.bubblesVisible) == job.key;
  }

  void _schedulePreparedLayoutPump({bool requestFrame = true}) {
    if (_preparedLayoutJob == null &&
        _layoutPrebuildQueue.isEmpty &&
        !_prebuildStarting) {
      return;
    }
    if (_preparedLayoutPumpScheduled) {
      if (requestFrame) WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    _preparedLayoutPumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _preparedLayoutPumpScheduled = false;
      _pumpPreparedLayout();
    });
    // A post-frame callback only runs when a frame is produced; an idle reader
    // page would otherwise never advance the sliced pre-build. Callers waiting
    // for an async prerequisite pass requestFrame: false — that prerequisite
    // requests the next frame when it completes.
    if (requestFrame) WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pumpPreparedLayout() {
    if (!mounted || _nativeEpub || _joined) {
      _preparedLayoutJob = null;
      _layoutPrebuildQueue.clear();
      return;
    }
    final blocking =
        _loading ||
        !_progressReady ||
        _changingChapter ||
        _chapterTurnRequest != null ||
        !_routeCurrent;
    if (blocking) {
      // Something else is driving frames (loading, turn animation, another
      // route); do not request extra ones while waiting.
      _schedulePreparedLayoutPump(requestFrame: false);
      return;
    }
    // A page-turn animation still owns most of the frame budget, but the
    // pre-build may keep advancing in small steps instead of stopping.
    final turning = _pagedKey.currentState?.isTurning ?? false;
    final job = _preparedLayoutJob;
    if (job == null) {
      if (_layoutPrebuildQueue.isEmpty) return;
      if (!_prebuildStarting) {
        _prebuildStarting = true;
        final chapter = _layoutPrebuildQueue.removeAt(0);
        unawaited(
          _startLayoutPrebuild(chapter).whenComplete(() {
            _prebuildStarting = false;
            _schedulePreparedLayoutPump();
          }),
        );
      }
      // The start awaits text and replacement; no frames are needed meanwhile.
      return;
    }
    if (!_preparedJobStillValid(job)) {
      _preparedLayoutJob = null;
      _schedulePreparedLayoutPump();
      return;
    }
    final watch = Stopwatch()..start();
    final budgetMs = turning ? 2 : 5;
    final maxElements = turning ? 2 : 6;
    while (!job.builder.isDone && watch.elapsedMilliseconds < budgetMs) {
      job.builder.step(maxElements: maxElements);
    }
    if (job.builder.isDone) {
      if (!_preparedJobStillValid(job)) {
        _preparedLayoutJob = null;
        _schedulePreparedLayoutPump();
        return;
      }
      _preparedLayoutJob = null;
      _preparedLayouts[job.key] = _PreparedChapterLayout.fromJob(
        job,
        job.builder.result!.withVisualSpec(job.spec),
      );
      while (_preparedLayouts.length > 3) {
        _preparedLayouts.remove(_preparedLayouts.keys.first);
      }
      _schedulePreparedLayoutPump();
      return;
    }
    _schedulePreparedLayoutPump();
  }
}
