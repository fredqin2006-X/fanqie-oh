part of '../reader_page.dart';

extension _ReaderPageAutoRead on _ReaderPageState {
  void _trackAutoReadPanelRoute(TransitionRoute<dynamic> route) {
    if (!_autoReadPanelRoutes.add(route)) return;
    // A route becomes current before the sheet finishes its reverse animation.
    // Reject a second bottom sheet until its overlay entries are removed.
    unawaited(
      route.completed.then((_) {
        if (!mounted || _autoReadDisposed) return;
        _setState(() => _autoReadPanelRoutes.remove(route));
      }),
    );
  }

  void _toggleAutoTurn() {
    if (_autoRead.isActive) {
      _stopAutoTurn();
      return;
    }
    _closeSelectionBar(clearSelection: true);
    _clearLocationHighlight();
    _captureScrollProgress(updateTextOffset: true);
    _setControlsVisible(false);
    _resetAutoRead();
    _autoRead.secondsPerPage = _preferences.autoTurnSeconds;
    _autoRead.start(eink: einkModeNotifier.value);
    unawaited(_device.keepScreenOn(true));
  }

  void _stopAutoTurn() {
    if (!_autoRead.isActive) return;
    _captureScrollProgress(updateTextOffset: true);
    _autoReadResumeAfterGesture = false;
    _autoRead.stop();
    _resetAutoRead();
    unawaited(_device.keepScreenOn(_preferences.keepScreenOn));
    final sheet = _autoReadSheetRoute;
    if (sheet?.isCurrent == true) sheet!.navigator?.pop();
  }

  void _stopAutoReadAtBookEnd() {
    if (!_autoRead.isActive) return;
    _stopAutoTurn();
    _showMessage('没有下一页');
  }

  void _pauseAutoTurn() => _autoRead.pause();

  void _pauseAutoReadForGesture() {
    if (!_autoRead.isActive) return;
    _autoReadResumeAfterGesture = true;
    _autoRead.pause();
  }

  void _onAutoReadPointerEnd(PointerEvent event) {
    _autoReadPointers.remove(event.pointer);
    if (!_autoRead.isActive) return;
    _autoReadResumeAfterGesture = true;
    _scheduleAutoReadGestureResume();
  }

