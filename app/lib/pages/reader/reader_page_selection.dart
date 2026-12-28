part of '../reader_page.dart';

enum _MouseTextAction { copy, underline, remove, note, search }

/// Paragraph selection, the action bar and underlines.
extension _ReaderPageSelection on _ReaderPageState {
  bool _handleMouseSelectionKey(KeyEvent event) {
    final selection = _selection;
    if (!_mouseSelection || selection == null || !selection.isValid) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _closeSelectionBar(clearSelection: true);
      return true;
    }
    final copy = isMacOSDesktop
        ? const SingleActivator(LogicalKeyboardKey.keyC, meta: true)
        : const SingleActivator(LogicalKeyboardKey.keyC, control: true);
    if (!copy.accepts(event, HardwareKeyboard.instance)) return false;
    unawaited(_copyMouseSelection());
    return true;
  }

  Future<void> _copyMouseSelection() async {
    try {
      await _applySelectionAction(ReaderParagraphAction.copy);
    } on Exception {
      if (mounted) _showMessage('复制失败，请重试');
    }
  }

  void _selectWithMouse(ReaderTextSelection next) {
    if (_autoRead.isActive || _loading || !_routeCurrent || !_progressReady) {
      return;
    }
    if (!next.isValid || _selectionPaintsNothing(next)) {
      if (_mouseSelection) _closeSelectionBar(clearSelection: true);
      return;
    }
    if (!_desktopFocusNode.hasPrimaryFocus) _desktopFocusNode.requestFocus();
    final selection = next.copyWith(
      isWholeParagraph: _isWholeParagraphSelection(next),
    );
    if (_mouseSelection && _selection == selection) return;
    _clearLocationHighlight();
    _setState(() {
      _selectionBarOpen = false;
      _mouseSelection = true;
      _mouseSelectionScroll = _joined && _scrollController.hasClients
          ? _scrollController.offset
          : null;
      _selection = selection;
    });
  }

  // Right-click inside a selection keeps it intact. On a saved underline,
  // prefer the stored range over a single word so the note is editable.
  ReaderTextSelection _mouseTarget(int hit, ReaderTextSelection word) {
    final current = _selection;
    if (current != null && current.start <= hit && hit < current.end) {
      return current;
    }
    for (final mark in _displayRangeUnderlines) {
      if (mark.payload == null && mark.start <= hit && hit < mark.end) {
        return ReaderTextSelection(start: mark.start, end: mark.end);
      }
    }
    final block = _chapterLayout?.blockAtOffset(hit);
    if (block != null && _underlines.contains(block.textId)) {
      return ReaderTextSelection(start: block.start, end: block.end);
    }
    return word;
  }

  Future<void> _showMouseSelectionMenu(
    int hit,
    ReaderTextSelection word,
    Offset global,
  ) async {
    final layout = _chapterLayout;
    if (layout == null ||
        _loading ||
        _autoRead.isActive ||
        !_routeCurrent ||
        !_progressReady) {
      return;
    }
    _selectWithMouse(_mouseTarget(hit, word));
    final selection = _selection;
    if (selection == null ||
        layout.textInRange(selection.start, selection.end).trim().isEmpty) {
      return;
    }
    final underlined = _selectionUnderlined;
    final colors = _desktopChromePalette();
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final point = overlay.globalToLocal(global);
    final generation = _loadGeneration;
    final replacement = _replacementGeneration;
    PopupMenuItem<_MouseTextAction> item(
      _MouseTextAction value,
      String label,
      IconData icon,
    ) => PopupMenuItem(
      key: ValueKey('reader-mouse-${value.name}'),
      value: value,
      height: 38,
      child: Row(
        children: [
          Icon(icon, size: 17, color: colors.muted),
          const SizedBox(width: 12),
          Text(label, style: TextStyle(color: colors.ink)),
          if (value == _MouseTextAction.copy) ...[
            const Spacer(),
            Text(
              isMacOSDesktop ? '⌘C' : 'Ctrl+C',
              style: TextStyle(fontSize: 12, color: colors.muted),
            ),
          ],
        ],
      ),
    );
    final _MouseTextAction? action;
    _readerPanelOpen = true;
    try {
      action = await showMenu<_MouseTextAction>(
        context: context,
        color: colors.barBackground,
        position: RelativeRect.fromRect(
          point & Size.zero,
          Offset.zero & overlay.size,
        ),
        items: [
          item(_MouseTextAction.copy, '复制', LucideIcons.copy),
          if (underlined)
            item(_MouseTextAction.remove, '删除划线', LucideIcons.eraser)
          else
            item(_MouseTextAction.underline, '划线', LucideIcons.underline),
          item(
            _MouseTextAction.note,
            underlined ? '编辑笔记' : '添加笔记',
            LucideIcons.notebook_pen,
          ),
          item(_MouseTextAction.search, '全书搜索', LucideIcons.search),
        ],
      );
    } finally {
      _releaseReaderPanelIfCurrent();
    }
    if (action == null ||
        !mounted ||
        !identical(selection, _selection) ||
        generation != _loadGeneration ||
        replacement != _replacementGeneration) {
      return;
    }
    switch (action) {
      case _MouseTextAction.copy:
        await _copyMouseSelection();
        return;
      case _MouseTextAction.search:
        await _applySelectionAction(ReaderParagraphAction.search);
      case _MouseTextAction.underline:
        await _toggleSelectionUnderline(
          add: true,
          draft: const ReaderUnderlineDraft(color: null, note: ''),
        );
      case _MouseTextAction.remove:
        await _toggleSelectionUnderline(add: false);
      case _MouseTextAction.note:
        await _editMouseNote(selection, underlined);
    }
    if (mounted && identical(_selection, selection)) {
      _closeSelectionBar(clearSelection: true);
    }
  }

  Future<void> _editMouseNote(
    ReaderTextSelection selection,
    bool underlined,
  ) async {
    final store = widget.underlineStore ?? ReaderUnderlineStore.instance;
    final generation = _loadGeneration;
    final revision = _replacementGeneration;
    bool current() =>
        mounted &&
        identical(_selection, selection) &&
        generation == _loadGeneration &&
        revision == _replacementGeneration;
    try {
      final range = _rangeUnderlines
          .where((m) => _markMatchesSelection(m, selection))
          .firstOrNull;
      ReaderUnderline? paragraph;
      if (underlined && range == null) {
        final id = _chapterLayout?.blockAtOffset(selection.start)?.textId;
        final entries = await store.load(widget.bookId, _chapter.itemId);
        if (!current()) return;
        paragraph = entries.values.where((m) => m.id == id).firstOrNull;
        if (paragraph == null) {
          _showMessage('原划线已变化，请重新选择');
          return;
        }
      }
      if (!mounted) return;
      final ReaderUnderlineDraft? draft;
      _readerPanelOpen = true;
      try {
        draft = await showReaderUnderlineEditor(
          context,
          color: range?.color ?? paragraph?.color,
          note: range?.note ?? paragraph?.note ?? '',
          focusNote: true,
        );
      } finally {
        _releaseReaderPanelIfCurrent();
      }
      if (draft == null || !current()) return;
      final existing = range ?? paragraph;
      if (existing == null) {
        await _toggleSelectionUnderline(add: true, draft: draft);
      } else {
        await saveReaderUnderlineEdit(store, existing, draft);
        if (!current()) return;
        await _loadUnderlines();
        if (current()) _showMessage('笔记已保存');
      }
    } catch (_) {
      if (current()) _showMessage('笔记保存失败，请重试');
    }
  }

  List<ReaderRangeUnderline> get _displayRangeUnderlines {
    final layout = _chapterLayout;
    if (layout == null) return _rangeUnderlines;
    final marks = <ReaderRangeUnderline>[
      for (final mark in _rangeUnderlines)
        if (layout.displayOffsetForSource(
              mark.end,
              bias: TextBoundaryBias.end,
            ) >
            layout.displayOffsetForSource(mark.start))
          ReaderRangeUnderline(
            bookId: mark.bookId,
            chapterId: mark.chapterId,
            start: layout.displayOffsetForSource(mark.start),
            end: layout.displayOffsetForSource(
              mark.end,
              bias: TextBoundaryBias.end,
            ),
            text: mark.text,
            createdAt: mark.createdAt,
            color: mark.color,
            note: mark.note,
            dashed: mark.dashed,
          ),
    ];
    // AI changes are display-only marks, not user underlines. They live in
    // final display coordinates and never enter the underline store.
    final markStyle = AiReadingController.instance.settings
        .resolve(widget.bookId)
        .markStyle;
    final composition = _currentAiView?.composition;
    final spans = composition?.displaySpans.isNotEmpty == true
        ? composition!.displaySpans
        : composition?.applied?.spans ?? const <AiEditSpan>[];
    // AI spans are body-relative; ReaderChapterLayout prepends the chapter
    // title, so shift them to the layout's display coordinates.
    final bodyStart = layout.blocks.length > 1 ? layout.blocks[1].start : 0;
    if (!_aiTemporaryOriginal && markStyle != 'off' && spans.isNotEmpty) {
      for (final span in spans) {
        final range = _minimalChangeRange(
          span,
          layout.textLength - bodyStart,
          bodyStart,
        );
        if (range == null) continue;
        marks.add(
          ReaderRangeUnderline(
            bookId: widget.bookId,
            chapterId: _chapter.itemId,
            start: range.start,
            end: range.end,
            text: span.replacement,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            dashed: markStyle == 'dotted',
            deletion: range.deletion,
            payload: span,
          ),
        );
      }
    }
    return marks;
  }

  Future<void> _onParagraphLongPress(
    ReaderContentBlock block,
    Offset position,
  ) async {
    if (block.isTitle || block.isImage || block.textId == null) return;
    _mouseSelection = false;
    _clearLocationHighlight();
    _longPressDragging = false;
    // Suppress only text selection for the whole session, including pauses.
    // Keep the paragraph's existing ideas route available without a selection.
    if (_autoRead.isActive) {
      final paraIndex = block.paraIndex;
      if (paraIndex == null || !_paragraphHasIdeas(paraIndex)) return;
      _pauseAutoTurn();
      await _showIdeas(focusParaIndex: paraIndex, anchor: position);
      return;
    }
    // 选中文字,暂停自动翻页 — the official selection helper does the same
    // (selection/h.java#a).
    _pauseAutoTurn();
    // A second long press replaces the selection; the old bar pops without
    // cancelling — the new selection takes over.
    _closeSelectionBar(clearSelection: false);
    if (!mounted) return;
    // 官方 ke5.a.a 的 SelectTextByRange 分支: long-pressing text that already
    // carries a range underline restores that exact range instead of the
    // whole paragraph.
    ReaderRangeUnderline? hit;
    final pressed = _marksScope?.geometry.chapterOffsetAt(position);
    if (pressed != null) {
      for (final underline in _displayRangeUnderlines) {
        if (underline.start <= pressed && pressed < underline.end) {
          hit = underline;
          break;
        }
      }
    }
    final selection = ReaderTextSelection(
      start: hit?.start ?? block.start,
      end: hit?.end ?? block.end,
    );
    _setState(() {
      _selection = selection.copyWith(
        isWholeParagraph: _isWholeParagraphSelection(selection),
      );
    });
    _updateHandlePositions();
    _openSelectionBar(anchor: position);
  }

  /// 官方的不抬手拖动 (TTMarkingHelper 的 MOVE 分支): 长按选中后手指继续
  /// 移动,选区跟着手指逐字符重算,第一帧起收条;拖哪个点按手指落在选区的
  /// 上半还是下半推断 (D() 的中点规则),不必精确抓到控点。
  void _onParagraphLongPressMoveUpdate(Offset global) {
    final selection = _selection;
    if (selection == null || !selection.isValid) return;
    if (!_longPressDragging) {
      _longPressDragging = true;
      _closeSelectionBar(clearSelection: false);
    }
    _onHandleDrag(_dragIsStartBound(global), global);
  }

  void _onParagraphLongPressEnd(Offset global) {
    if (!_longPressDragging) return;
    _longPressDragging = false;
    _onHandleDragEnd(false, global);
  }

  /// 官方 D(): finger above the selection's vertical midpoint drags the start
  /// bound, below it the end bound.
  bool _dragIsStartBound(Offset global) {
    final start = _selectionBoundGlobal(isStart: true);
    final end = _selectionBoundGlobal(isStart: false);
    if (start == null || end == null) return true;
    final columnWidth = _chapterLayout?.spec.width ?? 0;
    if (columnWidth > 0 && (end.dx - start.dx).abs() > columnWidth) {
      return global.dx < (start.dx + end.dx) / 2;
    }
    return global.dy < (start.dy + end.dy) / 2;
  }

  /// Global position of one bound's anchor — the start bound's line top or
  /// the end bound's line bottom — or null when its block is not mounted.
  Offset? _selectionBoundGlobal({required bool isStart}) {
    final selection = _selection;
    final layout = _chapterLayout;
    final scope = _marksScope;
    if (selection == null || layout == null || scope == null) return null;
    final textOffset = isStart ? selection.start : selection.end - 1;
    final block = layout.blockForAnchor(textOffset, isStart: isStart);
    if (block == null) return null;
    final localOffset = _boundOffsetInBlock(
      textOffset,
      block,
      isStart: isStart,
    );
    final line = lineForOffset(block, localOffset);
    final entry = scope.geometry.entryFor(
      block.index,
      blockY: (line.top + line.bottom) / 2,
    );
    if (entry == null) return null;
    final anchor = selectionAnchor(
      block: block,
      painter: entry.painter,
      textOffset: localOffset,
      isStart: isStart,
      columnWidth: layout.spec.width,
      spec: layout.spec,
    );
    return entry.box.localToGlobal(anchor);
  }

  /// Opens the action bar for the current selection. The bar lives in the
  /// page's own overlay Stack — non-modal, like the official PopupWindow — so
  /// the drag handles stay touchable while it is up, and a tap outside it
  /// reaches the page surface, which cancels the selection.
  ///
  /// 官方条子锚在整个选区上,绝不遮选区([yd5.j] 的条子几何): y 取选区
  /// 末端行的行底再让开末端圆点,x 跟手指;选区顶端作为翻转参考传下去。
  void _openSelectionBar({required Offset anchor}) {
    final selection = _selection;
    if (selection == null || !selection.isValid) return;
    _setState(() {
      _selectionBarAnchor = anchor;
      _selectionBarOpen = true;
    });
  }

  /// Hides the action bar; [clearSelection] also cancels the selection
  /// (outside tap, scroll, page turn — anything but a handle drag).
  void _closeSelectionBar({required bool clearSelection}) {
    if (clearSelection) _clearSelection();
    if (!_selectionBarOpen) return;
    _setState(() => _selectionBarOpen = false);
  }

  /// The action bar overlay, or null while no selection is active. Geometry
  /// re-resolves per build so the bar always clears the system bars and the
  /// reader's own bottom toolbar.
  ///
  // Note: 选区条坐标系、段落时间轴映射与批量审查回退的来龙去脉 —
  // 见 .agents/notes/implemented/bug-fix/2026-09-19-cross-review-batch-fixes.md
  /// [windowPadding] is the *window's* safe area, captured above the reader's
  /// own SafeArea: the anchor is a window coordinate while the bar is
  /// positioned inside the overlay Stack below that SafeArea (and below the
  /// reading-info row), so the anchor is converted into overlay-local space
  /// and the flip/clamp maths run against the overlay's own size. Using the
  /// window geometry directly shifted the bar one status-bar height down on
  /// every device whose top inset is non-zero.
  Widget? _selectionBar(
    ReaderThemePreset preset,
    EdgeInsets windowPadding,
    Size view,
  ) {
    final selection = _selection;
    if (!_selectionBarOpen || selection == null || !selection.isValid) {
      return null;
    }
    final underlined = _selectionUnderlined;
    final availableActions = _availableSelectionActions(selection);
    final floatingColors = ReaderFloatingColors.resolve(
      context: context,
      settings: _menuSettings,
      style: _preferences.style,
      preset: preset,
    );
    // 段评 entry: whole-paragraph long presses only, and only when the pressed
    // paragraph actually carries comments. Naming the block from the selection
    // start is what the other whole-paragraph actions already do.
    final pressedPara = selection.isWholeParagraph
        ? _chapterLayout?.blockAtOffset(selection.start)?.paraIndex
        : null;
    final showIdeas = pressedPara != null && _paragraphHasIdeas(pressedPara);
    var anchor = _selectionBarAnchor;
    Offset? topAnchor;
    var avoidBottom = _controlsVisible
        ? _ReaderPageState._bottomBarHeight
        : 0.0;
    final overlayBox =
        _selectionOverlayKey.currentContext?.findRenderObject() as RenderBox?;
    if (overlayBox != null && overlayBox.attached && overlayBox.hasSize) {
      anchor = overlayBox.globalToLocal(_selectionBarAnchor);
      Offset? visibleBound(bool isStart) {
        final global = _selectionBoundGlobal(isStart: isStart);
        if (global == null) return null;
        final local = overlayBox.globalToLocal(global);
        // Paged mode can keep an adjacent column mounted outside the viewport.
        return local.dx >= 0 &&
                local.dx <= view.width &&
                local.dy >= 0 &&
                local.dy <= view.height
            ? local
            : null;
      }

      topAnchor = visibleBound(true);
      final bottomAnchor = visibleBound(false);
      if (bottomAnchor != null) {
        anchor = Offset(
          anchor.dx,
          bottomAnchor.dy + _ReaderPageState._barSelectionClearance,
        );
      }
      // The system insets are already consumed by the outer SafeArea, so the
      // overlay only needs a margin of its own; the reader's bottom toolbar
      // height includes the bottom inset, so subtract what SafeArea padded.
      avoidBottom = (avoidBottom - windowPadding.bottom).clamp(
        0.0,
        double.infinity,
      );
      final controls = _bottomControlsKey.currentContext?.findRenderObject();
      if (_controlsVisible &&
          controls is RenderBox &&
          controls.attached &&
          controls.hasSize) {
        final top = overlayBox
            .globalToLocal(controls.localToGlobal(Offset.zero))
            .dy;
        avoidBottom = (view.height - top).clamp(0.0, view.height);
      }
    }
    // The classic bar has its own item metrics and an arrow that takes layout
    // space; the anchor maths must use the same numbers the bar renders with.
    // Read live so an open selection follows a style switch.
    final (position, below) = ReaderParagraphMenu.resolvePosition(
      anchor: anchor,
      topAnchor: topAnchor,
      paragraphScoped: selection.isWholeParagraph,
      view: view,
      safeArea: EdgeInsets.zero,
      underlined: underlined,
      showListening: _supportsReaderListening,
      showBookmark: true,
      showAi: _currentAiView?.aiEnabled == true,
      showIdeas: showIdeas,
      avoidBottom: avoidBottom,
      classic: AppUiScope.isClassic(context),
      menuSettings: _menuSettings,
      availableActions: availableActions,
    );
    return Positioned(
      key: const ValueKey('reader-selection-bar'),
      left: position.dx,
      top: position.dy,
      child: ReaderParagraphMenu(
        underlined: underlined,
        paragraphScoped: selection.isWholeParagraph,
        showListening: _supportsReaderListening,
        showBookmark: true,
        maxWidth: (view.width - 20).clamp(0.0, double.infinity),
        showAi: _currentAiView?.aiEnabled == true,
        showIdeas: showIdeas,
        menuSettings: _menuSettings,
        availableActions: availableActions,
        floatingBackground: floatingColors.background,
        floatingForeground: floatingColors.foreground,
        isDark: preset.isDark,
        belowAnchor: below,
        onAction: (action) {
          unawaited(() async {
            try {
              await _applySelectionAction(action);
            } on Exception {
              if (action != ReaderParagraphAction.copy) rethrow;
              if (mounted && identical(_selection, selection)) {
                _showMessage('复制失败，请重试');
              }
              return;
            }
            // Every action consumes the selection, like the official bar.
            if (mounted && identical(_selection, selection)) {
              _closeSelectionBar(clearSelection: true);
            }
          }());
        },
      ),
    );
  }

  void _clearSelection() {
    _mouseSelection = false;
    if (_nativeEpub) unawaited(_epubController.clearSelection());
    _longPressDragging = false;
    if (_selection == null) return;
    _setState(() => _selection = null);
  }

  bool _markMatchesSelection(
    ReaderRangeUnderline mark,
    ReaderTextSelection selection,
  ) {
    final layout = _chapterLayout;
    return layout != null &&
        layout.displayOffsetForSource(mark.start) == selection.start &&
        layout.displayOffsetForSource(mark.end, bias: TextBoundaryBias.end) ==
            selection.end;
  }

  bool get _selectionUnderlined {
    final selection = _selection;
    if (selection == null) return false;
    if (selection.isWholeParagraph) {
      final textId = _chapterLayout?.blockAtOffset(selection.start)?.textId;
      if (textId != null && _underlines.contains(textId)) return true;
    }
    // A range record spanning exactly this selection outranks the paragraph
    // identity: a whole-paragraph drag can produce one, and only the range
    // store can ever remove it again.
    return _rangeUnderlines.any(
      (underline) => _markMatchesSelection(underline, selection),
    );
  }

  Set<ReaderParagraphAction> _availableSelectionActions(
    ReaderTextSelection selection,
  ) {
    final layout = _chapterLayout;
    if (layout == null) return const {};
    final text = layout.textInRange(selection.start, selection.end);
    if (text.trim().isEmpty) return const {};
    return {
      if (ReaderStyleStore.instance
              .book(widget.bookId)
              .flag('useReplaceRule', true) &&
          _selectionReplacementSource(selection, layout) != null)
        ReaderParagraphAction.replace,
      if (_chapters.isNotEmpty) ReaderParagraphAction.search,
      if (_currentAiView != null) ReaderParagraphAction.aiPurify,
      ReaderParagraphAction.sceneIllustration,
      ReaderParagraphAction.characterCard,
      if (resolveAppLink(text) != null) ReaderParagraphAction.browser,
      if (SharePlusLite.handler != null) ReaderParagraphAction.share,
      ReaderParagraphAction.edit,
    };
  }

  String? _selectionReplacementSource(
    ReaderTextSelection selection,
    ReaderChapterLayout layout,
  ) {
    final first = layout.blockAtOffset(selection.start);
    final last = layout.blockAtOffset(selection.end - 1);
    if (first == null ||
        first.isTitle ||
        first.isImage ||
        !identical(first, last)) {
      return null;
    }
    final source = layout.sourceTextInRange(
      layout.sourceOffsetForDisplay(selection.start),
      layout.sourceOffsetForDisplay(selection.end, bias: TextBoundaryBias.end),
    );
    // AI and display rewrites can change the text seen by custom rules.
    // Keep quick replacement on unchanged ranges; the settings entry remains.
    return source.trim().isEmpty ||
            source.length > 2048 ||
            source != layout.textInRange(selection.start, selection.end)
        ? null
        : source;
  }

  Future<void> _applySelectionAction(ReaderParagraphAction action) async {
    final selection = _selection;
    final layout = _chapterLayout;
    if (selection == null || layout == null || !selection.isValid) return;
    final selectedText = layout.textInRange(selection.start, selection.end);
    final selectedBlock = layout.blockAtOffset(selection.start);
    final paragraphIndex = layout.blocks
        .where((item) => !item.isTitle && !item.isImage)
        .toList()
        .indexWhere((item) => identical(item, selectedBlock));
    switch (action) {
      case ReaderParagraphAction.copy:
        await Clipboard.setData(ClipboardData(text: selectedText));
        if (mounted) _showMessage('已复制');
      case ReaderParagraphAction.listen:
        final block = layout.blockAtOffset(selection.start);
        final textId = block?.textId;
        if (block == null || textId == null) return;
        await _openListening(fromMs: block.startMs, textId: textId);
      case ReaderParagraphAction.ideas:
        final paraIndex = layout.blockAtOffset(selection.start)?.paraIndex;
        if (paraIndex == null) return;
        // Hand over the finger position: the panel uses it to keep the pressed
        // paragraph visible above the list, which is what the official
        // `ParaCommentDialogConfig.above_comment_px` buys.
        await _showIdeas(
          focusParaIndex: paraIndex,
          anchor: _selectionBarAnchor,
        );
      case ReaderParagraphAction.bookmark:
        try {
          final bookmark = await _addBookmark(selection: selection);
          if (mounted) _showMessage(bookmark == null ? '阅读位置尚未就绪' : '已保存书签');
        } catch (_) {
          if (mounted) _showMessage('书签保存失败，请重试');
        }
      case ReaderParagraphAction.underline:
      case ReaderParagraphAction.removeUnderline:
        await _toggleSelectionUnderline(
          add: action == ReaderParagraphAction.underline,
        );
      case ReaderParagraphAction.missedChange:
        await _markMissedSelection();
      case ReaderParagraphAction.replace:
        await _replaceSelectionText(selection, layout);
      case ReaderParagraphAction.search:
        await _showFullSearch(initialQuery: selectedText.trim());
      case ReaderParagraphAction.aiPurify:
      case ReaderParagraphAction.sceneIllustration:
      case ReaderParagraphAction.characterCard:
        await _showReaderAiFeatures(
          selectedText: selectedText,
          paragraphIndex: math.max(0, paragraphIndex),
          initialFeature: switch (action) {
            ReaderParagraphAction.sceneIllustration => ReaderAiFeature.scene,
            ReaderParagraphAction.characterCard => ReaderAiFeature.characters,
            _ => ReaderAiFeature.purify,
          },
        );
      case ReaderParagraphAction.browser:
        await openAppLink(context, selectedText);
      case ReaderParagraphAction.share:
        final outcome = await SharePlusLite.share(
          title: widget.title,
          text: selectedText,
        );
        if (mounted && outcome == ShareLaunchOutcome.unavailable) {
          _showMessage('暂时无法打开系统分享面板');
        }
      case ReaderParagraphAction.edit:
        await _editReaderContent();
    }
  }

  Future<void> _replaceSelectionText(
    ReaderTextSelection selection,
    ReaderChapterLayout layout,
  ) async {
    final source = _selectionReplacementSource(selection, layout);
    if (source == null) {
      _showMessage('快捷替换仅支持单段内不超过 2048 个字符的未改写原文');
      return;
    }
    await _replacementStore.load();
    if (!mounted) return;
    _readerPanelOpen = true;
    final replacement = TextEditingController();
    var scopeCurrentBookOnly = false;
    var saving = false;
    String? error;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('替换选中文字'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('原文匹配内容'),
                    const SizedBox(height: 8),
                    SelectableText(source),
                    const SizedBox(height: 16),
                    TextField(
                      controller: replacement,
                      enabled: !saving,
                      autofocus: true,
                      maxLength: 2048,
                      decoration: const InputDecoration(
                        labelText: '替换内容',
                        helperText: '留空会删除匹配文字',
                        helperMaxLines: 2,
                      ),
                    ),
                    if (widget.title.trim().isNotEmpty)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: scopeCurrentBookOnly,
                        onChanged: saving
                            ? null
                            : (v) => setDialogState(
                                () => scopeCurrentBookOnly = v ?? false,
                              ),
                        title: const Text('仅应用于当前书籍'),
                        subtitle: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await _replacementStore.save(
                            enabled: true,
                            rules: [
                              TextReplacementRule(
                                id: 'selection-${DateTime.now().microsecondsSinceEpoch}',
                                name: source.length > 24
                                    ? '${source.substring(0, 24)}…'
                                    : source,
                                pattern: source,
                                replacement: replacement.text,
                                scope: scopeCurrentBookOnly
                                    ? widget.title.trim()
                                    : '',
                              ),
                              ..._replacementStore.snapshot.rules,
                            ],
                          );
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                          if (mounted) _showMessage('已保存并启用替换规则');
                        } catch (failure) {
                          if (dialogContext.mounted) {
                            setDialogState(() {
                              saving = false;
                              error = failure is FormatException
                                  ? failure.message
                                  : '替换规则保存失败，请重试';
                            });
                          }
                        }
                      },
                child: const Text('保存并启用'),
              ),
            ],
          ),
        ),
      );
    } finally {
      replacement.dispose();
      _releaseReaderPanelIfCurrent();
    }
  }

  Future<void> _markMissedSelection() async {
    final selection = _selection;
    final layout = _chapterLayout;
    final snapshot = _currentAiView?.snapshot;
    if (selection == null || layout == null || snapshot == null) return;
    final startLocation = layout.snapshotLocationForDisplayOffset(
      selection.start,
      snapshot,
      bias: TextBoundaryBias.start,
    );
    final endLocation = layout.snapshotLocationForDisplayOffset(
      selection.end,
      snapshot,
      bias: TextBoundaryBias.end,
    );
    if (startLocation == null ||
        endLocation == null ||
        startLocation.paragraph != endLocation.paragraph) {
      _showMessage('漏改了只能标在单个段落内');
      return;
    }
    final start = startLocation.offset;
    final end = endLocation.offset;
    final paragraph = startLocation.paragraph;
    if (end <= start || end > snapshot.paragraphEnd(paragraph)) {
      _showMessage('漏改了只能标在单个段落内');
      return;
    }
    final created = await showAiMissedSheet(
      context,
      bookId: widget.bookId,
      chapterId: _chapter.itemId,
      snapshot: snapshot,
      sourceStart: start,
      sourceEnd: end,
      onChanged: () {
        _aiRevision = -1;
        unawaited(_onAiChanged());
      },
    );
    if (created && mounted) _showMessage('已记录漏改了');
  }

  Future<ReaderUnderlineDraft?> _editUnderlineStyle() =>
      showReaderUnderlineEditor(context, color: null, note: '');

  /// 划线 on the current selection. A whole-paragraph selection keeps the
  /// paragraph-identity store (the pre-selection model, still how saved
  /// marks render); a dragged character range saves a range record.
  Future<void> _toggleSelectionUnderline({
    required bool add,
    ReaderUnderlineDraft? draft,
  }) async {
    final selection = _selection;
    final layout = _chapterLayout;
    if (selection == null || layout == null || !selection.isValid) return;
    if (selection.isWholeParagraph) {
      final block = layout.blockAtOffset(selection.start);
      // A range record exactly spanning the paragraph (a whole-paragraph
      // drag) must be toggled in the range store — routing to the
      // paragraph-identity store here would strand it, unreachable for
      // 删除划线 forever.
      final hasExactRange = _rangeUnderlines.any(
        (underline) => _markMatchesSelection(underline, selection),
      );
      if (block != null && !hasExactRange) {
        await _toggleUnderline(block, add: add, draft: draft);
        return;
      }
    }
    final store = widget.underlineStore ?? ReaderUnderlineStore.instance;
    final chapterId = _chapter.itemId;
    final loadGeneration = _loadGeneration;
    final replacementGeneration = _replacementGeneration;
    final existing = _rangeUnderlines
        .where((underline) => _markMatchesSelection(underline, selection))
        .toList();
    if (!add && existing.isEmpty) return;
    final style = add ? draft ?? await _editUnderlineStyle() : null;
    if (add && style == null) return;
    if (!mounted ||
        loadGeneration != _loadGeneration ||
        replacementGeneration != _replacementGeneration ||
        chapterId != _chapter.itemId) {
      return;
    }
    final record = ReaderRangeUnderline(
      bookId: widget.bookId,
      chapterId: chapterId,
      start: layout.sourceOffsetForDisplay(selection.start),
      end: layout.sourceOffsetForDisplay(
        selection.end,
        bias: TextBoundaryBias.end,
      ),
      text: layout.sourceTextInRange(
        layout.sourceOffsetForDisplay(selection.start),
        layout.sourceOffsetForDisplay(
          selection.end,
          bias: TextBoundaryBias.end,
        ),
      ),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      color: style?.color,
      note: style?.note ?? '',
    );
    try {
      if (add) {
        await store.addRange(record);
      } else {
        for (final mark in existing) {
          await store.remove(mark.key);
        }
      }
    } catch (_) {
      if (mounted) _showMessage(add ? '划线保存失败，请重试' : '删除划线失败，请重试');
      return;
    }
    // The await can span a chapter switch; appending a record that belongs to
    // the previous chapter would paint it onto the new one (the same guard
    // _loadUnderlines applies to its reads).
    if (!mounted ||
        loadGeneration != _loadGeneration ||
        replacementGeneration != _replacementGeneration ||
        chapterId != _chapter.itemId) {
      return;
    }
    _setState(() {
      if (add) {
        _rangeUnderlines = [..._rangeUnderlines, record]
          ..sort((a, b) => a.start.compareTo(b.start));
      } else {
        _rangeUnderlines = _rangeUnderlines
            .where(
              (underline) => !existing.any((mark) => mark.key == underline.key),
            )
            .toList();
      }
    });
    _underlineCache.remove('${widget.bookId}\u0000$chapterId');
    _showMessage(add ? '已划线' : '已删除划线');
  }

  Future<void> _toggleUnderline(
    ReaderContentBlock block, {
    required bool add,
    ReaderUnderlineDraft? draft,
  }) async {
    final layout = _chapterLayout;
    final textId = block.textId;
    if (textId == null || layout == null) return;
    final store = widget.underlineStore ?? ReaderUnderlineStore.instance;
    final blockIndex = block.paraIndex == null ? -textId - 1 : block.index - 1;
    final chapterId = _chapter.itemId;
    final loadGeneration = _loadGeneration;
    final replacementGeneration = _replacementGeneration;
    final text = layout.sourceTextInRange(
      layout.sourceOffsetForDisplay(block.start),
      layout.sourceOffsetForDisplay(block.end, bias: TextBoundaryBias.end),
    );
    final style = add ? draft ?? await _editUnderlineStyle() : null;
    if (add && style == null) return;
    // The editor can outlive a source update or chapter switch. Keep the
    // captured layout's text and reject stale edits before touching storage.
    // A geometry-only relayout (for example the keyboard opening) is safe.
    if (!mounted ||
        loadGeneration != _loadGeneration ||
        replacementGeneration != _replacementGeneration ||
        chapterId != _chapter.itemId) {
      return;
    }
    try {
      if (add) {
        await store.add(
          ReaderUnderline(
            bookId: widget.bookId,
            chapterId: chapterId,
            paraIndex: block.paraIndex,
            blockIndex: blockIndex,
            text: text,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            color: style?.color,
            note: style?.note ?? '',
          ),
        );
      } else {
        await store.remove(
          ReaderUnderlineStore.keyFor(
            bookId: widget.bookId,
            chapterId: chapterId,
            paraIndex: block.paraIndex,
            blockIndex: blockIndex,
          ),
        );
      }
    } catch (_) {
      if (mounted) _showMessage(add ? '划线保存失败，请重试' : '取消划线失败，请重试');
      return;
    }
    // The await can span a chapter switch; the ids belong to the chapter the
    // underline was toggled in (same guard as _loadUnderlines).
    if (!mounted ||
        loadGeneration != _loadGeneration ||
        replacementGeneration != _replacementGeneration ||
        chapterId != _chapter.itemId) {
      return;
    }
    _setState(() {
      final next = Set<int>.of(_underlines);
      final paragraphColors = Map<int, int>.of(_paragraphUnderlineColors);
      if (add) {
        next.add(textId);
        if (style?.color case final color?) {
          paragraphColors[textId] = color;
        } else {
          paragraphColors.remove(textId);
        }
      } else {
        next.remove(textId);
        paragraphColors.remove(textId);
      }
      _underlines = next;
      _paragraphUnderlineColors = paragraphColors;
      ++_underlineRevision;
    });
    _underlineCache.remove('${widget.bookId}\u0000$chapterId');
    _showMessage(add ? '已划线' : '已取消划线');
  }

  /// Loads the saved 划线 of this chapter: paragraph ids for the layout and
  /// range records for the mark painter.
  Future<void> _loadUnderlines() async {
    final requestGeneration = ++_underlineLoadGeneration;
    final loadGeneration = _loadGeneration;
    final chapterId = _chapter.itemId;
    final chapterVersion = _chapter.version;
    final store = _underlineStore;
    for (var attempt = 0; attempt < 8; attempt++) {
      if (!mounted ||
          loadGeneration != _loadGeneration ||
          requestGeneration != _underlineLoadGeneration ||
          chapterId != _chapter.itemId) {
        return;
      }
      final revision = store.changes.value;
      Set<int> ids;
      Map<int, int> paragraphColors;
      List<ReaderRangeUnderline> ranges;
      try {
        final saved = await store.load(widget.bookId, chapterId);
        ids = {for (final entry in saved.values) entry.id};
        paragraphColors = {
          for (final entry in saved.values)
            if (entry.color != null) entry.id: entry.color!,
        };
        ranges = await store.loadRanges(widget.bookId, chapterId);
      } catch (_) {
        ids = const {};
        paragraphColors = const {};
        ranges = const [];
      }
      if (!mounted ||
          loadGeneration != _loadGeneration ||
          requestGeneration != _underlineLoadGeneration ||
          chapterId != _chapter.itemId ||
          chapterVersion != _chapter.version) {
        return;
      }
      // A mutation landed while storage was being read. Drop this snapshot
      // and read the latest revision instead of publishing stale marks.
      if (store.changes.value != revision) continue;
      final cacheKey = '${widget.bookId}\u0000$chapterId';
      _underlineCache[cacheKey] = (
        revision: revision,
        version: chapterVersion,
        ids: ids,
        paragraphColors: paragraphColors,
        ranges: ranges,
      );
      while (_underlineCache.length > 12) {
        _underlineCache.remove(_underlineCache.keys.first);
      }
      final underlinesChanged =
          !setEquals(_underlines, ids) ||
          !mapEquals(_paragraphUnderlineColors, paragraphColors);
      final rangesChanged = !_sameRangeUnderlines(_rangeUnderlines, ranges);
      if (!underlinesChanged && !rangesChanged) return;
      if (_chapterTurnRequest != null) {
        _pendingTurnUnderlines = (
          ids: ids,
          paragraphColors: paragraphColors,
          ranges: ranges,
        );
        return;
      }
      _setState(() {
        _underlines = ids;
        _paragraphUnderlineColors = paragraphColors;
        _rangeUnderlines = ranges;
        if (underlinesChanged) ++_underlineRevision;
      });
      return;
    }
  }

  /// A chapter's saved marks may be changed by another surface (book notes
  /// panel, bulk tools, restore) or by the selection bar. Drop cached reads
  /// for this book, cancel stale pre-build work, refresh the active chapter
  /// from storage and let joined scrolling refresh loaded neighbours.
  void _onUnderlineStoreChanged() {
    if (!mounted) return;
    final bookPrefix = '${widget.bookId}\u0000';
    _underlineCache.removeWhere((key, _) => key.startsWith(bookPrefix));
    _preparedLayouts.clear();
    _preparedLayoutJob = null;
    _layoutPrebuildQueue.clear();
    _underlineLoadGeneration++;
    if (!_loading && _chapters.isNotEmpty) {
      unawaited(_loadUnderlines());
      if (_joined) {
        _joinedKey.currentState?.refreshChapters(
          invalidatePending: true,
          marksOnly: true,
        );
      }
    }
  }
}

