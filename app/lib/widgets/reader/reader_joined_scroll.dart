import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/chapter_ideas.dart';
import '../../services/ai_reading/ai_controller.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/reader_underline_store.dart';
import '../../services/text_replacement_engine.dart';
import 'reader_chapter_layout.dart';
import 'reader_rule_rendering.dart';
import 'reader_scroll_anchor.dart';
import 'reader_joined_chapter_end.dart';

class JoinedReaderChapter {
  const JoinedReaderChapter(
    this.text,
    this.content,
    this.replacement,
    this.layout, {
    this.ideas = ChapterIdeas.empty,
    this.underlines = const {},
    this.paragraphUnderlineColors = const {},
    this.rangeUnderlines = const [],
    this.displayRevision = -1,
    this.sceneRevision = 0,
    this.aiView,
  });
  final String text;
  final ChapterContent content;
  final TextReplacementResult? replacement;
  final ReaderChapterLayout layout;
  final ChapterIdeas ideas;
  final Set<int> underlines;
  final Map<int, Color> paragraphUnderlineColors;
  final List<ReaderRangeUnderline> rangeUnderlines;

  /// Content-derived AI display revision (mode + formal result + protection +
  /// custom rules). Used to decide whether a cached neighbor layout is stale.
  final int displayRevision;
  final int sceneRevision;

  /// Travels with the content/layout so adopting a neighbor also adopts its
  /// chapter-specific snapshot, rather than reusing the previously read one.
  final AiChapterView? aiView;

  JoinedReaderChapter withLayout(ReaderChapterLayout value) =>
      JoinedReaderChapter(
        text,
        content,
        replacement,
        value,
        ideas: ideas,
        underlines: underlines,
        paragraphUnderlineColors: paragraphUnderlineColors,
        rangeUnderlines: rangeUnderlines,
        displayRevision: displayRevision,
        sceneRevision: sceneRevision,
        aiView: aiView,
      );

  JoinedReaderChapter withMarks({
    Set<int>? underlines,
    Map<int, Color>? paragraphUnderlineColors,
    List<ReaderRangeUnderline>? rangeUnderlines,
  }) => JoinedReaderChapter(
    text,
    content,
    replacement,
    layout,
    ideas: ideas,
    underlines: underlines ?? this.underlines,
    paragraphUnderlineColors:
        paragraphUnderlineColors ?? this.paragraphUnderlineColors,
    rangeUnderlines: rangeUnderlines ?? this.rangeUnderlines,
    displayRevision: displayRevision,
    sceneRevision: sceneRevision,
    aiView: aiView,
  );
}

bool _sameJoinedRanges(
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
        a.deletion != b.deletion ||
        a.payload != b.payload) {
      return false;
    }
  }
  return true;
}

bool _sameJoinedMarks(JoinedReaderChapter a, JoinedReaderChapter b) =>
    setEquals(a.underlines, b.underlines) &&
    mapEquals(a.paragraphUnderlineColors, b.paragraphUnderlineColors) &&
    _sameJoinedRanges(a.rangeUnderlines, b.rangeUnderlines);

bool _joinedRulesDiffer(ReaderChapterLayout a, ReaderChapterLayout b) =>
    a.highlightRuleRevision != b.highlightRuleRevision ||
    a.characterRuleRevision != b.characterRuleRevision;

class JoinedReaderPosition {
  const JoinedReaderPosition(this.index, this.chapter, this.scroll, this.start);
  final int index;
  final JoinedReaderChapter chapter;
  final double scroll;
  final double start;
}

/// A bounded window of measured chapters. Extending either end preserves the
/// visible text; positions exposed to history always remain chapter-relative.
class ReaderJoinedScroll extends StatefulWidget {
  const ReaderJoinedScroll({
    super.key,
    required this.controller,
    required this.index,
    required this.chapter,
    required this.chapterCount,
    required this.loader,
    this.cancellableLoader,
    this.marksRefresher,
    required this.onPosition,
    required this.onDragStart,
    required this.blockBuilder,
    this.showParagraphBubbles = true,
    this.onChapterComments,
  });

