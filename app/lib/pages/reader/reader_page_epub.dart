part of '../reader_page.dart';

class _ReaderEpubPreparedChapter {
  const _ReaderEpubPreparedChapter({
    required this.index,
    required this.chapter,
    required this.projection,
    required this.section,
    required this.docKey,
    required this.revision,
  });
  final int index, section, revision;
  final String docKey;
  final JoinedReaderChapter chapter;
  final ReaderEpubProjection projection;
}

class _ReaderEpubPreparedWindow {
  const _ReaderEpubPreparedWindow(this.active, this.chapters);
  final _ReaderEpubPreparedChapter active;
  final List<_ReaderEpubPreparedChapter> chapters;
}

extension _ReaderPageEpub on _ReaderPageState {
  bool get _nativeEpub =>
      _isEpub &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      _epubDocument != null;

  int? get _readerPageCount => _nativeEpub
      ? (_epubPositionChapterId == _chapter.itemId
            ? _epubPosition?.pageCount
            : null)
      : _chapterLayout?.pages.length;

  Future<void> _loadEpubConfiguration() async {
    if (!_isEpub || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _epubFeatures = await ReaderEpubLayoutPreferences.load(widget.bookId);
    try {
      _epubDocument = await ReaderEpubDocumentStore.instance.prepare(
        widget.bookId,
      );
      if (_epubDocument == null) {
        throw const FormatException('本书原始 EPUB 已缺失，请重新导入原书');
      }
    } on Exception catch (error) {
      _epubDocument = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showMessage('原书排版暂不可用，继续使用已保存正文：$error');
      });
    }
  }

  void _fallbackEpub() {
    final source = _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? 0;
    _setState(() {
      _savedPosition = {
        'chapterId': _chapter.itemId,
        'positionVersion': 2,
        'textOffset': source,
      };
      _needsRestore = true;
      _requestedStartAtEnd = _keepChapterEndAnchor;
      _epubDocument = null;
      _epubRenderError = null;
      _epubPreparedWindow = null;
      _epubProjectionLayout = null;
      _epubWindowShape = '';
      _epubPreparedChapters.clear();
      ++_epubWindowGeneration;
      _chapterLayout = null;
      _progressReady = false;
    });
  }

  void _retryEpub() => _setState(() {
    _epubRenderError = null;
    _epubPreparedChapters.clear();
    _epubProjectionLayout = null;
    _epubWindowShape = '';
  });

  Future<ReaderEpubProjection> _projectEpub(
    ReaderChapterLayout layout,
    String chapterId,
  ) async {
    final document = _epubDocument!;
    final section = document.sections.firstWhere(
      (item) => item.chapterId == chapterId,
    );
    final html = await document.readSection(chapterId);
    return ReaderEpubProjection.prepare(
      html: html,
      layout: layout,
      sectionPath: section.path,
      legacySource: section.legacySource,
      allowEditedSource: _editedChapterText(chapterId) != null,
      mediaSourceResolver: _epubMediaUrl,
    );
  }

  String _epubMediaUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri?.scheme == 'file') {
      return 'https://reader.fqapp.invalid/__reader_asset/${Uri.encodeComponent(uri!.toFilePath())}';
    }
    if (uri?.scheme == 'epub-resource') {
      return 'https://reader.fqapp.invalid${uri!.path}';
    }
    return value;
  }

  Future<_ReaderEpubPreparedWindow> _prepareEpubWindow(
    ReaderChapterLayout layout,
    int generation,
  ) async {
    final activeIndex = _index;
    final active = JoinedReaderChapter(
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
      sceneRevision: _readerSceneRevision,
      aiView: _currentAiView,
    );
    final document = _epubDocument!;
    final first = _joined ? math.max(0, activeIndex - 1) : activeIndex;
    final last = _joined
        ? math.min(_chapters.length - 1, activeIndex + 1)
        : activeIndex;
    final prepared = await Future.wait([
      for (var index = first; index <= last; index++)
        () async {
          final cached = _epubPreparedChapters[index];
          final current = index == activeIndex;
          if (cached != null &&
              cached.chapter.layout.spec == layout.spec &&
              cached.chapter.sceneRevision == _readerSceneRevision &&
              (!current || identical(cached.chapter.layout, layout))) {
            return cached;
          }
          final chapter = current
              ? active
              : await _loadJoinedChapter(index, layout.spec);
          final id = _chapters[index].itemId;
          final section = document.sections.indexWhere(
            (item) => item.chapterId == id,
          );
          if (section < 0) throw const FormatException('原书章节与已保存目录不匹配');
          final projection = await _projectEpub(chapter.layout, id);
          final result = _ReaderEpubPreparedChapter(
            index: index,
            chapter: chapter,
            projection: projection,
            section: section,
            docKey: '${widget.bookId}:$id',
            revision: ++_epubContentRevision,
          );
          if (generation == _epubWindowGeneration) {
            _epubPreparedChapters[index] = result;
          }
          return result;
        }(),
    ]);
    if (generation == _epubWindowGeneration) {
      _epubPreparedChapters.removeWhere(
        (index, _) => index < first || index > last,
      );
    }
    return _ReaderEpubPreparedWindow(
      prepared.firstWhere((item) => item.index == activeIndex),
      prepared,
    );
  }

  String _epubColor(Color color) {
    final argb = color.toARGB32();
    return '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}${(argb >> 24 & 255).toRadixString(16).padLeft(2, '0')}';
  }

  List<String> _epubPrivateAssets(ReaderPreferences preferences) {
    final store = ReaderHighlightRuleStore.instance;
    final paths = <String>{
      for (final scene in ReaderAiFeaturesStore.instance.scenesFor(
        widget.bookId,
      ))
        scene.path,
      for (final rule in [
        ...store.effective(preferences.style),
        ...ReaderCharacterStore.instance.generatedRules(),
      ]) ...[
        if (store.fontFamily(rule.config.text('fontPath')) != null)
          rule.config.text('fontPath'),
        if (store.image(rule.config.text('bgImage')) != null)
          rule.config.text('bgImage'),
      ],
    };
    return paths.toList()..sort();
  }

  Map<String, dynamic> _epubProjectionData(
    _ReaderEpubPreparedChapter prepared,
    ReaderLayoutSpec visualSpec,
  ) {
    final layout = prepared.chapter.layout;
    return {
      ...prepared.projection.toJson(),
      'bubbles': [
        for (final block in layout.blocks)
          if (block.hasBubble && block.paraIndex != null)
            () {
              final count = block.bubbleCount!;
              final metrics = ReaderBubbleMetrics.forFontSize(
                visualSpec.textScaler.scale(visualSpec.bodyStyle.fontSize!),
                variant: block.bubbleVariant ?? ParagraphBubbleVariant.plain,
              ).forCount(count).configured();
              return {
                'start': layout.sourceOffsetForDisplay(block.start),
                'end': layout.sourceOffsetForDisplay(
                  block.end,
                  bias: TextBoundaryBias.end,
                ),
                'paraIndex': block.paraIndex,
                'count': count,
                'label': count > ReaderBubbleMetrics.overflowThreshold
                    ? '${ReaderBubbleMetrics.overflowThreshold}+'
                    : '$count',
                'asset':
                    'https://reader.fqapp.invalid/__reader_flutter_asset/${metrics.asset}',
                'width': metrics.width,
                'height': metrics.height,
                'textSize': metrics.textSize,
                'gap': ReaderBubbleMetrics.gap,
                'color': _epubColor(
                  readerParagraphBubbleColor(
                    _effectivePreset,
                    textColor: visualSpec.bodyStyle.color,
                  ),
                ),
              };
            }(),
      ],
    };
  }

  List<Map<String, dynamic>> _epubDecorations(
    ReaderChapterLayout layout, {
    JoinedReaderChapter? chapter,
    ReaderLayoutSpec? visualSpec,
  }) {
    final decorationSpec = visualSpec ?? layout.spec;
    // The layout is immutable. Only the static rule ranges can be reused.
    // Append current marks, selections and search hits on every refresh.
    final key = (
      decorationSpec.preferences,
      decorationSpec.textScaler.scale(1),
      ReaderHighlightRuleStore.instance.revision,
      ReaderCharacterStore.instance.revision,
    );
    var cached = _epubRuleRanges[layout];
    if (cached == null || cached.key != key) {
      final ranges = <Map<String, dynamic>>[];
      for (final block in layout.blocks.where((item) => !item.isImage)) {
        void resolve(String text, int offset, int sourceStart) {
          for (final decoration in resolveReaderRuleDecorations(
            text,
            decorationSpec.preferences,
            title: block.isTitle,
            sourceStart: sourceStart,
            documentText: block.documentText,
            assetUrlResolver: (path) =>
                _epubMediaUrl(Uri.file(path).toString()),
            scale: decorationSpec.textScaler.scale(1),
          )) {
            ranges.add({
              ...decoration,
              'start': layout.sourceOffsetForDisplay(
                offset + (decoration['start'] as int),
              ),
              'end': layout.sourceOffsetForDisplay(
                offset + (decoration['end'] as int),
                bias: TextBoundaryBias.end,
              ),
            });
          }
        }

        if (block.isTitle) {
          for (final piece in block.titlePieces) {
            resolve(
              piece.text,
              block.start + piece.sourceStart,
              block.start + piece.sourceStart,
            );
          }
        } else {
          resolve(
            block.text,
            block.start,
            block.start - block.ruleContextStart,
          );
        }
      }
      cached = (key: key, ranges: ranges);
      _epubRuleRanges[layout] = cached;
    }
    final ranges = [...cached.ranges];
    void add(
      int start,
      int end,
      Color color, {
      bool underline = false,
      bool dashed = false,
      bool deletion = false,
      String type = 'mark',
    }) {
      if (end < start || end == start && !deletion) return;
      ranges.add({
        'start': layout.sourceOffsetForDisplay(start),
        'end': layout.sourceOffsetForDisplay(end, bias: TextBoundaryBias.end),
        'color': _epubColor(color),
        'underline': underline,
        'dashed': dashed,
        'deletion': deletion,
        'type': type,
      });
    }

    final active = chapter == null || identical(chapter.layout, _chapterLayout);
    if (active) {
      for (final mark in _displayRangeUnderlines) {
        add(
          mark.start,
          mark.end,
          mark.payload == null && mark.color != null
              ? Color(mark.color!)
              : _effectivePreset.selectionUnderlineColor,
          underline: true,
          dashed: mark.dashed,
          deletion: mark.deletion,
          type: 'underline',
        );
      }
    } else {
      for (final mark in chapter.rangeUnderlines) {
        add(
          layout.displayOffsetForSource(mark.start),
          layout.displayOffsetForSource(mark.end, bias: TextBoundaryBias.end),
          mark.payload == null && mark.color != null
              ? Color(mark.color!)
              : _effectivePreset.selectionUnderlineColor,
          underline: true,
          dashed: mark.dashed,
          type: 'underline',
        );
      }
    }
    for (final block in layout.blocks) {
      if (block.textId != null && block.underlined) {
        add(
          block.start,
          block.end,
          block.underlineColor ?? _effectivePreset.selectionUnderlineColor,
          underline: true,
          type: 'paragraph',
        );
      }
    }
    final narration = active ? _narrationRange : null;
    if (narration != null) {
      final scope = _marksScopeFor(_effectivePreset, layout);
      add(
        narration.$1,
        narration.$2,
        scope.narrationColor,
        underline: scope.narrationUnderline,
        type: 'narration',
      );
    }
    final location = active ? _locationHighlight : null;
    if (location != null) {
      add(
        location.start,
        location.end,
        _effectivePreset.selectionAccentColor,
        type: 'location',
      );
    }
    final search = active ? _searchHighlight : null;
    if (search != null) {
      add(
        search.start,
        search.end,
        _effectivePreset.selectionAccentColor,
        type: 'search',
      );
    }
    if (_preferences.dialogueHighlight) {
      for (final block in layout.blocks) {
        for (final range
            in layout.dialogueRangesByBlock[block.index] ??
                const <(int, int)>[]) {
          add(
            block.start + range.$1,
            block.start + range.$2,
            _effectivePreset.dialogueHighlightColor,
            underline: _preferences.dialogueUnderlineFor(_effectivePreset),
            type: 'dialogue',
          );
        }
      }
    }
    return ranges;
  }

  Widget _buildEpubContent(
    ReaderChapterLayout layout,
    ReaderThemePreset preset,
    EdgeInsets padding, {
    bool hold = false,
  }) {
    final firstWindowIndex = _joined ? math.max(0, _index - 1) : _index;
    final lastWindowIndex = _joined
        ? math.min(_chapters.length - 1, _index + 1)
        : _index;
    final windowShape = '$firstWindowIndex:$lastWindowIndex:${_joined ? 1 : 0}';
    if (!hold &&
        (!identical(_epubProjectionLayout, layout) ||
            _epubWindowShape != windowShape)) {
      _epubProjectionLayout = layout;
      _epubWindowShape = windowShape;
      _epubWindowFuture = _prepareEpubWindow(layout, ++_epubWindowGeneration);
    }
    final future = _epubWindowFuture!;
    return FutureBuilder<_ReaderEpubPreparedWindow>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('原书正文映射失败：${snapshot.error}'),
                  TextButton(onPressed: _retryEpub, child: const Text('重试')),
                  TextButton(
                    onPressed: _fallbackEpub,
                    child: const Text('继续阅读已保存正文'),
                  ),
                ],
              ),
            ),
          );
        }
        final window = snapshot.data;
        final matching = window?.chapters
            .where(
              (item) =>
                  item.index == _index &&
                  identical(item.chapter.layout, layout),
            )
            .firstOrNull;
        if (window == null) {
          _epubPreparedWindow = null;
          return Center(
            child: CircularProgressIndicator(
              color: preset.paletteOf(context).accentColor,
            ),
          );
        }
        final coherent = matching != null && !hold && !_loading;
        final prepared = matching ?? window.active;
        if (coherent || hold) _epubPreparedWindow = window;
        final surfaceLayout = prepared.chapter.layout;
        final projection = prepared.projection;
        final document = _epubDocument!;
        final section = document.sections.indexWhere(
          (item) => item.chapterId == _chapter.itemId,
        );
        if (section < 0) {
          return const Center(child: Text('原书章节与已保存目录不匹配，请重新导入'));
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            _epubViewport = constraints.biggest;
            final visualSpec = _readerLayoutSpec(constraints);
            return Stack(
              key: _selectionOverlayKey,
              fit: StackFit.expand,
              children: [
                ImageFiltered(
                  imageFilter: _readerWhitePointFilter(
                    _preferences.negativeBrightness,
                  ),
                  enabled: _preferences.negativeBrightness > 0,
                  child: AbsorbPointer(
                    absorbing: !coherent,
                    child: ReaderEpubSurface(
                      key: ValueKey('epub-${widget.bookId}'),
                      document: document,
                      controller: _epubController,
                      docKey: prepared.docKey,
                      contentRevision: prepared.revision,
                      preparedHtml: projection.html,
                      projection: _epubProjectionData(prepared, visualSpec),
                      privateAssets: _epubPrivateAssets(visualSpec.preferences),
                      windowDocuments: _joined
                          ? [
                              for (final item in window.chapters)
                                {
                                  'chapterId': _chapters[item.index].itemId,
                                  'section': item.section,
                                  'docKey': item.docKey,
                                  'contentRevision': item.revision,
                                  'html': item.projection.html,
                                  'projection': _epubProjectionData(
                                    item,
                                    visualSpec,
                                  ),
                                  'sourceLength': item.projection
                                      .toJson()['sourceLength'],
                                  'decorations': _epubDecorations(
                                    item.chapter.layout,
                                    chapter: item.chapter,
                                    visualSpec: visualSpec,
                                  ),
                                },
                            ]
                          : const [],
                      hasPrevious: window.chapters.first.index > 0,
                      hasNext:
                          window.chapters.last.index < _chapters.length - 1,
                      sectionIndex: prepared.section,
                      initialTextOffset: _keepChapterEndAnchor
                          ? -1
                          : layout.sourceOffsetForDisplay(_textOffset),
                      initialViewportY:
                          _epubPositionChapterId == _chapter.itemId
                          ? _epubPosition?.viewportY ?? 0
                          : 0,
                      preferences: _displayPreferences.copyWith(
                        pageMode: _effectivePageMode,
                      ),
                      features: _epubFeatures,
                      layoutOptions: {
                        'fontSize': visualSpec.textScaler.scale(
                          visualSpec.bodyStyle.fontSize!,
                        ),
                        'titleSize': visualSpec.textScaler.scale(
                          visualSpec.titleStyle.fontSize!,
                        ),
                        'letterSpacing': visualSpec.textScaler.scale(
                          visualSpec.bodyStyle.letterSpacing ?? 0,
                        ),
                        'titleLetterSpacing': visualSpec.textScaler.scale(
                          visualSpec.titleStyle.letterSpacing ?? 0,
                        ),
                        'paragraphSpacingPx': visualSpec.paragraphSpacing,
                        'doubleTap': _doubleTapArmed,
                        'pageTouchSlop': _menuSettings.integer('pageTouchSlop'),
                        'pageTouchClick': _menuSettings.integer(
                          'pageTouchClick',
                        ),
                        'imageClickWay': _menuSettings.text('clickImgWay', '0'),
                        'transparentBackground':
                            _displayPreferences.useCustomImage ||
                            _displayPreferences.activeBackgroundType > 0,
                      },
                      decorations: _epubDecorations(
                        surfaceLayout,
                        chapter: prepared.chapter,
                        visualSpec: visualSpec,
                      ),
                      imageClick: _menuSettings.text('clickImgWay', '0') != '3',
                      onPosition: (_) {},
                      onEvent: _onEpubEvent,
                      onError: (message) {
                        if (mounted) {
                          _setState(() => _epubRenderError = message);
                        }
                      },
                    ),
                  ),
                ),
                ?_selectionBar(preset, padding, constraints.biggest),
                if (_epubRenderError != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Material(
                      color: preset.paletteOf(context).panelColor,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_epubRenderError!),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                TextButton(
                                  onPressed: _retryEpub,
                                  child: const Text('重试原书排版'),
                                ),
                                TextButton(
                                  onPressed: _fallbackEpub,
                                  child: const Text('阅读已保存正文'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  void _onEpubPosition(ReaderEpubPosition position) {
    final layout = _chapterLayout;
    if (!mounted || layout == null || _loading) return;
    final previous = _epubPosition;
    final first = _epubPositionChapterId != _chapter.itemId;
    _setState(() {
      _epubPosition = position;
      _epubPositionChapterId = _chapter.itemId;
      _pageIndex = position.pageIndex;
      _textOffset = layout.displayOffsetForSource(position.textOffset);
      _lastPosition = position.scroll;
      _lastMaxScroll = position.maxScroll;
      _progressReady = true;
      _keepChapterEndAnchor = false;
      if (_appActive && !_sessionActive) {
        _sessionActive = true;
        _readStart = DateTime.now();
      }
    });
    if (first) unawaited(_persistProgress(createHistory: true));
    if (_einkEpdActive && !first && previous != null) {
      if (!_paged && _effectiveEinkRefreshMode != EinkRefreshMode.system) {
        if (previous.scroll != position.scroll) {
          _recordEinkScroll(
            (position.scroll - previous.scroll).abs(),
            position.viewportHeight,
          );
        }
      } else if (previous.pageIndex != position.pageIndex) {
        _recordEinkPageTurn();
      }
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      _settleReadTime();
      unawaited(_persistProgress());
      unawaited(_maybeAiPrefetch());
    });
  }

  void _onEpubEvent(Map<String, dynamic> event) {
    if (!mounted || _loading || !_nativeEpub) return;
    final active = _epubPreparedWindow?.chapters
        .where(
          (item) =>
              item.index == _index &&
              identical(item.chapter.layout, _chapterLayout),
        )
        .firstOrNull;
    if (active == null) return;
    final prepared = _epubPreparedWindow?.chapters
        .where(
          (item) =>
              item.docKey == event['docKey'] &&
              item.revision == event['contentRevision'],
        )
        .firstOrNull;
    if (prepared == null ||
        prepared.chapter.layout.spec != _chapterLayout?.spec) {
      return;
    }
    if (prepared.index != _index) {
      if (event['type'] == 'windowBoundary') {
        _setState(() => _epubProjectionLayout = null);
        return;
      }
      if (event['type'] != 'position') return;
      if (!_joined || !_progressReady || _changingChapter) return;
      _onJoinedPosition(
        JoinedReaderPosition(
          prepared.index,
          prepared.chapter,
          (event['scroll'] as num?)?.toDouble() ?? 0,
          0,
        ),
        sourceOffset: (event['offset'] as num?)?.toInt() ?? 0,
      );
      if (_index != prepared.index) return;
    }
    final layout = _chapterLayout;
    if (layout == null) return;
    int number(String key) => (event[key] as num?)?.toInt() ?? 0;
    switch (event['type']) {
      case 'position':
        _onEpubPosition(ReaderEpubPosition.fromJson(event));
      case 'windowBoundary':
        if (_epubProjectionLayout != null) {
          _setState(() => _epubProjectionLayout = null);
        }
      case 'boundary':
        unawaited(_pageBoundary(number('direction')));
      case 'link':
        unawaited(_openEpubLink(event['url']?.toString() ?? ''));
      case 'image':
        final actionUrl = event['actionUrl']?.toString() ?? '';
        if (actionUrl.isNotEmpty) {
          unawaited(_openEpubLink(actionUrl));
        } else if (event['unsupportedClick'] == true) {
          _showMessage('此图片的书内脚本操作暂不支持，可查看图片');
        }
      case 'paragraphComment':
        unawaited(_showIdeas(focusParaIndex: number('paraIndex')));
      case 'selection':
        final start = layout.displayOffsetForSource(number('start'));
        final end = layout.displayOffsetForSource(
          number('end'),
          bias: TextBoundaryBias.end,
        );
        if (end <= start || event['text'] == '') {
          if (_selection != null) _closeSelectionBar(clearSelection: true);
          return;
        }
        _pauseAutoTurn();
        final rawRect = event['rect'];
        final rect = rawRect is Map ? rawRect : const {};
        final local = Offset(
          (rect['left'] as num?)?.toDouble() ?? _epubViewport.width / 2,
          (rect['bottom'] as num?)?.toDouble() ?? _epubViewport.height / 2,
        );
        final box =
            _selectionOverlayKey.currentContext?.findRenderObject()
                as RenderBox?;
        _setState(() {
          _mouseSelection = false;
          final selection = ReaderTextSelection(start: start, end: end);
          _selection = selection.copyWith(
            isWholeParagraph: _isWholeParagraphSelection(selection),
          );
          _selectionBarAnchor = box?.localToGlobal(local) ?? local;
          _selectionBarOpen = true;
        });
      case 'tap':
        final source = number('sourceOffset');
        final offset = layout.displayOffsetForSource(source);
        final block = layout.blockAtOffset(offset);
        if (block != null && !block.isImage) {
          final character = ReaderCharacterStore.instance.characterAt(
            block.text,
            (offset - block.start).clamp(0, block.text.length),
          );
          if (character != null) {
            unawaited(
              showReaderCharacterCard(
                context,
                character: character,
                onPickImage: _pickBackgroundImage,
              ),
            );
            return;
          }
        }
        if (_selection != null) {
          _closeSelectionBar(clearSelection: true);
          return;
        }
        _clearLocationHighlight();
        if (_dismissDesktopPanels()) return;
        if (_controlsVisible) {
          _toggleControls();
          return;
        }
        final point = Offset(
          (event['x'] as num?)?.toDouble() ?? 0,
          (event['y'] as num?)?.toDouble() ?? 0,
        );
        final edge = _menuSettings.integer('pageTouchClick').toDouble();
        if (point.dx < edge ||
            point.dy < edge ||
            point.dx > _epubViewport.width - edge ||
            point.dy > _epubViewport.height - edge) {
          return;
        }
        _syncKeepLight();
        final center =
            point.dx >= _epubViewport.width / 3 &&
            point.dx <= _epubViewport.width * 2 / 3 &&
            point.dy >= _epubViewport.height / 3 &&
            point.dy <= _epubViewport.height * 2 / 3;
        if (_autoRead.isActive && center) {
          unawaited(_showAutoReadSheet());
          return;
        }
        _handleTapZone(point, BoxConstraints.tight(_epubViewport));
      case 'doubleTap':
        if (_doubleTapArmed) {
          unawaited(
            _seekToTappedSentence(
              Offset.zero,
              displayOffset: layout.displayOffsetForSource(
                number('sourceOffset'),
              ),
            ),
          );
        }
      case 'gesture':
        _epubGesture = event['active'] == true;
        if (_epubGesture) {
          _takeOverListening();
          _pauseAutoReadForGesture();
          _hideControlsOnDrag();
          _closeSelectionBar(clearSelection: true);
        } else {
          _scheduleAutoReadGestureResume();
        }
    }
  }

  Future<void> _openEpubLink(String raw) async {
    if (raw.startsWith('epub-resource:')) {
      raw = _epubMediaUrl(raw);
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host != 'reader.fqapp.invalid') {
      if (uri != null && resolveAppLink(raw) != null) {
        await openAppLink(context, raw);
      } else {
        _showMessage('无法打开本书链接');
      }
      return;
    }
    final section = _epubDocument!.sections.indexWhere(
      (item) => item.path == uri.pathSegments.join('/'),
    );
    if (section < 0) {
      _showMessage('本书中没有找到链接目标');
      return;
    }
    await _goToEpubSection(
      _epubDocument!.sections[section].chapterId,
      section,
      uri.fragment,
    );
  }

  Future<void> _openEpubNavigation(ReaderEpubNavigationNode entry) async {
    final document = _epubDocument;
    final section = entry.sectionIndex;
    final chapterId = entry.chapterId;
    if (document == null ||
        section == null ||
        section < 0 ||
        section >= document.sections.length ||
        chapterId == null) {
      return;
    }
    await _goToEpubSection(chapterId, section, entry.fragment);
  }

  Future<void> _goToEpubSection(
    String chapterId,
    int section,
    String? fragment,
  ) async {
    final index = _chapters.indexWhere((item) => item.itemId == chapterId);
    if (index < 0 || section < 0 || section >= _epubDocument!.sections.length) {
      return;
    }
    final origin = _desktopAnchor();
    if (index != _index) await _jumpToChapter(index);
    await WidgetsBinding.instance.endOfFrame;
    if (!await _awaitEpubReady(chapterId)) return;
    try {
      await _epubController.command('goTo', {
        'section': section,
        if (fragment != null && fragment.isNotEmpty)
          'fragment': fragment
        else
          'offset': 0,
      });
      _recordDesktopJump(origin);
    } on PlatformException catch (error) {
      if (mounted) _showMessage('本书链接定位失败：${error.message}');
    }
  }

  Future<bool> _awaitEpubReady(String chapterId) async {
    try {
      await _epubController.waitUntilReady('${widget.bookId}:$chapterId');
      return mounted &&
          _nativeEpub &&
          !_loading &&
          _chapter.itemId == chapterId &&
          _progressReady;
    } on TimeoutException {
      if (mounted) _showMessage('原书排版尚未就绪，请稍后重试');
      return false;
    }
  }

  Future<void> _epubGoDisplayOffset(
    int offset, {
    bool onlyIfOutside = false,
  }) async {
    final layout = _chapterLayout;
    if (layout == null) return;
    final source = layout.sourceOffsetForDisplay(offset);
    final position = _epubPosition;
    if (onlyIfOutside &&
        position != null &&
        source >= position.textOffset &&
        source < position.endOffset) {
      return;
    }
    final section = _epubDocument!.sections.indexWhere(
      (item) => item.chapterId == _chapter.itemId,
    );
    if (section >= 0 && await _awaitEpubReady(_chapter.itemId)) {
      await _epubController.goTo(section, textOffset: source);
    }
  }
}
