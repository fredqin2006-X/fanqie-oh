part of '../reader_page.dart';

/// Session-local navigation. Unlike saved reading progress, this records only
/// deliberate jumps. Page turns and scrolling simply change the return point.
typedef _DesktopAnchor = ({
  String book,
  String chapter,
  int offset,
  double? distanceToNext,
});

extension _DesktopReaderHistory on _ReaderPageState {
  _DesktopAnchor? _desktopAnchor() {
    if (!isMediaDesktop ||
        !mounted ||
        !_progressReady ||
        _loading ||
        _error != null ||
        _chapters.isEmpty) {
      return null;
    }
    final joined = _joined ? _joinedKey.currentState?.position : null;
    final layout = joined?.chapter.layout ?? _chapterLayout;
    if (layout == null) return null;
    final chapter = joined == null ? _chapter : _chapters[joined.index];
    final scroll =
        joined?.scroll ??
        (!_nativeEpub && !_paged && _scrollController.hasClients
            ? _scrollController.offset
            : null);
    final display = scroll == null
        ? _textOffset
        : layout.textOffsetAtScroll(scroll);
    return (
      book: widget.bookId,
      chapter: chapter.itemId,
      offset: layout.sourceOffsetForDisplay(display),
      // A single chapter clamps every line in the final viewport to maxScroll.
      // Preserve where the next chapter actually begins on this screen.
      distanceToNext: joined != null && joined.scroll > layout.maxScroll
          ? _joinedKey.currentState!.chapterStart(joined.index + 1) -
                joined.start -
                joined.scroll
          : null,
    );
  }

  void _resetDesktopNavigation() {
    _desktopBack.clear();
    _desktopForward.clear();
    _desktopReturnTimer?.cancel();
    _desktopReturnTimer = null;
    _desktopCommentMemory.clear();
  }

  void _recordDesktopJump(_DesktopAnchor? origin) {
    if (origin == null ||
        !mounted ||
        origin.book != widget.bookId ||
        _loading ||
        _error != null ||
        _desktopRestoring) {
      return;
    }
    final current = _desktopAnchor();
    if (current == origin ||
        (current == null && origin.chapter == _chapter.itemId)) {
      return;
    }
    if (_desktopBack.isEmpty || _desktopBack.last != origin) {
      _desktopBack.add(origin);
      if (_desktopBack.length > 50) _desktopBack.removeAt(0);
    }
    if (_routeCurrent) _desktopFocusNode.requestFocus();
    _desktopForward.clear();
    _desktopReturnTimer?.cancel();
    _setState(() {
      _desktopReturnTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) _setState(() => _desktopReturnTimer = null);
      });
    });
  }

  bool _travelDesktopHistory({required bool forward}) {
    if (!isMediaDesktop ||
        !_routeCurrent ||
        _readerPanelOpen ||
        _findSheetOpen ||
        _progressPreviewActive ||
        _settingsPreviewActive ||
        _desktopRestoring ||
        _changingChapter ||
        _bookmarkNavigationTask != null) {
      return false;
    }
    final from = forward ? _desktopForward : _desktopBack;
    final to = forward ? _desktopBack : _desktopForward;
    final origin = _desktopAnchor();
    if (origin == null) return false;
    while (from.isNotEmpty) {
      final target = from.last;
      final index = _chapters.indexWhere((c) => c.itemId == target.chapter);
      if (target.book == widget.bookId && index >= 0 && origin != target) {
        unawaited(_restoreDesktopJump(origin, index, from, to));
        return true;
      }
      from.removeLast();
    }
    return false;
  }

  Future<void> _restoreDesktopJump(
    _DesktopAnchor origin,
    int index,
    List<_DesktopAnchor> from,
    List<_DesktopAnchor> to,
  ) async {
    final target = from.last;
    final generation = ++_readerNavigationGeneration;
    bool current() =>
        mounted &&
        widget.bookId == origin.book &&
        generation == _readerNavigationGeneration &&
        from.isNotEmpty &&
        from.last == target;
    _desktopRestoring = true;
    _desktopReturnTimer?.cancel();
    _desktopReturnTimer = null;
    _closeSearchSession();
    _takeOverListening();
    _desktopFocusNode.requestFocus();
    try {
      if (index != _index) {
        await _jumpToChapter(
          index,
          navigationGeneration: generation,
          isCurrent: current,
        );
        if (!current()) return;
        // A long chapter may need several layout slices before the
        // destination offset can be resolved against its new geometry.
        await _awaitChapterLayoutReady();
      }
      if (!current() || _chapter.itemId != target.chapter || _error != null) {
        return;
      }
      if (_nativeEpub && !await _awaitEpubReady(target.chapter)) return;
      final layout = _chapterLayout;
      if (!current() || layout == null || !_progressReady) return;
      final offset = layout.displayOffsetForSource(target.offset);
      double? joinedScroll;
      final joined = _joinedKey.currentState;
      final distance = target.distanceToNext;
      if (_joined &&
          joined != null &&
          distance != null &&
          joined.chapterAt(index) != null) {
        final height =
            joined.chapterStart(index + 1) - joined.chapterStart(index);
        joinedScroll = (height - distance).clamp(0.0, height);
        await joined.ensureScrollExtent(index, joinedScroll);
        if (!current() ||
            !identical(joined, _joinedKey.currentState) ||
            !identical(layout, _chapterLayout) ||
            _chapter.itemId != target.chapter) {
          return;
        }
      }
      await _landAtOffset(
        offset,
        end: offset,
        isCurrent: current,
        joinedScroll: joinedScroll,
      );
      if (!current() || _chapter.itemId != target.chapter) return;
      from.removeLast();
      to.add(origin);
    } catch (_) {
      if (current()) _showMessage('暂时无法返回阅读位置，请重试');
    } finally {
      _desktopRestoring = false;
    }
  }

  Widget _desktopReturnChip() {
    final target = _desktopBack.last;
    final index = _chapters.indexWhere((c) => c.itemId == target.chapter);
    if (index < 0) return const SizedBox.shrink();
    final title = _chapters[index].title.trim();
    final label = index == _index || title.isEmpty ? '返回原位置' : '返回$title';
    final colors = _desktopChromePalette();
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 18, bottom: 64),
        child: Material(
          color: colors.barBackground,
          shape: StadiumBorder(side: BorderSide(color: colors.border)),
          child: Tooltip(
            message: '$label (Alt + ←)',
            child: TextButton.icon(
              key: const ValueKey('desktop-reader-return'),
              style: TextButton.styleFrom(foregroundColor: colors.ink),
              onPressed: () => _travelDesktopHistory(forward: false),
              icon: const Icon(LucideIcons.arrow_left, size: 16),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