  final ScrollController controller;
  final int index;
  final JoinedReaderChapter chapter;
  final int chapterCount;
  final Future<JoinedReaderChapter> Function(int, ReaderLayoutSpec) loader;
  final Future<JoinedReaderChapter> Function(
    int,
    ReaderLayoutSpec,
    bool Function(),
  )?
  cancellableLoader;
  final Future<JoinedReaderChapter?> Function(
    int,
    ReaderLayoutSpec,
    JoinedReaderChapter,
    bool Function(),
  )?
  marksRefresher;
  final ValueChanged<JoinedReaderPosition> onPosition;
  final VoidCallback onDragStart;
  final bool showParagraphBubbles;
  final void Function(int, JoinedReaderChapter)? onChapterComments;
  final Widget Function(int, ReaderChapterLayout, ReaderContentBlock)
  blockBuilder;

  @override
  State<ReaderJoinedScroll> createState() => ReaderJoinedScrollState();
}

class ReaderJoinedScrollState extends State<ReaderJoinedScroll> {
  static const _dividerHeight = 56.0;
  final _chapters = <int, JoinedReaderChapter>{};
  final _pending = <int, Completer<void>>{};
  final _errors = <int>{};
  final _heights = Expando<double>();
  int _generation = 0;
  bool _adjusting = false;
  bool _scheduled = false;
  double? _pendingOffset;
  int _restoreRevision = 0;
  double _pendingCorrection = 0;
  bool _refreshing = false;
  bool _refreshQueued = false;
  bool _refreshQueuedMarksOnly = false;

  List<int> get _indices => _chapters.keys.toList()..sort();
  JoinedReaderChapter? chapterAt(int index) => _chapters[index];

  bool get nextChapterLoadFailed =>
      _chapters.isNotEmpty && _errors.contains(_indices.last + 1);

  List<({int index, ReaderContentBlock? block, double height})> _rows(
    int index,
    JoinedReaderChapter chapter,
  ) {
    final layout = chapter.layout;
    final spec = layout.spec;
    return [
      (index: index, block: null, height: spec.verticalPadding),
      for (final block in layout.blocks)
        (
          index: index,
          block: block,
          height: block.lines.isEmpty
              ? 0
              : block.height + spec.spacingAfter(block),
        ),
      (
        index: index,
        block: null,
        height: spec.verticalPadding + _endHeight(chapter),
      ),
    ];
  }

  double _height(JoinedReaderChapter chapter) => _heights[chapter] ??= _rows(
    0,
    chapter,
  ).fold<double>(0, (sum, row) => sum + row.height);

  double _endHeight(JoinedReaderChapter chapter) =>
      ReaderJoinedChapterEnd.height(
        chapter.layout.spec.textScaler,
        chapter.ideas.isNotEmpty,
      );

  double chapterStart(int index) {
    var start = 0.0;
    for (final i in _indices) {
      if (i >= index) break;
      start += _height(_chapters[i]!);
    }
    return start;
  }