  void _scheduleAutoReadGestureResume() {
    if (!_autoReadResumeAfterGesture ||
        _autoReadGestureCheckScheduled ||
        _autoReadPointers.isNotEmpty) {
      return;
    }
    _autoReadGestureCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoReadGestureCheckScheduled = false;
      if (!mounted || _autoReadDisposed || !_autoReadResumeAfterGesture) return;
      if (!_autoRead.isActive || _error != null) {
        _autoReadResumeAfterGesture = false;
        return;
      }
      if (_autoReadPointers.isNotEmpty) return;
      final moving = _paged
          ? (_nativeEpub
                ? _epubGesture || (_epubPosition?.moving ?? true)
                : (_pagedKey.currentState?.isTurning ?? true))
          : _scrollController.hasClients &&
                _scrollController.position.isScrollingNotifier.value;
      if (_loading ||
          _changingChapter ||
          !_progressReady ||
          _autoReadManualTurns > 0 ||
          moving) {
        _scheduleAutoReadGestureResume();
        return;
      }
      _autoReadResumeAfterGesture = false;
      _resumeAutoReadAfterMenu();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _resumeAutoReadAfterMenu() {
    if (_routeCurrent &&
        _appActive &&
        !_controlsVisible &&
        !_readerPanelOpen &&
        !_ideasSheetOpen &&
        !_settingsPreviewActive) {
      _autoRead.resume();
    }
  }

  void _onAutoReadChanged() {
    if (!mounted || _autoReadDisposed) return;
    if (!_autoRead.isActive) {
      _autoReadResumeAfterGesture = false;
      _autoReadProgress.value = 0;
    }
    _setState(() {});
  }

  Future<void> _showAutoReadSheet() async {
    if (!_autoRead.isActive ||
        _autoReadSheetRoute != null ||
        _readerPanelOpen ||
        _ideasSheetOpen ||
        !_routeCurrent ||
        _autoReadPanelRoutes.isNotEmpty) {
      return;
    }
    _setControlsVisible(false);
    _autoRead.pause();
    try {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.transparent,
        elevation: 0,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: false,
        builder: (sheetContext) {
          _autoReadSheetRoute = ModalRoute.of(sheetContext);
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: ReaderAutoReadSheet(
                preset: _effectivePreset,
                secondsPerPage: _autoRead.secondsPerPage,
                pageMode: _preferences.autoReadPageMode,
                onStop: _stopAutoTurn,
                onSpeedChanged: _changeAutoReadSpeed,
                onSpeedChangeEnd: (seconds) =>
                    _changeAutoReadSpeed(seconds, save: true),
                onPageModeChanged: _changeAutoReadMode,
              ),
            ),
          );
        },
      );
    } finally {
      _autoReadSheetRoute = null;
      if (mounted) _resumeAutoReadAfterMenu();
    }
  }

  Future<void> _manageAutoReadFromSettings() async {
    for (final route in _autoReadPanelRoutes.toList()) {
      await route.completed;
    }
    if (!mounted) return;
    _releaseReaderPanelIfCurrent();
    if (_autoRead.isActive) {
      await _showAutoReadSheet();
    } else {
      _toggleAutoTurn();
    }
  }

  void _resetAutoRead() {
    ++_autoReadRevision;
    _autoReadProgress.value = 0;
    _autoReadNextLayout = null;
    _autoReadNextIndex = null;
    _autoReadNextRequest = null;
    _autoRead.reset();
  }

  void _changeAutoReadSpeed(int seconds, {bool save = false}) {
    final value = readerAutoReadSnapSeconds(seconds);
    _autoRead.secondsPerPage = value;
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(autoTurnSeconds: value);
    });
    if (save) unawaited(_savePreferences());
  }

  void _changeAutoReadMode(ReaderAutoReadPageMode mode) {
    if (mode == _preferences.autoReadPageMode) return;
    _captureScrollProgress(updateTextOffset: true);
    _resetAutoRead();
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(autoReadPageMode: mode);
    });
    unawaited(_savePreferences());
  }

  bool _canAutoReadAdvance() {
    if (!mounted ||
        !_routeCurrent ||
        !_appActive ||
        _controlsVisible ||
        _readerPanelOpen ||
        _selection != null ||
        _loading ||
        !_progressReady ||
        _changingChapter ||
        _error != null) {
      return false;
    }
    if (_nativeEpub) return !_epubGesture && !(_epubPosition?.moving ?? true);
    if (!_paged || _autoRead.eink) return true;
    final layout = _chapterLayout;
    if (layout == null || (_pagedKey.currentState?.isTurning ?? true)) {
      return false;
    }
    if (_pageIndex < layout.pages.length - 1 ||
        _index >= _chapters.length - 1) {
      return true;
    }
    if (_autoReadNextIndex == _index + 1 && _autoReadNextLayout != null) {
      return true;
    }
    _prepareAutoReadNextPage(layout.spec);
    return false;
  }

  double _autoReadViewportHeight() {
    if (_nativeEpub) {
      return _epubPosition?.viewportHeight ?? _epubViewport.height;
    }
    if (_paged) return _chapterLayout?.spec.viewport.height ?? 0;
    if (_scrollController.hasClients) {
      return _scrollController.position.viewportDimension;
    }
    return _chapterLayout?.spec.viewport.height ?? 0;
  }

  void _prepareAutoReadNextPage(ReaderLayoutSpec spec) {
    if (_autoReadNextRequest != null) return;
    final revision = _autoReadRevision;
    final next = _index + 1;
    _autoReadNextRequest = () async {
      try {
        final chapter = await _loadJoinedChapter(next, spec);
        if (!mounted || revision != _autoReadRevision) return;
        _setState(() {
          _autoReadNextIndex = next;
          _autoReadNextLayout = chapter.layout;
        });
      } catch (_) {
        if (mounted && revision == _autoReadRevision) {
          _stopAutoTurn();
          _showMessage('下一章暂时无法读取，自动阅读已停止');
        }
      } finally {
        if (revision == _autoReadRevision) _autoReadNextRequest = null;
      }
    }();
  }

  Future<bool> _advanceAutoRead(double pixels) async {
    if (!_canAutoReadAdvance()) return true;
    if (_nativeEpub && !_paged) {
      final position = _epubPosition;
      if (position == null) return true;
      if (position.scroll >= position.maxScroll - 1) {
        if (_index >= _chapters.length - 1) {
          _stopAutoReadAtBookEnd();
          return false;
        }
        return _autoReadDiscretePage();
      }
      await _epubController.command('scrollAdvance', {'delta': pixels});
      return true;
    }
    if (!_paged) {
      if (!_scrollController.hasClients) return true;
      final position = _scrollController.position;
      final atEnd = position.pixels >= position.maxScrollExtent - .01;
      if (atEnd) {
        if (_index >= _chapters.length - 1) {
          _stopAutoReadAtBookEnd();
          return false;
        }
        // Joined scrolling extends its existing window as offset approaches
        // the edge. Let that loader finish instead of opening a second route.
        if (_joined) {
          if (_joinedKey.currentState?.nextChapterLoadFailed == true) {
            _stopAutoTurn();
            _showMessage('下一章暂时无法读取，自动阅读已停止');
            return false;
          }
          return true;
        }
        return _autoReadDiscretePage();
      }
      _scrollController.jumpTo(
        (position.pixels + pixels).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      return true;
    }
    final height = _chapterLayout!.spec.viewport.height;
    if (height <= 0) return true;
    final progress = _autoReadProgress.value + pixels;
    if (progress >= height) {
      _autoReadProgress.value = height;
      final revision = _autoReadRevision;
      final advanced = await _autoReadDiscretePage();
      if (mounted && _autoRead.isActive && revision == _autoReadRevision) {
        _resetAutoRead();
      }
      return advanced;
    }
    _autoReadProgress.value = progress;
    return true;
  }

  Future<bool> _autoReadDiscretePage() async {
    if (!mounted) return false;
    final revision = _autoReadRevision;
    final previousIndex = _index;
    final previousPage = _pageIndex;
    final previousEpubScroll = _lastPosition;
    final previousOffset = _scrollController.hasClients
        ? _scrollController.offset
        : null;
    if (_nativeEpub &&
        _index >= _chapters.length - 1 &&
        (_paged
            ? _pageIndex >= (_readerPageCount ?? 1) - 1
            : _lastPosition >= _lastMaxScroll - 1)) {
      _stopAutoReadAtBookEnd();
      return false;
    }
    if (!_nativeEpub && _paged && _pagedKey.currentState?.isAtEndPage == true) {
      _stopAutoReadAtBookEnd();
      return false;
    }
    if (!_paged &&
        _index >= _chapters.length - 1 &&
        _scrollController.hasClients &&
        _scrollController.offset >=
            _scrollController.position.maxScrollExtent - .01) {
      _stopAutoReadAtBookEnd();
      return false;
    }
    _autoReadCommitting = true;
    try {
      await _turnPage(1, automatic: true);
    } finally {
      _autoReadCommitting = false;
    }
    final advanced =
        mounted &&
        _error == null &&
        (_index != previousIndex ||
            _pageIndex != previousPage ||
            (_nativeEpub && _lastPosition != previousEpubScroll) ||
            (_scrollController.hasClients &&
                _scrollController.offset != previousOffset));
    if (!advanced &&
        mounted &&
        revision == _autoReadRevision &&
        _error == null &&
        _autoRead.isRunning) {
      _stopAutoReadAtBookEnd();
    }
    return advanced;
  }
}