/// Returns the changed sub-range in final display coordinates. Prefix/suffix
/// common to the original and replacement are not marked, so a one-character
/// typo fix does not paint the whole paragraph.
({int start, int end, bool deletion})? _minimalChangeRange(
  AiEditSpan span,
  int displayLength,
  int offset,
) {
  if (span.displayEnd < span.displayStart) return null;
  final displayStart = span.displayStart + offset;
  final displayEnd = span.displayEnd + offset;
  if (span.replacement.isEmpty) {
    // Deletion has no glyph to underline. Keep a zero-width caret position so
    // the painter can draw a small vertical mark at the real deletion point.
    final position = displayStart.clamp(0, displayLength);
    return (start: position, end: position, deletion: true);
  }
  var prefix = 0;
  final maxPrefix = math.min(span.original.length, span.replacement.length);
  while (prefix < maxPrefix &&
      span.original.codeUnitAt(prefix) == span.replacement.codeUnitAt(prefix)) {
    prefix++;
  }
  var suffix = 0;
  final maxSuffix = math.min(
    span.original.length - prefix,
    span.replacement.length - prefix,
  );
  while (suffix < maxSuffix &&
      span.original.codeUnitAt(span.original.length - 1 - suffix) ==
          span.replacement.codeUnitAt(span.replacement.length - 1 - suffix)) {
    suffix++;
  }
  final start = (displayStart + prefix).clamp(0, displayLength);
  final end = (displayEnd - suffix).clamp(start, displayLength);
  if (end <= start) {
    if (displayLength <= 0) return null;
    final fallback = start.clamp(0, displayLength - 1);
    return (
      start: fallback,
      end: (fallback + 1).clamp(fallback + 1, displayLength),
      deletion: false,
    );
  }
  return (start: start, end: end, deletion: false);
}

/// Compares the actual ranges, not only their count. Deleting one underline
/// and adding another elsewhere keeps the count unchanged but must still
/// repaint the chapter.
bool _sameRangeUnderlines(
  List<ReaderRangeUnderline> left,
  List<ReaderRangeUnderline> right,
) {
  if (identical(left, right)) return true;
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    final a = left[i];
    final b = right[i];
    if (a.bookId != b.bookId ||
        a.chapterId != b.chapterId ||
        a.start != b.start ||
        a.end != b.end ||
        a.text != b.text ||
        a.createdAt != b.createdAt ||
        a.color != b.color ||
        a.note != b.note ||
        a.dashed != b.dashed ||
        a.deletion != b.deletion) {
      return false;
    }
  }
  return true;
}