  JoinedReaderPosition? get position {
    if (!widget.controller.hasClients || _chapters.isEmpty) return null;
    final pixels =
        _pendingOffset ?? widget.controller.offset + _pendingCorrection;
    var start = 0.0;
    final indices = _indices;
    for (final index in indices) {
      final chapter = _chapters[index]!;
      if (pixels < start + _height(chapter) || index == indices.last) {
        return JoinedReaderPosition(
          index,
          chapter,
          math.max(0, pixels - start),
          start,
        );
      }
      start += _height(chapter);
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _chapters[widget.index] = widget.chapter;
    widget.controller.addListener(_schedulePosition);
    _schedulePosition();
  }

  @override
  void dispose() {
    ++_generation;
    _cancelPending();
    widget.controller.removeListener(_schedulePosition);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ReaderJoinedScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    final spec = widget.chapter.layout.spec;
    final before = position;
    final textChanged =
        oldWidget.index == widget.index &&
        oldWidget.chapter.text != widget.chapter.text;
    final activeRulesChanged =
        oldWidget.index == widget.index &&
        _joinedRulesDiffer(oldWidget.chapter.layout, widget.chapter.layout);
    var neighboursHaveStaleRules = _chapters.entries.any(
      (entry) =>
          entry.key != widget.index &&
          _joinedRulesDiffer(entry.value.layout, widget.chapter.layout),
    );
    final geometryChanged =
        oldWidget.chapter.layout.spec != spec ||
        oldWidget.showParagraphBubbles != widget.showParagraphBubbles ||
        textChanged;
    var rulesRestyleable = false;
    if (!geometryChanged &&
        oldWidget.index == widget.index &&
        (activeRulesChanged || neighboursHaveStaleRules)) {
      rulesRestyleable = _restyleNeighboursForPaintOnlyRules(
        widget.chapter.layout,
      );
      if (rulesRestyleable) neighboursHaveStaleRules = false;
    }
    if (geometryChanged ||
        (activeRulesChanged && !rulesRestyleable) ||
        neighboursHaveStaleRules) {
      // A font/width/text change invalidates adjacent measurements. An AI
      // replacement on the current chapter does NOT: keep the measured
      // neighbors and only swap the current chapter's layout.
      ++_generation;
      _cancelPending();
      _errors.clear();
      _pendingCorrection = 0;
      _chapters.clear();
      _chapters[widget.index] = widget.chapter;
      if (oldWidget.chapter.layout.spec == spec &&
          before?.index == widget.index) {
        final textOffset = before!.chapter.layout.textOffsetAtScroll(
          before.scroll,
        );
        final sourceOffset = before.chapter.layout.sourceOffsetForDisplay(
          textOffset,
        );
        _correctBy(
          widget.chapter.layout.scrollForTextOffset(
                widget.chapter.layout.displayOffsetForSource(sourceOffset),
              ) +
              before.scroll -
              before.chapter.layout.scrollForTextOffset(textOffset) -
              widget.controller.offset,
        );
      }
    } else {
      // A paint-only rule edit (colour, background, underline) keeps both the
      // active and cached neighbour measurements; neighbours were restyled in
      // `_restyleNeighboursForPaintOnlyRules` above.
      if (rulesRestyleable) {
        ++_generation;
        _cancelPending();
        _errors.clear();
      }
      // Paint-only changes (theme, text/title colours) keep the measured
      // geometry. Restyle the cached neighbours so they match the new palette
      // without discarding them or re-reading their text.
      for (final entry in _chapters.entries.toList(growable: false)) {
        if (entry.key == widget.index) continue;
        final layout = entry.value.layout;
        if (layout.spec != spec || layout.spec.sameVisual(spec)) continue;
        _chapters[entry.key] = entry.value.withLayout(
          layout.withVisualSpec(spec),
        );
      }
      // Keep outgoing bubbles and measurements: changing the active chapter
      // or applying an AI result to only that chapter must not change the
      // geometry of neighbors already on screen.
      final oldCurrent = _chapters[widget.index];
      _chapters[widget.index] = widget.chapter;
      if (before != null && _chapters.containsKey(before.index)) {
        final layoutChanged =
            oldCurrent == null ||
            !identical(oldCurrent.layout, widget.chapter.layout);
        final replacementChanged =
            oldWidget.chapter.replacement != widget.chapter.replacement;
        if (oldWidget.index != widget.index ||
            layoutChanged ||
            replacementChanged) {
          final textOffset = before.chapter.layout.textOffsetAtScroll(
            before.scroll,
          );
          final sourceOffset = before.chapter.layout.sourceOffsetForDisplay(
            textOffset,
          );
          final nextLayout = _chapters[before.index]!.layout;
          _correctBy(
            chapterStart(before.index) +
                nextLayout.scrollForTextOffset(
                  nextLayout.displayOffsetForSource(sourceOffset),
                ) +
                before.scroll -
                before.chapter.layout.scrollForTextOffset(textOffset) -
                (before.start + before.scroll),
          );
        }
      }
    }
    _schedulePosition();
  }

  /// Attempts to reuse the measured geometry of cached neighbours after a
  /// paint-only rule edit. Returns false when any neighbour needs a real
  /// re-measure, leaving [_chapters] untouched for the caller's invalidation.
  bool _restyleNeighboursForPaintOnlyRules(ReaderChapterLayout active) {
    final resolver = ReaderRuleResolver(preferences: active.spec.preferences);
    if (resolver.highlightRuleRevision != active.highlightRuleRevision ||
        resolver.characterRuleRevision != active.characterRuleRevision) {
      return false;
    }
    final restyled = <int, JoinedReaderChapter>{};
    for (final entry in _chapters.entries) {
      if (entry.key == widget.index) continue;
      final chapter = entry.value;
      if (!_joinedRulesDiffer(chapter.layout, active)) continue;
      var layout = chapter.layout;
      if (layout.spec != active.spec) return false;
      if (!layout.spec.sameVisual(active.spec)) {
        layout = layout.withVisualSpec(active.spec);
      }
      final next = layout.withRuleRestyle(resolver);
      if (next == null) return false;
      restyled[entry.key] = chapter.withLayout(next);
    }
    _chapters.addAll(restyled);
    return true;
  }

  /// Loads already-cached neighboring chapters again and swaps only those
  /// whose display, rule or underline data changed. The visible chapter is
  /// owned by the host through `didUpdateWidget`; this method never replaces it.
  Future<void> refreshChapters({
    bool invalidatePending = false,
    bool marksOnly = false,
  }) async {
    if (!mounted || _chapters.isEmpty) return;
    if (invalidatePending) {
      ++_generation;
      _cancelPending();
      _errors.clear();
      _schedulePosition();
    }
    if (_refreshing) {
      if (!_refreshQueued) {
        _refreshQueued = true;
        _refreshQueuedMarksOnly = marksOnly;
      } else {
        _refreshQueuedMarksOnly = _refreshQueuedMarksOnly && marksOnly;
      }
      return;
    }
    _refreshing = true;
    var nextMarksOnly = marksOnly;
    try {
      while (true) {
        final generation = _generation;
        final indices = _chapters.keys
            .where((index) => index != widget.index)
            .toList(growable: false);
        for (final index in indices) {
          if (!mounted || generation != _generation) break;
          final old = _chapters[index];
          if (old == null) continue;
          bool isCancelled() => !mounted || generation != _generation;
          JoinedReaderChapter? fresh;
          try {
            if (nextMarksOnly && widget.marksRefresher != null) {
              fresh = await widget.marksRefresher!(
                index,
                old.layout.spec,
                old,
                isCancelled,
              );
            } else {
              fresh = await _loadChapter(index, old.layout.spec, isCancelled);
            }
          } catch (_) {
            continue;
          }
          if (!mounted || generation != _generation) break;
          if (fresh == null || index == widget.index) continue;
          final current = _chapters[index];
          if (current == null) continue;
          final currentSpec = widget.chapter.layout.spec;
          if (fresh.layout.spec == currentSpec &&
              !fresh.layout.spec.sameVisual(currentSpec)) {
            fresh = fresh.withLayout(fresh.layout.withVisualSpec(currentSpec));
          }
          final unchanged =
              fresh.displayRevision == current.displayRevision &&
              fresh.sceneRevision == current.sceneRevision &&
              !_joinedRulesDiffer(fresh.layout, current.layout) &&
              _sameJoinedMarks(fresh, current);
          if (unchanged) continue;
          _replaceChapter(index, fresh);
        }
        if (!mounted || !_refreshQueued) break;
        nextMarksOnly = _refreshQueuedMarksOnly;
        _refreshQueued = false;
      }
    } finally {
      _refreshing = false;
      if (_refreshQueued && mounted) {
        final queuedMarksOnly = _refreshQueuedMarksOnly;
        _refreshQueued = false;
        unawaited(refreshChapters(marksOnly: queuedMarksOnly));
      }
    }
  }

  Future<JoinedReaderChapter> _loadChapter(
    int index,
    ReaderLayoutSpec spec,
    bool Function() isCancelled,
  ) {
    final cancellable = widget.cancellableLoader;
    if (cancellable != null) {
      return cancellable(index, spec, isCancelled);
    }
    return widget.loader(index, spec);
  }

  void _replaceChapter(int index, JoinedReaderChapter chapter) {
    if (!mounted) return;
    final old = _chapters[index];
    if (old == null) return;
    final before = position;
    final oldHeight = _height(old);
    setState(() {
      _chapters[index] = chapter;
    });
    final newHeight = _height(chapter);
    if (before != null) {
      if (index < before.index) {
        // Everything before the visible chapter got taller/shorter. Move the
        // scroll offset by the delta so the same text stays under the eye.
        _correctBy(newHeight - oldHeight);
      } else if (index == before.index) {
        final textOffset = before.chapter.layout.textOffsetAtScroll(
          before.scroll,
        );
        final sourceOffset = before.chapter.layout.sourceOffsetForDisplay(
          textOffset,
        );
        _correctBy(
          chapterStart(index) +
              chapter.layout.scrollForTextOffset(
                chapter.layout.displayOffsetForSource(sourceOffset),
              ) +
              before.scroll -
              before.chapter.layout.scrollForTextOffset(textOffset) -
              (before.start + before.scroll),
        );
      }
    }
    _schedulePosition();
  }

  void _cancelPending() {
    for (final pending in _pending.values) {
      pending.complete();
    }
    _pending.clear();
  }

  // A history target straddling a chapter boundary needs actual following
  // content. Reuse the pending load rather than jumping against a short list.
  Future<void> ensureScrollExtent(int index, double offset) async {
    final generation = _generation;
    while (mounted &&
        generation == _generation &&
        widget.controller.hasClients &&
        _chapters.containsKey(index) &&
        chapterStart(index) + offset >
            widget.controller.position.maxScrollExtent) {
      final next = _indices.last + 1;
      if (next >= widget.chapterCount) return;
      await (_pending[next]?.future ?? _load(next));
      if (!mounted ||
          generation != _generation ||
          !_chapters.containsKey(next)) {
        return;
      }
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  void jumpToChapterOffset(int index, double offset) {
    if (!widget.controller.hasClients) return;
    if (_adjusting || _pendingCorrection != 0) {
      _restoreAfterLayout(chapterStart(index) + offset);
      return;
    }
    widget.controller.jumpTo(
      (chapterStart(index) + offset).clamp(
        0,
        widget.controller.position.maxScrollExtent,
      ),
    );
  }

  void _correctBy(double delta) {
    if (delta.abs() < .001) return;
    _pendingCorrection += delta;
    if (_pendingOffset != null) _pendingOffset = _pendingOffset! + delta;
  }

  double _takeCorrection() {
    final delta = _pendingCorrection;
    _pendingCorrection = 0;
    return delta;
  }

  void _restoreAfterLayout(double offset) {
    _adjusting = true;
    _pendingOffset = offset;
    final revision = ++_restoreRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _restoreRevision) return;
      final target = _pendingOffset!;
      _pendingOffset = null;
      if (widget.controller.hasClients) {
        widget.controller.jumpTo(
          target.clamp(0, widget.controller.position.maxScrollExtent),
        );
      }
      _adjusting = false;
      _schedulePosition();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _schedulePosition() {
    if (_scheduled || _adjusting) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || _adjusting) return;
      final current = position;
      if (current == null) return;
      widget.onPosition(current);
      final indices = _indices;
      final viewport = widget.controller.position.viewportDimension;
      final offset = widget.controller.offset;
      if (indices.first == current.index ||
          offset - chapterStart(indices.first) < viewport * 2) {
        unawaited(_load(indices.first - 1));
      }
      if (indices.last == current.index ||
          widget.controller.position.extentAfter < viewport * 2) {
        unawaited(_load(indices.last + 1));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _load(int index) async {
    final active = position?.index ?? widget.index;
    final needsMoreText =
        widget.controller.hasClients &&
        widget.controller.position.extentAfter <
            widget.controller.position.viewportDimension * 2;
    if (index < 0 ||
        index >= widget.chapterCount ||
        (index < active - 2 || index > active + 2 && !needsMoreText) ||
        _chapters.containsKey(index) ||
        _pending.containsKey(index) ||
        _errors.contains(index)) {
      return;
    }
    final generation = _generation;
    final spec = widget.chapter.layout.spec;
    final pending = Completer<void>();
    setState(() => _pending[index] = pending);
    try {
      var chapter = await _loadChapter(
        index,
        spec,
        () => !mounted || generation != _generation,
      );
      if (!mounted || generation != _generation) return;
      final currentSpec = widget.chapter.layout.spec;
      if (chapter.layout.spec == currentSpec &&
          !chapter.layout.spec.sameVisual(currentSpec)) {
        chapter = chapter.withLayout(
          chapter.layout.withVisualSpec(currentSpec),
        );
      }
      final before = position;
      final oldStart = before?.start ?? 0;
      setState(() {
        _pending.remove(index);
        _chapters[index] = chapter;
        // Keep two neighbours plus enough short chapters to fill the viewport.
        if (before != null) {
          final end =
              chapterStart(before.index) +
              before.scroll +
              widget.controller.position.viewportDimension * 3;
          final remove = _indices
              .where(
                (i) =>
                    i < before.index - 2 ||
                    i > before.index + 2 && chapterStart(i) > end,
              )
              .toList();
          for (final i in remove) {
            _chapters.remove(i);
          }
        }
      });
      final delta = before == null ? 0 : chapterStart(before.index) - oldStart;
      _correctBy(delta.toDouble());
      _schedulePosition();
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _pending.remove(index);
        _errors.add(index);
      });
    } finally {
      if (!pending.isCompleted) pending.complete();
    }
  }

  Widget _boundary(int index) {
    if (index < 0 || index >= widget.chapterCount) {
      return Center(child: Text(index < 0 ? '全书开始' : '全书完'));
    }
    if (_pending.containsKey(index)) {
      return const Center(
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return Center(
      child: TextButton(
        onPressed: () {
          _errors.remove(index);
          unawaited(_load(index));
        },
        child: Text(_errors.contains(index) ? '章节加载失败，点击重试' : '加载相邻章节'),
      ),
    );
  }

  Widget _buildRow(
    ({int index, ReaderContentBlock? block, double height}) row,
    ReaderLayoutSpec spec,
  ) {
    if (row.height == 0) return const SizedBox.shrink();
    if (row.block case final block?) {
      return Padding(
        padding: EdgeInsets.only(bottom: spec.spacingAfter(block)),
        child: widget.blockBuilder(
          row.index,
          _chapters[row.index]!.layout,
          block,
        ),
      );
    }
    if (row.height == spec.verticalPadding) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: spec.verticalPadding),
      child: ReaderJoinedChapterEnd(
        key: ValueKey('reader-chapter-divider-${row.index}'),
        index: row.index,
        ideas: _chapters[row.index]!.ideas,
        onComments: () =>
            widget.onChapterComments?.call(row.index, _chapters[row.index]!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final indices = _indices;
    final spec = widget.chapter.layout.spec;
    final chapters = {
      for (final index in indices) index: _rows(index, _chapters[index]!),
    };
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 && notification.dragDetails != null) {
          widget.onDragStart();
        }
        return false;
      },
      child: Stack(
        children: [
          CustomScrollView(
            key: const ValueKey('reader-joined-paragraph-list'),
            controller: widget.controller,
            slivers: [
              ReaderScrollAnchor(
                takeCorrection: _takeCorrection,
                hasPendingCorrection: _pendingCorrection != 0,
                sliver: SliverPadding(
                  padding: EdgeInsets.symmetric(
                    horizontal: spec.horizontalPadding,
                  ),
                  // Keep row offsets chapter-local. Prepending must not change
                  // the floating-point additions used to paint existing rows.
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      for (final entry in chapters.entries)
                        SliverVariedExtentList(
                          key: ValueKey(entry.key),
                          itemExtentBuilder: (i, _) => entry.value[i].height,
                          delegate: _MeasuredChapterDelegate(
                            (context, i) => _buildRow(entry.value[i], spec),
                            childCount: entry.value.length,
                            extent: _height(_chapters[entry.key]!),
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: _dividerHeight,
                          child: _boundary(indices.last + 1),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_errors.contains(indices.first - 1) ||
              _pending.containsKey(indices.first - 1))
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: _dividerHeight,
              child: _boundary(indices.first - 1),
            ),
        ],
      ),
    );
  }
}

// Exact bounds are essential when prepending chapters or restoring a distant
// position. Flutter's default delegate extrapolates from only visible rows.
class _MeasuredChapterDelegate extends SliverChildBuilderDelegate {
  _MeasuredChapterDelegate(
    super.builder, {
    required super.childCount,
    required this.extent,
  });
  final double extent;
  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}
