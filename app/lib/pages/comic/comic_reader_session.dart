part of '../comic_reader_page.dart';

/// 漫画阅读器的会话逻辑：章节加载、位置记录、阅读时长与章节跳转。
extension _ComicReaderSession on _ComicReaderPageState {
  Future<void> _loadReadingModes() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final savedDefault = ComicReadingMode.parse(
        preferences.get(_ComicReaderPageState._defaultReadingModeKey),
      );
      if (savedDefault != null && savedDefault != ComicReadingMode.inherit) {
        _defaultMode = savedDefault;
      }
      _comicMode =
          ComicReadingMode.parse(preferences.get(_comicModeKey)) ??
          ComicReadingMode.inherit;
      if (ReaderDevice.supportsOrientation) {
        _menuSettings = ReaderMenuSettings.fromPreferences(preferences);
        if (mounted) _syncOrientation();
      }
    } catch (_) {
      // 偏好设置不可读时仍可使用条漫模式。
    }
  }

  /// 记住目录，让「最近阅读/书架」下次能跳过详情页直接进漫画。
  ///
  /// 写入失败不影响阅读：拿不到目录最多是下次仍走详情页。
  Future<void> _rememberCatalogue() async {
    try {
      final store = widget.cache ?? ChapterCacheStore.instance;
      await store.saveBook(
        CachedBook(
          id: widget.bookId,
          title: widget.title,
          cover: widget.cover,
          chapters: widget.chapters,
        ),
      );
    } catch (_) {
      // 缓存不可写时保持原有入口。
    }
  }

  Future<void> _loadChapter() async {
    if (widget.chapters.isEmpty) return;
    final generation = ++_loadGeneration;
    final chapter = _chapter;
    _saveTimer?.cancel();
    ++_restoreTicket;
    // 换章后由新的 PageController(initialPage) 决定翻页起点。
    _pageController?.dispose();
    _pageController = null;
    _imageRequest?.cancel();
    _nextImageRequest?.cancel();
    _nextImageRequest = null;
    _setState(() {
      _loading = true;
      _error = null;
      _progressReady = false;
      _restoring = true;
      _sessionActive = false;
      _images = const [];
      _ratios = const [];
      _spans.clear();
      _nextChapterError = null;
      _readyImages.clear();
      _layout = null;
      _previousLayout = null;
      _restoreAnchor = null;
      _visiblePage = 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    // Serialized history reads also wait for the departing reader's save.
    final history = _history.load(widget.bookId).catchError((Object _) => null);
    try {
      await _readingModesReady;
      if (!mounted || generation != _loadGeneration) return;
      final request = _imageRequest = BackendRequest();
      final images = await _requestChapterImages(chapter, request);
      if (!mounted || generation != _loadGeneration) return;
      final saved = await history;
      if (!mounted || generation != _loadGeneration) return;
      var position = 0.0;
      if (saved?['chapterId']?.toString() == chapter.itemId &&
          saved?['positionUnit'] == 'comic-page') {
        final value = saved?['position'];
        if (value is num && value.isFinite) {
          position = value.toDouble().clamp(0.0, images.length.toDouble());
        }
      }
      _setState(() {
        _images = List.unmodifiable(images);
        _ratios = images.map(_initialRatio).toList();
        _spans.add((chapter: _chapterIndex, start: 0, length: images.length));
        _visiblePage = position.floor().clamp(0, images.length - 1);
        _lastReadPage = _visiblePage;
        _restoreAnchor = _pagedMode ? null : position;
        _lastPosition = _pagedMode ? _visiblePage.toDouble() : position;
        ++_layoutRevision;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      _setState(() {
        _error = userFacingError(error);
        _loading = false;
      });
    }
  }

  Future<List<ComicImage>> _requestChapterImages(
    Chapter chapter,
    BackendRequest request,
  ) async {
    final item =
        widget.shelfItem ??
        MediaItem(
          id: widget.bookId,
          title: widget.title,
          cover: widget.cover,
          author: '',
          badge: '',
          ep: '',
          kind: 'manga',
        );
    if (widget.downloads != null) {
      try {
        final pages =
            await (widget.downloads?.store ?? ComicDownloads.instance.store)
                .chapter(item, chapter.itemId);
        if (pages.complete) return pages.images;
      } catch (_) {
        if (widget.offlineOnly) {
          throw const ApiException('离线缓存不可用或本章尚未下载');
        }
      }
    }
    if (widget.offlineOnly) {
      throw const ApiException('离线缓存不可用或本章尚未下载');
    }
    final api = ApiClient.instance;
    final images = await api.withCancellation(
      request,
      () =>
          widget.chapterLoader?.call(chapter) ??
          api.comicImages(chapter.itemId, bookId: widget.bookId),
    );
    if (images.isEmpty) throw const ApiException('本章暂无可阅读图片');
    return images;
  }

  _ComicChapterSpan _spanAt(int page) =>
      _spans.lastWhere((span) => span.start <= page);

  int _pageNumberAt(int page) => page - _spanAt(page).start + 1;

  bool get _hasFollowingChapter =>
      _spans.isNotEmpty && _spans.last.chapter + 1 < widget.chapters.length;

  Future<void> _joinNextChapter({bool retry = false}) async {
    if (!_hasFollowingChapter || _nextImageRequest != null) return;
    if (!retry && _nextChapterError != null) return;
    final index = _spans.last.chapter + 1;
    final generation = _loadGeneration;
    final request = BackendRequest();
    _setState(() {
      _nextImageRequest = request;
      _nextChapterError = null;
    });
    try {
      final images = await _requestChapterImages(
        widget.chapters[index],
        request,
      );
      if (!mounted || generation != _loadGeneration) return;
      _setState(() {
        _spans.add((
          chapter: index,
          start: _images.length,
          length: images.length,
        ));
        _images = List.unmodifiable([..._images, ...images]);
        _ratios.addAll(images.map(_initialRatio));
        _nextImageRequest = null;
        ++_layoutRevision;
      });
      if (_pagedMode) _scheduleRestore();
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      _setState(() {
        _nextImageRequest = null;
        _nextChapterError = userFacingError(error);
      });
    }
  }

  static double _initialRatio(ComicImage image) {
    final width = image.width;
    final height = image.height;
    return width != null && height != null && width > 0 && height > 0
        ? (width / height).clamp(0.01, 20.0)
        : 2 / 3;
  }

  double _logicalPosition() {
    if (_pagedMode) {
      final controller = _pageController;
      if (controller != null && controller.hasClients) {
        final page = controller.page;
        if (page != null && page.isFinite) {
          // 等待下一章的提示页不计入阅读进度。
          return page.roundToDouble().clamp(0.0, _images.length - 1.0);
        }
      }
      return _visiblePage.toDouble();
    }
    if (_layout == null || !_scroll.hasClients) return _lastPosition;
    final scroll = _scroll.position;
    if (scroll.hasContentDimensions &&
        scroll.maxScrollExtent > 0 &&
        scroll.pixels >= scroll.maxScrollExtent - 1 &&
        _readyImages.contains(_images.length - 1)) {
      return _images.length.toDouble();
    }
    return _layout!.positionAtOffset(scroll.pixels);
  }

  void _updateImageSize(int generation, int index, int width, int height) {
    if (!mounted || generation != _loadGeneration || index >= _images.length) {
      return;
    }
    final newlyReady = _readyImages.add(index);
    final ratio = (width / height).clamp(0.01, 20.0);
    if ((_ratios[index] - ratio).abs() > 0.0001) {
      _ratios[index] = ratio;
      // Image listeners report during post-frame callbacks. Invalidate only
      // the strip and fold all sizes received before its next layout together.
      final dirty = _builtLayoutRevision != _layoutRevision;
      if (!dirty) ++_layoutRevision;
      if (!_pagedMode) {
        if (!dirty) _stripRevision.value = _layoutRevision;
        return;
      }
    }
    if (newlyReady) _recordVisiblePosition();
  }

  void _imageFailed(int generation, int index) {
    if (!mounted || generation != _loadGeneration) return;
    _readyImages.remove(index);
    if (_visiblePage == index) {
      _settleReadTime();
      _sessionActive = false;
    }
  }

  ComicPageLayout _layoutFor(double width) {
    if (_layout != null &&
        _layoutWidth == width &&
        _builtLayoutRevision == _layoutRevision) {
      return _layout!;
    }
    _previousLayout = _restoreAnchor == null
        ? _previousLayout ?? _layout
        : null;
    final pageGap = _readingMode.pageGap;
    _layout = ComicPageLayout(
      Iterable<double>.generate(
        _ratios.length,
        (i) =>
            (width / _ratios[i]).clamp(96.0, width * 100) +
            (i < _ratios.length - 1 ? pageGap : 0),
      ),
    );
    _layoutWidth = width;
    _builtLayoutRevision = _layoutRevision;
    _scheduleRestore();
    return _layout!;
  }

  /// 在布局阶段保留当前页内位置，同时让拖动和惯性继续。
  double _takeLayoutCorrection() {
    final previous = _previousLayout;
    _previousLayout = null;
    if (previous == null || !_scroll.hasClients) return 0;
    final scroll = _scroll.position;
    if (!scroll.hasContentDimensions || !scroll.hasPixels) return 0;
    final oldMax = scroll.maxScrollExtent;
    final oldOffset = scroll.pixels.clamp(0.0, oldMax);
    final layout = _layout!;
    final newMax = math.max(0.0, layout.totalHeight - scroll.viewportDimension);
    final appended = previous.pageCount < layout.pageCount;
    final atEnd =
        !appended &&
        oldMax > 0 &&
        oldOffset >= oldMax - 1 &&
        _readyImages.contains(_images.length - 1);
    final position = previous.positionAtOffset(oldOffset);
    final page = position.floor();
    // 章节追加时，旧末页新增的页间留白从图片底部开始。
    final addedGap = appended && page == previous.pageCount - 1
        ? _readingMode.pageGap * (position - page)
        : 0.0;
    final newOffset = atEnd
        ? newMax
        : (layout.offsetForPosition(position) - addedGap).clamp(0.0, newMax);
    return newOffset - oldOffset;
  }

  /// 首帧后完成位置恢复。
  ///
  /// 条漫模式依赖滚动偏移，翻页模式由 [PageController.initialPage] 定位，
  /// 只需解除 [_restoring] 让同一套进度记录逻辑接管。
  void _scheduleRestore() {
    final generation = _loadGeneration;
    final ticket = ++_restoreTicket;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _loadGeneration ||
          ticket != _restoreTicket) {
        return;
      }
      if (_pagedMode) {
        final controller = _pageController;
        if (controller == null || !controller.hasClients) return;
        _restoring = false;
        _recordVisiblePosition();
        return;
      }
      if (!_scroll.hasClients || _layout == null) return;
      final anchor = _restoreAnchor;
      _restoreAnchor = null;
      if (anchor != null) {
        _scroll.jumpTo(
          _layout!
              .offsetForPosition(anchor)
              .clamp(0.0, _scroll.position.maxScrollExtent),
        );
      }
      _restoring = false;
      _recordVisiblePosition();
    });
  }

  void _recordVisiblePosition() {
    if (_restoring || _images.isEmpty) return;
    if (!_pagedMode && !_scroll.hasClients) return;
    final position = _logicalPosition();
    final page = position.floor().clamp(0, _images.length - 1);
    final chapter = _spanAt(page).chapter;
    if (_visiblePage != page || _chapterIndex != chapter) {
      _setState(() {
        _visiblePage = page;
        _chapterIndex = chapter;
      });
    }
    if (_hasFollowingChapter && _isNearEnd(page)) {
      unawaited(_joinNextChapter());
    }
    if (!_readyImages.contains(page)) {
      _settleReadTime();
      _sessionActive = false;
      return;
    }
    final changedChapter = _spanAt(_lastReadPage).chapter != chapter;
    _lastReadPage = page;
    _lastPosition = position;
    final firstDisplay = !_progressReady;
    _progressReady = true;
    _startReadTime();
    if (firstDisplay || changedChapter) {
      unawaited(_saveProgress(createHistory: true));
    }
  }

  bool _isNearEnd(int page) {
    final prefetchPage = math.max(_spans.last.start, _images.length - 2);
    if (page >= prefetchPage) return true;
    final layout = _layout;
    if (_pagedMode || layout == null || !_scroll.hasClients) return false;
    final scroll = _scroll.position;
    return scroll.hasContentDimensions &&
        layout.positionAtOffset(scroll.pixels + scroll.viewportDimension) >
            prefetchPage;
  }

  void _onScroll() {
    _saveTimer?.cancel();
    if (_restoring) return;
    _recordVisiblePosition();
    if (!_progressReady) return;
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      _settleReadTime();
      unawaited(_saveProgress());
    });
  }

  /// 翻页模式的位置回调：与滚动模式共用同一套记录/保存路径。
  void _onPageChanged(int page) {
    if (page >= _images.length) {
      unawaited(_joinNextChapter());
      return;
    }
    if (_restoring) return;
    _recordVisiblePosition();
    if (!_progressReady) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      _settleReadTime();
      unawaited(_saveProgress());
    });
  }

  /// 切换模式时保留当前页，切换两种条漫时也保留页内进度。
  void _changeReadingMode(ComicReadingMode mode, {required bool asDefault}) {
    final oldMode = _readingMode;
    final position = _restoreAnchor ?? _logicalPosition();
    PageController? staleController;
    _setState(() {
      if (asDefault) {
        _defaultMode = mode;
      } else {
        _comicMode = mode;
      }
      if (oldMode == _readingMode || _images.isEmpty) return;
      staleController = _pageController;
      _pageController = null;
      _visiblePage = position.floor().clamp(0, _images.length - 1);
      _restoreAnchor = _pagedMode ? null : position;
      _restoring = true;
      ++_layoutRevision;
    });
    staleController?.dispose();
    unawaited(
      _saveReadingMode(
        asDefault
            ? _ComicReaderPageState._defaultReadingModeKey
            : _comicModeKey,
        mode,
      ),
    );
  }

  Future<void> _saveReadingMode(String key, ComicReadingMode mode) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (await preferences.setString(key, mode.name)) return;
    } catch (_) {
      // 仍可在本次阅读中使用所选模式。
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('阅读模式保存失败')));
    }
  }

  void _startReadTime() {
    if (_appActive &&
        _progressReady &&
        !_sessionActive &&
        _readyImages.contains(_visiblePage)) {
      _readStart = DateTime.now();
      _sessionActive = true;
    }
  }

  void _settleReadTime() {
    if (!_sessionActive) return;
    final now = DateTime.now();
    final seconds = now.difference(_readStart).inMilliseconds / 1000;
    _readStart = now;
    if (seconds >= 1) {
      unawaited(
        _readerStore
            .accumulateReadTime(widget.bookId, 'manga', seconds)
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> _saveProgress({bool createHistory = false}) async {
    if (!_progressReady || _images.isEmpty) return;
    // Only a successfully displayed image advances the durable position.
    // _logicalPosition falls back to _lastPosition when no controller is
    // attached, and _lastPosition itself only moves on displayed pages.
    if (!_restoring) {
      final position = _logicalPosition();
      final page = position.floor().clamp(0, _images.length - 1);
      if (_readyImages.contains(page)) {
        _lastReadPage = page;
        _lastPosition = position;
      }
    }
    // 末页读完时累计位置可能恰等于新追加章节的起点，仍按实际读过的页存档。
    final span = _spanAt(_lastReadPage);
    final chapterPosition = (_lastPosition - span.start).clamp(
      0.0,
      span.length.toDouble(),
    );
    final isLastChapter = span.chapter >= widget.chapters.length - 1;
    final pagedLastPage =
        _pagedMode && isLastChapter && _lastReadPage >= _images.length - 1;
    final completed =
        pagedLastPage ||
        (isLastChapter &&
            span.length > 0 &&
            chapterPosition / span.length >= 0.95);
    await _history.save({
      'id': widget.bookId,
      'bookId': widget.bookId,
      'kind': 'manga',
      'title': widget.title,
      'cover': widget.cover,
      'chapterId': widget.chapters[span.chapter].itemId,
      'episode': span.chapter,
      'chapterCount': widget.chapters.length,
      'position': chapterPosition,
      'maxScroll': span.length.toDouble(),
      'positionUnit': 'comic-page',
      'progress': pagedLastPage
          ? 1.0
          : ((span.chapter + chapterPosition / span.length) /
                    widget.chapters.length)
                .clamp(0.0, 1.0),
      if (completed) 'completed': true,
      'time': DateTime.now().millisecondsSinceEpoch,
    }, createHistory: createHistory);
  }

  void _changeChapter(int index) {
    if (index < 0 ||
        index >= widget.chapters.length ||
        index == _chapterIndex) {
      return;
    }
    _saveTimer?.cancel();
    _settleReadTime();
    unawaited(
      _saveProgress(),
    ); // Snapshot is captured before changing chapters.
    _setState(() => _chapterIndex = index);
    unawaited(_loadChapter());
  }

  void _reloadChapter() {
    _settleReadTime();
    unawaited(_saveProgress());
    unawaited(_loadChapter());
  }

  Future<void> _showDirectory() async {
    final selected = await showComicDirectorySheet(
      context: context,
      chapters: widget.chapters,
      currentIndex: _chapterIndex,
    );
    if (mounted && selected != null) _changeChapter(selected);
  }

  Future<void> _showImage(int index) {
    final image = _images[index];
    final pageNumber = _pageNumberAt(index);
    final ratio = _ratios[index];
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ComicImageViewer(
          image: image,
          pageNumber: pageNumber,
          providerFactory: widget.imageProviderFactory,
          aspectRatio: ratio,
        ),
      ),
    );
  }

  PageController _ensurePageController() {
    if (_pageController case final controller?) return controller;
    _scheduleRestore();
    return _pageController = PageController(
      initialPage: _visiblePage,
      keepPage: false,
    );
  }
}
