import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/material.dart';

import '../../services/app_theme.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_underline_store.dart';
import 'reader_bookmark_ribbon.dart';
import 'reader_chapter_layout.dart';
import 'reader_page_curl.dart';
import 'reader_page_ripple.dart';
import 'reader_turn_motion.dart';
import 'reader_illustration.dart';
import 'reader_text_selection.dart';
import 'reader_theme.dart';

/// The lower-numbered sheet moves across the next sheet, in both directions.
/// Clip the latter at the seam and undo its PageView translation so the
/// revealed text remains stationary. Shadow width is in physical pixels.
class _RevealedPage extends StatelessWidget {
  const _RevealedPage({required this.offset, required this.child});

  final double offset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = 30 / MediaQuery.devicePixelRatioOf(context);
    final strength = (offset / width).clamp(0.0, 1.0);
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Transform.translate(offset: Offset(-offset, 0), child: child),
          if (offset > 0)
            Positioned(
              left: 0,
              width: width,
              top: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    stops: const [0, .38, 1],
                    colors: [
                      Color.fromRGBO(0, 0, 0, .32 * strength),
                      Color.fromRGBO(0, 0, 0, .10 * strength),
                      const Color(0x00000000),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Full-page and chapter transitions use the same coordinates as PageView.
class ReaderHorizontalSheets extends StatelessWidget {
  const ReaderHorizontalSheets({
    super.key,
    required this.left,
    required this.right,
    required this.fraction,
    required this.cover,
    this.background,
  });

  final Widget left;
  final Widget right;
  final Widget? background;
  final double fraction;
  final bool cover;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final seam = (1 - fraction) * width;
      return Stack(
        fit: StackFit.expand,
        children: [
          ?background,
          Transform.translate(
            offset: Offset(-fraction * width, 0),
            child: left,
          ),
          Transform.translate(
            offset: Offset(seam, 0),
            child: cover ? _RevealedPage(offset: seam, child: right) : right,
          ),
        ],
      );
    },
  );
}

/// Snapshot of header/footer metadata captured for an outgoing chapter page.
class ReaderPageChromeSnapshot {
  final String chapterTitle;
  final int chapterIndex;
  final int chapterCount;
  final int? pageIndex;
  final int? pageCount;
  final double progress;

  const ReaderPageChromeSnapshot({
    required this.chapterTitle,
    required this.chapterIndex,
    required this.chapterCount,
    this.pageIndex,
    this.pageCount,
    required this.progress,
  });
}

/// Active page-turn animation state published to a full-screen host overlay so
/// header, footer and safe-area margins animate together with the prose body.
sealed class ReaderFullPageTurnState {
  const ReaderFullPageTurnState();
}

class ReaderFullPageCurlTurn extends ReaderFullPageTurnState {
  final ReaderPageTurnStyle style;
  final ReaderChapterLayout layout;
  final int fromIndex;
  final int toIndex;
  final bool forward;
  final Animation<double> animation;
  final double originY;
  final Object turnKey;
  final VoidCallback? onShaderReady;

  const ReaderFullPageCurlTurn({
    required this.style,
    required this.layout,
    required this.fromIndex,
    required this.toIndex,
    required this.forward,
    required this.animation,
    required this.originY,
    required this.turnKey,
    this.onShaderReady,
  });

  @override
  bool operator ==(Object other) =>
      other is ReaderFullPageCurlTurn &&
      style == other.style &&
      identical(layout, other.layout) &&
      fromIndex == other.fromIndex &&
      toIndex == other.toIndex &&
      forward == other.forward &&
      identical(animation, other.animation) &&
      originY == other.originY &&
      identical(turnKey, other.turnKey);

  @override
  int get hashCode => Object.hash(
    style,
    identityHashCode(layout),
    fromIndex,
    toIndex,
    forward,
    identityHashCode(animation),
    originY,
    identityHashCode(turnKey),
  );
}

class ReaderFullPageScrollTurn extends ReaderFullPageTurnState {
  final ReaderPageTurnStyle style;
  final ReaderChapterLayout layout;
  final int leftIndex;
  final int rightIndex;
  final ValueListenable<double> fraction;

  const ReaderFullPageScrollTurn({
    required this.style,
    required this.layout,
    required this.leftIndex,
    required this.rightIndex,
    required this.fraction,
  });

  @override
  bool operator ==(Object other) =>
      other is ReaderFullPageScrollTurn &&
      style == other.style &&
      identical(layout, other.layout) &&
      leftIndex == other.leftIndex &&
      rightIndex == other.rightIndex &&
      identical(fraction, other.fraction);

  @override
  int get hashCode => Object.hash(
    style,
    identityHashCode(layout),
    leftIndex,
    rightIndex,
    identityHashCode(fraction),
  );
}

class ReaderFullPageChapterTurn extends ReaderFullPageTurnState {
  final ReaderPageTurnStyle style;
  final ReaderChapterTurn turn;
  final ReaderChapterLayout layout;
  final int incomingIndex;
  final bool forward;
  final Animation<double> animation;
  final VoidCallback? onShaderReady;

  const ReaderFullPageChapterTurn({
    required this.style,
    required this.turn,
    required this.layout,
    required this.incomingIndex,
    required this.forward,
    required this.animation,
    this.onShaderReady,
  });

  @override
  bool operator ==(Object other) =>
      other is ReaderFullPageChapterTurn &&
      style == other.style &&
      identical(turn, other.turn) &&
      identical(layout, other.layout) &&
      incomingIndex == other.incomingIndex &&
      forward == other.forward &&
      identical(animation, other.animation);

  @override
  int get hashCode => Object.hash(
    style,
    identityHashCode(turn),
    identityHashCode(layout),
    incomingIndex,
    forward,
    identityHashCode(animation),
  );
}

/// Bridges [ReaderPagedView]'s active turn state to an ancestor full-page
/// overlay without triggering notifications during build/layout callbacks.
class ReaderFullPageTurnController extends ChangeNotifier {
  Object? _owner;
  ReaderFullPageTurnState? _state;
  bool _pendingNotify = false;
  bool _disposed = false;

  ReaderFullPageTurnState? get state => _state;

  void update(Object owner, ReaderFullPageTurnState? next) {
    if (_disposed) return;
    _owner = owner;
    if (_state == next) return;
    _state = next;
    _notifySafely();
  }

  void clear(Object owner) {
    if (_disposed || !identical(_owner, owner)) return;
    _owner = null;
    if (_state == null) return;
    _state = null;
    _notifySafely();
  }

  void _notifySafely() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (_pendingNotify) return;
      _pendingNotify = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingNotify = false;
        if (_disposed) return;
        notifyListeners();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// One chapter boundary, animated instead of swapped.
///
/// Between chapters the reader rebuilds the whole pagination, so there is no
/// PageView transition to ride on: the surface used to jump straight from the
/// last page of one chapter to the first page of the next. The host captures
/// the page that was on screen here, and the view slides it away while the
/// incoming page (whatever the rebuilt pagination now shows) slides in.
class ReaderChapterTurn {
  /// `1` turns forward, `-1` turns backward.
  final int direction;

  /// The page on screen when the turn started.
  final ReaderTextPage page;
  final ReaderLayoutSpec spec;
  final bool bookmarked;
  final Color? bookmarkColor;
  final double rippleOriginY;
  final ReaderPageChromeSnapshot? chrome;

  /// Accepted turns survive the old pager's disposal. The host may
  /// append taps while the neighbouring chapter is loading; the new pager
  /// takes a copy on mount and drains it after the boundary overlay settles.
  final List<int> queuedDirections;

  const ReaderChapterTurn({
    required this.direction,
    required this.page,
    required this.spec,
    this.bookmarked = false,
    this.bookmarkColor,
    this.rippleOriginY = 0.5,
    this.chrome,
    this.queuedDirections = const [],
  });
}

class ReaderPagedView extends StatefulWidget {
  final ReaderChapterLayout layout;
  final int pageIndex;
  final bool hasPreviousChapter;
  final bool hasNextChapter;
  final ValueChanged<int> onPageChanged;
  final Future<void> Function(int) onBoundary;
  final VoidCallback onDragStart;
  final VoidCallback? onTurnStart;
  final ReaderImageProviderFactory? imageProviderFactory;

  /// Long-press target for a text paragraph (复制 / 从本段听 / 划线). The offset is
  /// the touch point in global coordinates, for anchoring the action bar.
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;

  /// 官方的不抬手拖动: moves and release while the finger stays down after a
  /// long press. Global coordinates.
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;

  /// Selection plumbing: the shared scope (palette + hit-test registry), the
  /// live selection, and the chapter's saved range underlines. Handles are
  /// floated by the reader page above the whole content, so the paged view
  /// only needs to paint marks and register geometry.
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;

  /// The sentence being narrated, in chapter display-text coordinates.
  final (int, int)? narrationRange;

  /// Page-turn animation; see [ReaderPageTurnStyle].
  final ReaderPageTurnStyle turnStyle;

  /// Auto-read preview distance in logical pixels for the current page.
  ///
  /// The host owns this notifier and resets it after committing a page.
  final ValueListenable<double>? autoReadProgress;

  /// First page of the adjacent chapter, supplied by the host so the last page
  /// can show the same preview surface before crossing a chapter boundary.
  final ReaderTextPage? autoReadNextPage;
  final ReaderLayoutSpec? autoReadNextSpec;

  /// Seam color for the top-down auto-read preview. Null follows the theme.
  final Color? autoReadAccentColor;

  /// Paints the complete text-free background of an animated page surface.
  ///
  /// The returned widget must fill its constraints and include the normal base
  /// color, custom image/overlay, and any texture. Both manual turns and
  /// auto-read previews need an opaque sheet to mask text underneath it.
  final WidgetBuilder? pageBackgroundBuilder;

  /// 滑动直翻：开启后 PageView 不跟随手指（无翻页过渡预览/动画），改为检测
  /// 水平滑动越过阈值时直接翻页（见 [_wrapSwipe]）。仅分页模式有意义。
  final bool instantSwipe;

  final Color backgroundColor;

  /// Saved marks belong to page surfaces, including their animated copies.
  final Set<int> bookmarkedPages;
  final Color? bookmarkColor;

  /// Optional stop after the final chapter only. Between chapters, turning
  /// past the last/first text page requests the next/previous chapter directly.
  // Note: .agents/notes/implemented/bug-fix/2026-10-15-reader-chapter-turn.md
  final Widget? endPage;
  final VoidCallback? onBookEnd;

  /// Non-null while a chapter boundary is being animated; see
  /// [ReaderChapterTurn]. The host sets it when it starts loading the
  /// neighbouring chapter and clears it from [onChapterTurnCompleted].
  final ReaderChapterTurn? chapterTurn;
  final ValueChanged<ReaderChapterTurn>? onChapterTurnCompleted;

  /// When provided, page-turn transitions (curl, cover, slide, shader and
  /// chapter boundaries) are published here so the host can paint them across
  /// the entire reader surface (including header, footer and safe-area insets).
  final ReaderFullPageTurnController? fullPageTurnController;

  const ReaderPagedView({
    super.key,
    required this.layout,
    required this.pageIndex,
    required this.hasPreviousChapter,
    required this.hasNextChapter,
    required this.onPageChanged,
    required this.onBoundary,
    required this.onDragStart,
    this.onTurnStart,
    required this.turnStyle,
    this.autoReadProgress,
    this.autoReadNextPage,
    this.autoReadNextSpec,
    this.autoReadAccentColor,
    this.pageBackgroundBuilder,
    this.instantSwipe = false,
    required this.backgroundColor,
    this.bookmarkedPages = const {},
    this.bookmarkColor,
    this.endPage,
    this.onBookEnd,
    this.chapterTurn,
    this.onChapterTurnCompleted,
    this.fullPageTurnController,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.narrationRange,
  });

  @override
  State<ReaderPagedView> createState() => ReaderPagedViewState();
}

/// One in-chapter curl turn: the pages the peel travels between. The
/// progress lives on [_curlAnimation] (animated turns) or is written to it
/// directly (drag turns), and the overlay reads it as-is.
class _CurlTurn {
  final int direction;
  final int fromIndex;
  final int toIndex;

  const _CurlTurn({
    required this.direction,
    required this.fromIndex,
    required this.toIndex,
  });
}

class _QueuedPageTurn {
  final int direction;
  final bool animate;

  const _QueuedPageTurn(this.direction, {required this.animate});
}

class ReaderPagedViewState extends State<ReaderPagedView>
    with TickerProviderStateMixin {
  late PageController _controller = _newController();
  final Object _fullPageTurnOwner = Object();
  final ValueNotifier<double> _scrollTurnFraction = ValueNotifier<double>(0);
  bool _turning = false;
  bool _boundaryPending = false;
  double _swipeStartDx = 0;
  double _swipeLastDx = 0;
  Drag? _pageDrag;
  // PageView reports midpoint crossings, including those later cancelled.
  // Publish just the committed destination once the user finishes the turn.
  int? _scrollFrom;
  // Only chapter loading can defer input. In-page turns are interruptible.
  static const _maxQueuedTurns = 3;
  final List<_QueuedPageTurn> _queuedTurns = [];
  int _queuedTurnGeneration = 0;
  bool _queuedDrainScheduled = false;
  int _turnEpoch = 0;
  int? _activePageTurnTarget;

  late bool _motionDisabled;
  bool _motionChapterCompletionScheduled = false;
  bool _rippleChapterInvalidated = false;
  double _rippleOriginY = 0.5;

  /// Preserve the touch height when the host rebuilds for another chapter.
  double get rippleOriginY => _rippleOriginY;

  List<int> get pendingTurnDirections => [
    for (final turn in _queuedTurns) turn.direction,
  ];

  bool get awaitingChapter => _boundaryPending;

  bool get _isEink =>
      einkModeNotifier.value ||
      widget.layout.spec.preferences.themePreset == ReaderThemePreset.eink;

  ReaderPageTurnStyle get _effectiveTurnStyle =>
      _motionDisabled ? ReaderPageTurnStyle.none : widget.turnStyle;

  // Explicit "none" still recognises a retreat. E-ink and the independent
  // instant-swipe preference retain their existing distance threshold.
  bool get _instantSwipe => _isEink || widget.instantSwipe;

  ReaderPageTurnStyle _turnStyleFor({required bool animate}) =>
      animate ? _effectiveTurnStyle : ReaderPageTurnStyle.none;

  bool get _usesOverlayTurn =>
      _effectiveTurnStyle == ReaderPageTurnStyle.curl ||
      _effectiveTurnStyle.usesPageShader;

  Duration _remainingDuration(double fraction) => Duration(
    microseconds:
        (readerTurnDuration.inMicroseconds * fraction.abs().clamp(0, 1))
            .round(),
  );

  Completer<void>? _rippleReady;

  void _releaseRippleWaiter() {
    final ready = _rippleReady;
    _rippleReady = null;
    if (ready != null && !ready.isCompleted) ready.complete();
  }

  void _warmRipple() {
    if (!_effectiveTurnStyle.usesPageShader) return;
    unawaited(
      ReaderPageRipple.preload(_effectiveTurnStyle).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          debugPrint('Reader water ripple warmup: $error');
        },
      ),
    );
  }

  bool get _followsFinger =>
      !_instantSwipe &&
      (_effectiveTurnStyle == ReaderPageTurnStyle.slide ||
          _effectiveTurnStyle == ReaderPageTurnStyle.cover);

  /// Chapter data is already committed when this overlay starts.
  late final AnimationController _chapterTurnAnimation;
  ReaderChapterTurn? _chapterTurnAnimationTurn;
  ReaderChapterTurn? _completedChapterTurn;
  bool _chapterTurnOverlayActive = false;

  /// Curl and shader overlays advance linearly after finger release.
  late final AnimationController _curlAnimation;
  _CurlTurn? _curlTurn;
  int? _pointer;
  bool _dragging = false;
  ReaderTurnDrag? _turnDrag;
  double _startPage = 0;
  late DragStartDetails _dragStart;
  bool _atEdge = false;

  bool get _animatesChapterTurn =>
      widget.chapterTurn != null &&
      !(_effectiveTurnStyle.usesPageShader && _rippleChapterInvalidated) &&
      _effectiveTurnStyle != ReaderPageTurnStyle.none;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _motionDisabled =
        _isEink ||
        widget.instantSwipe ||
        widget.turnStyle == ReaderPageTurnStyle.none;
    einkModeNotifier.addListener(_onMotionPolicyChanged);
    _chapterTurnAnimation = AnimationController(
      vsync: this,
      duration: readerTurnDuration,
      // A page turn is an explicit user action, not a decorative animation.
      // `AnimationBehavior.normal` would shrink it to 5% under the system
      // "remove animations" setting, which looks like a hard cut.
      animationBehavior: AnimationBehavior.preserve,
    )..addStatusListener(_onChapterTurnStatus);
    _curlAnimation = AnimationController(
      vsync: this,
      duration: readerTurnDuration,
      animationBehavior: AnimationBehavior.preserve,
    )..addStatusListener(_onCurlStatus);
    _restoreChapterQueue();
    _chapterTurnOverlayActive = widget.chapterTurn != null;

    // The chapter load swaps the whole content subtree, so a boundary turn
    // usually arrives as a fresh mount and never reaches didUpdateWidget.
    if (_animatesChapterTurn && !_effectiveTurnStyle.usesPageShader) {
      _startChapterTurnAnimation(widget.chapterTurn!);
    } else if (widget.chapterTurn != null) {
      final turn = widget.chapterTurn!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            identical(widget.chapterTurn, turn) &&
            !_animatesChapterTurn) {
          _completeChapterTurn(turn);
        }
      });
    }
    _syncFullPageTurn();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Resolve inherited motion policy before any warmup/capture can start.
    _onMotionPolicyChanged();
    _warmRipple();
  }

  void _restoreChapterQueue() {
    for (final direction in widget.chapterTurn?.queuedDirections ?? <int>[]) {
      _queueTurn(direction);
    }
  }

  void _onChapterTurnStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final turn = _chapterTurnAnimationTurn;
    if (turn != null && identical(widget.chapterTurn, turn)) {
      _completeChapterTurn(turn);
    }
  }

  void _startChapterTurnAnimation(ReaderChapterTurn turn, {double from = 0}) {
    if (identical(_completedChapterTurn, turn)) return;
    _chapterTurnOverlayActive = true;
    _chapterTurnAnimation.value = from;
    _chapterTurnAnimationTurn = turn;
    _syncFullPageTurn();
    _chapterTurnAnimation.animateTo(1, curve: Curves.linear);
  }

  void _completeChapterTurn(ReaderChapterTurn turn) {
    if (!mounted ||
        !identical(widget.chapterTurn, turn) ||
        identical(_completedChapterTurn, turn)) {
      return;
    }
    _completedChapterTurn = turn;
    _chapterTurnOverlayActive = false;
    _chapterTurnAnimationTurn = null;
    setState(() {});
    _syncFullPageTurn();
    widget.onChapterTurnCompleted?.call(turn);
    // A host may clear the outgoing page later, or omit the callback.
    _drainQueuedTurns();
  }

  /// Ends an animated curl turn. The status listener runs before the
  /// `forward`/`animateTo` future completes, so by the time [turnPage]
  /// resumes the pager has already jumped and the overlay is gone.
  void _onCurlStatus(AnimationStatus status) {
    final turn = _curlTurn;
    if (turn == null || _dragging) return;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      // animateTo(0) can report completed. The release decision owns the
      // destination even if a new pointer interrupts a cancellation.
      _finishCurlTurn(turn);
    }
  }

  void _finishCurlTurn(_CurlTurn turn) {
    if (!mounted || !identical(turn, _curlTurn) || _dragging) return;
    if (_activePageTurnTarget == turn.toIndex) {
      _controller.jumpToPage(turn.toIndex);
    }
    // The status listener and awaiting caller can both reach here. Only
    // the owner of this exact turn may release its textures and advance.
    _curlTurn = null;
    _releaseRippleWaiter();
    _turning = false;
    _activePageTurnTarget = null;
    setState(() {});
    _syncFullPageTurn();
    _drainQueuedTurns();
  }

  void _onControllerChanged() {
    _syncFullPageTurn();
  }

  void _replaceController() {
    _controller.removeListener(_onControllerChanged);
    final oldController = _controller;
    _controller = _newController();
    _controller.addListener(_onControllerChanged);
    oldController.dispose();
  }

  void _syncFullPageTurn() {
    final host = widget.fullPageTurnController;
    if (host == null || !mounted) return;
    final chapterTurn = widget.chapterTurn;
    if (chapterTurn != null &&
        _chapterTurnOverlayActive &&
        _animatesChapterTurn &&
        widget.layout.pages.isNotEmpty) {
      final incomingIndex = widget.pageIndex.clamp(
        0,
        widget.layout.pages.length - 1,
      );
      host.update(
        _fullPageTurnOwner,
        ReaderFullPageChapterTurn(
          style: _effectiveTurnStyle,
          turn: chapterTurn,
          layout: widget.layout,
          incomingIndex: incomingIndex,
          forward: chapterTurn.direction >= 0,
          animation: _chapterTurnAnimation,
          onShaderReady: _effectiveTurnStyle.usesPageShader
              ? () {
                  if (mounted && identical(widget.chapterTurn, chapterTurn)) {
                    _startChapterTurnAnimation(
                      chapterTurn,
                      from: _chapterTurnAnimation.value,
                    );
                  }
                }
              : null,
        ),
      );
      return;
    }
    final curl = _curlTurn;
    if (curl != null) {
      final ready = _rippleReady;
      host.update(
        _fullPageTurnOwner,
        ReaderFullPageCurlTurn(
          style: _effectiveTurnStyle,
          layout: widget.layout,
          fromIndex: curl.fromIndex,
          toIndex: curl.toIndex,
          forward: curl.direction >= 0,
          animation: _curlAnimation,
          originY: _rippleOriginY,
          turnKey: curl,
          onShaderReady: _effectiveTurnStyle.usesPageShader
              ? () {
                  if (ready != null && !ready.isCompleted) ready.complete();
                }
              : null,
        ),
      );
      return;
    }
    if ((_effectiveTurnStyle == ReaderPageTurnStyle.slide ||
            _effectiveTurnStyle == ReaderPageTurnStyle.cover) &&
        _itemCount > 1) {
      final current = _attachedPage;
      if (current != null) {
        final clamped = current.clamp(0.0, (_itemCount - 1).toDouble());
        final floor = clamped.floor();
        final ceil = clamped.ceil();
        final fraction = clamped - floor;
        if (floor != ceil && fraction > 0.0005 && fraction < 0.9995) {
          _scrollTurnFraction.value = fraction;
          host.update(
            _fullPageTurnOwner,
            ReaderFullPageScrollTurn(
              style: _effectiveTurnStyle,
              layout: widget.layout,
              leftIndex: floor,
              rightIndex: ceil,
              fraction: _scrollTurnFraction,
            ),
          );
          return;
        }
      }
    }
    host.update(_fullPageTurnOwner, null);
  }

  void _onMotionPolicyChanged() {
    final disabled =
        effectiveReaderTurnStyle(
          context,
          style: widget.turnStyle,
          eink: _isEink,
          instantSwipe: widget.instantSwipe,
        ) ==
        ReaderPageTurnStyle.none;
    if (!mounted || disabled == _motionDisabled) return;
    _motionDisabled = disabled;
    // Switching gesture wrappers remounts PageView. Reattach at the committed
    // page instead of the controller's original initialPage (keepPage is false).
    _cancelPageDrag();
    _replaceController();

    if (disabled) {
      _cancelPageDrag();
      _queuedTurnGeneration++;
      _queuedTurns.clear();
      _queuedDrainScheduled = false;
      _pointer = null;
      _curlTurn = null;
      _releaseRippleWaiter();
      _turning = false;
      _curlAnimation.stop(canceled: true);
      _curlAnimation.value = 0;
      _chapterTurnAnimation.stop(canceled: true);
      _chapterTurnAnimation.value = 0;
      _chapterTurnAnimationTurn = null;
      _chapterTurnOverlayActive = false;
      if (_controller.hasClients) {
        final committed = widget.pageIndex.clamp(0, _itemCount - 1);
        _controller.jumpToPage(committed);
      }
      setState(() {});
      _syncFullPageTurn();
      if (widget.chapterTurn != null) {
        _completeChapterTurnWithoutMotion();
      }
      return;
    }

    setState(() {});
    _syncFullPageTurn();
    _warmRipple();
    if (widget.chapterTurn != null &&
        !_chapterTurnAnimation.isAnimating &&
        !_effectiveTurnStyle.usesPageShader) {
      _startChapterTurnAnimation(
        widget.chapterTurn!,
        from: _chapterTurnAnimation.value,
      );
    }
  }

  void _completeChapterTurnWithoutMotion() {
    if (_motionChapterCompletionScheduled) return;
    final turn = widget.chapterTurn;
    if (turn == null) return;
    _motionChapterCompletionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _motionChapterCompletionScheduled = false;
      if (mounted && _motionDisabled && identical(widget.chapterTurn, turn)) {
        _completeChapterTurn(turn);
      }
    });
  }

  /// The controller can be briefly attached to two PageViews during a
  /// chapter-cross rebuild (the old pager unmounts while the new one
  /// mounts). [ScrollController.position] and [PageController.page] assert
  /// a single client, so every read below goes through [positions].
  ScrollPosition? get _attachedPosition {
    for (final position in _controller.positions) {
      if (position.haveDimensions) return position;
    }
    return _controller.positions.firstOrNull;
  }

  double? get _attachedPage {
    final position = _attachedPosition;
    if (position == null || !position.haveDimensions) return null;
    return position.pixels / position.viewportDimension;
  }

  double get _viewportWidth {
    final width = _attachedPosition?.viewportDimension ?? 0;
    return width > 0 ? width : 1;
  }

  /// True while a tap/drag/curl/boundary turn is still committing. The host
  /// must not replace the layout under an in-flight PageView animation.
  bool get isTurning =>
      _turning ||
      (_effectiveTurnStyle.usesPageShader &&
          _animatesChapterTurn &&
          _chapterTurnOverlayActive) ||
      _boundaryPending ||
      _pageDrag != null ||
      _queuedTurns.isNotEmpty ||
      _queuedDrainScheduled ||
      _dragging ||
      (_attachedPosition?.isScrollingNotifier.value ?? false) ||
      _chapterTurnAnimation.isAnimating ||
      _curlAnimation.isAnimating;

  bool get _hasEndPage => !widget.hasNextChapter && widget.endPage != null;
  int get _itemCount => widget.layout.pages.length + (_hasEndPage ? 1 : 0);

  bool get isAtEndPage =>
      _controller.hasClients &&
      (_attachedPage ?? _controller.initialPage.toDouble()) >=
          widget.layout.pages.length - .01;

  /// The page the viewport is parked on, or null before the first layout.
  /// Exposed so the host can verify a follow jump landed where it asked.
  int? get currentPage => _attachedPage?.round();

  PageController _newController() =>
      PageController(initialPage: widget.pageIndex, keepPage: false);

  @override
  void didUpdateWidget(covariant ReaderPagedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.fullPageTurnController,
      widget.fullPageTurnController,
    )) {
      oldWidget.fullPageTurnController?.clear(_fullPageTurnOwner);
    }
    _onMotionPolicyChanged();
    if (!identical(oldWidget.chapterTurn, widget.chapterTurn)) {
      _rippleChapterInvalidated = false;
      _chapterTurnAnimation.stop(canceled: true);
      _chapterTurnAnimation.value = 0;
      _chapterTurnAnimationTurn = null;
      _chapterTurnOverlayActive = widget.chapterTurn != null;
    }
    if (_effectiveTurnStyle.usesPageShader &&
        widget.chapterTurn != null &&
        identical(oldWidget.chapterTurn, widget.chapterTurn) &&
        !identical(oldWidget.layout, widget.layout)) {
      // A viewport/font/comment reflow replaces the captured target. Reveal
      // the correctly laid-out live page immediately, without flashing a
      // recaptured outgoing page or stretching an obsolete texture.
      _rippleChapterInvalidated = true;
      _chapterTurnAnimation.stop(canceled: true);
      final turn = widget.chapterTurn!;
      _chapterTurnAnimationTurn = null;
      _chapterTurnOverlayActive = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(widget.chapterTurn, turn)) {
          _completeChapterTurn(turn);
        }
      });
    }
    if (!identical(oldWidget.layout, widget.layout) ||
        oldWidget.hasPreviousChapter != widget.hasPreviousChapter ||
        oldWidget.hasNextChapter != widget.hasNextChapter ||
        (oldWidget.endPage == null) != (widget.endPage == null) ||
        oldWidget.turnStyle != widget.turnStyle ||
        oldWidget.instantSwipe != widget.instantSwipe) {
      final retainedTurns =
          widget.chapterTurn != null &&
              identical(oldWidget.chapterTurn, widget.chapterTurn)
          ? List<_QueuedPageTurn>.of(_queuedTurns)
          : const <_QueuedPageTurn>[];
      _cancelPageDrag();
      _turning = false;
      _boundaryPending = false;
      _queuedTurnGeneration++;
      _queuedTurns.clear();
      _queuedTurns.addAll(retainedTurns);
      _queuedDrainScheduled = false;
      _pointer = null;
      // A chapter rebuild invalidates the curl overlay's pages.
      _curlTurn = null;
      _releaseRippleWaiter();
      _curlAnimation.reset();
      _replaceController();
      _warmRipple();
      if (!identical(oldWidget.chapterTurn, widget.chapterTurn)) {
        _restoreChapterQueue();
      }
    }

    // Start the boundary slide as soon as the host hands over the outgoing
    // page. The destination is already mounted below the overlay.
    if (_animatesChapterTurn &&
        !_effectiveTurnStyle.usesPageShader &&
        widget.chapterTurn != null &&
        (oldWidget.chapterTurn == null ||
            !identical(oldWidget.chapterTurn, widget.chapterTurn) ||
            oldWidget.turnStyle != widget.turnStyle)) {
      _startChapterTurnAnimation(widget.chapterTurn!);
    } else if (widget.chapterTurn == null) {
      _chapterTurnAnimation.value = 0;
      _chapterTurnAnimationTurn = null;
      _chapterTurnOverlayActive = false;
      if (oldWidget.chapterTurn != null) _drainQueuedTurns();
    } else if (!_animatesChapterTurn &&
        widget.chapterTurn != null &&
        (oldWidget.chapterTurn == null ||
            !identical(oldWidget.chapterTurn, widget.chapterTurn) ||
            oldWidget.turnStyle != widget.turnStyle)) {
      // turnStyle is `none`: nothing is painted, so the host must not wait.
      final turn = widget.chapterTurn!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            identical(widget.chapterTurn, turn) &&
            !_animatesChapterTurn) {
          _completeChapterTurn(turn);
        }
      });
    }
    _syncFullPageTurn();
  }

  @override
  void dispose() {
    einkModeNotifier.removeListener(_onMotionPolicyChanged);
    _cancelPageDrag();
    _queuedTurnGeneration++;
    _queuedTurns.clear();
    _releaseRippleWaiter();
    widget.fullPageTurnController?.clear(_fullPageTurnOwner);
    _controller.removeListener(_onControllerChanged);
    _scrollTurnFraction.dispose();
    _chapterTurnAnimation.dispose();
    _curlAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  // A new press resolves the previous decision synchronously. In particular,
  // a cancelled drag past halfway must return to its source, even if a shader
  // is still preparing its first pair of textures.
  void _interruptTurn() {
    if (_dragging || !_controller.hasClients) return;
    if (_chapterTurnOverlayActive && widget.chapterTurn != null) {
      _chapterTurnAnimation.stop();
      _completeChapterTurn(widget.chapterTurn!);
    }
    final target = _activePageTurnTarget;
    if (!_turning || target == null) return;
    ++_turnEpoch;
    final turn = _curlTurn;
    if (turn != null) {
      _curlAnimation.stop();
      _curlAnimation.value = target == turn.toIndex ? 1 : 0;
      _finishCurlTurn(turn);
    } else {
      _controller.jumpToPage(target);
      _finishScrollTurn(target);
    }
  }

  void _reportPage(int index) {
    if (index >= widget.layout.pages.length) {
      widget.onBookEnd?.call();
    } else {
      widget.onPageChanged(index);
    }
  }

  void _finishScrollTurn(int target) {
    final from = _scrollFrom;
    _scrollFrom = null;
    _activePageTurnTarget = null;
    _turning = false;
    if (from != null && target != from) _reportPage(target);
    _drainQueuedTurns();
  }

  Future<void> _settleScroll(int target, {Duration? keyDuration}) async {
    final controller = _controller;
    final epoch = ++_turnEpoch;
    _turning = true;
    _activePageTurnTarget = target;
    final remaining = target - (_attachedPage ?? target.toDouble());
    final duration = keyDuration ?? _remainingDuration(remaining);
    if (duration == Duration.zero) {
      controller.jumpToPage(target);
    } else {
      await controller.animateToPage(
        target,
        duration: duration,
        curve: Curves.linear,
      );
    }
    if (mounted && identical(controller, _controller) && epoch == _turnEpoch) {
      _finishScrollTurn(target);
    }
  }

  Future<void> turnPage(
    int direction, {
    bool animate = true,
    bool fromKey = false,
  }) async {
    // A held key can auto-repeat. Ignore repeats while the previous key
    // turn runs, whereas a fresh touch owns the page immediately.
    if (fromKey && isTurning) return;
    final keyDuration = fromKey ? const Duration(milliseconds: 100) : null;
    if (_boundaryPending) {
      if (!_motionDisabled) _queueTurn(direction, animate: animate);
      return;
    }
    if (_dragging || !_controller.hasClients || direction == 0) return;
    _interruptTurn();
    final current = _attachedPage ?? _controller.initialPage.toDouble();
    if ((current - current.round()).abs() > .01) return;
    final target = current.round() + direction.sign;
    if (target < 0 || target >= _itemCount) {
      await _requestBoundary(direction.sign);
      return;
    }
    widget.onTurnStart?.call();
    final style = _turnStyleFor(animate: animate);
    if (style == ReaderPageTurnStyle.none) {
      _controller.jumpToPage(target);
      _drainQueuedTurns();
    } else if (_usesOverlayTurn) {
      _beginOverlay(current.round(), direction.sign);
      await _settleOverlay(1, keyDuration: keyDuration);
    } else {
      _scrollFrom = current.round();
      await _settleScroll(target, keyDuration: keyDuration);
    }
  }

  void _beginOverlay(int from, int direction) {
    _turning = true;
    _curlAnimation.reset();
    _rippleReady = _effectiveTurnStyle.usesPageShader
        ? Completer<void>()
        : null;
    setState(() {
      _curlTurn = _CurlTurn(
        direction: direction,
        fromIndex: from,
        toIndex: from + direction,
      );
    });
    _syncFullPageTurn();
  }

  void _queueTurn(int direction, {bool animate = true}) {
    if (direction == 0) return;
    final normalized = direction.sign;
    if (_queuedTurns.length < _maxQueuedTurns) {
      _queuedTurns.add(_QueuedPageTurn(normalized, animate: animate));
    }
  }

  void _drainQueuedTurns() {
    if (!mounted ||
        _turning ||
        _boundaryPending ||
        _pageDrag != null ||
        _dragging ||
        _chapterTurnOverlayActive ||
        _queuedDrainScheduled ||
        _queuedTurns.isEmpty) {
      return;
    }
    final turn = _queuedTurns.first;
    final generation = _queuedTurnGeneration;
    final controller = _controller;
    _queuedDrainScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _queuedTurnGeneration ||
          !identical(controller, _controller)) {
        return;
      }
      _queuedDrainScheduled = false;
      if (_turning ||
          _chapterTurnOverlayActive ||
          _boundaryPending ||
          _pageDrag != null ||
          _dragging ||
          (_attachedPosition?.isScrollingNotifier.value ?? false)) {
        // A held gesture or the active turn resumes the chapter queue.
        return;
      }
      if (_queuedTurns.isEmpty || !identical(_queuedTurns.first, turn)) {
        _drainQueuedTurns();
        return;
      }
      _queuedTurns.removeAt(0);
      unawaited(turnPage(turn.direction, animate: turn.animate));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _onPointerDown(PointerEvent event) {
    if (_pointer != null || _instantSwipe || _boundaryPending) return;
    _interruptTurn();
    _pointer = event.pointer;
    final height = context.size?.height ?? 0;
    if (height > 0) {
      _rippleOriginY = (event.localPosition.dy / height).clamp(0.0, 1.0);
    }
  }

  /// 听书跟随翻页: lands on the page holding the estimated narration
  /// position. Jumps without animation — the narration keeps moving, an
  /// animated chase would lag behind forever.
  void followProgress(double progress) {
    final pages = widget.layout.pages.length;
    if (pages == 0) return;
    followPage((progress * pages).floor());
  }

  /// 听书跟随翻页（精确）: lands on the page holding [offset].
  ///
  /// [followProgress] can only approximate this: the progress ratio is "read
  /// characters / chapter characters", and page count is not a linear function
  /// of it (titles, illustrations and paragraph spacing make pages hold
  /// different amounts of text), so a proportional jump parks the reader a page
  /// or two away from the sentence being read.
  void followPage(int page) {
    if (_dragging || _turning || _boundaryPending || !_controller.hasClients) {
      return;
    }
    final pages = widget.layout.pages.length;
    if (pages == 0) return;
    final target = page.clamp(0, pages - 1);
    final current = _attachedPage ?? _controller.initialPage.toDouble();
    if ((current - target).abs() < 0.01) return;
    _controller.jumpToPage(target);
  }

  /// User-initiated page jump (progress slider scrubbing). Cancels any in-flight
  /// page turn animation, drag, queued turn, or chapter-turn overlay so the
  /// viewport always lands on [page].
  void jumpToPage(int page) {
    if (_boundaryPending || !_controller.hasClients) return;
    final pages = widget.layout.pages.length;
    if (pages == 0) return;
    final target = page.clamp(0, pages - 1);
    final activeChapterTurn =
        widget.chapterTurn != null &&
        (_chapterTurnOverlayActive || _chapterTurnAnimation.isAnimating);
    final hadActiveInteraction =
        _turning ||
        _curlTurn != null ||
        _pageDrag != null ||
        _queuedTurns.isNotEmpty ||
        _queuedDrainScheduled ||
        _dragging ||
        activeChapterTurn;
    if (hadActiveInteraction) {
      _cancelPageDrag();
      _turning = false;
      _queuedTurnGeneration++;
      _queuedTurns.clear();
      _queuedDrainScheduled = false;
      _pointer = null;
      _curlTurn = null;
      _releaseRippleWaiter();
      _curlAnimation.reset();
      if (activeChapterTurn) {
        _chapterTurnAnimation.stop(canceled: true);
        _completeChapterTurn(widget.chapterTurn!);
      } else {
        setState(() {});
      }
    }
    final scrolling = _attachedPosition?.isScrollingNotifier.value ?? false;
    final current = _attachedPage ?? _controller.initialPage.toDouble();
    if (!hadActiveInteraction &&
        !scrolling &&
        (current - target).abs() < 0.0005) {
      return;
    }
    _controller.jumpToPage(target);
    _syncFullPageTurn();
  }

  /// 把页面寻址到正文字符 [offset] 所在的那一页，供听书跟随使用。
  ///
  /// 这是「寻址」而不是「逐页推进」：offset 就是正在读的那个字，它属于哪一页
  /// 就停在哪一页，前后都允许。此前的「每 tick 最多进一页 / 只跟随前进」都是
  /// 在补偿位置算错；位置准了就该拿掉 —— 拿掉之后，双击跳读跳到很远的一句，
  /// 页面也能一步跟过去。
  ///
  /// [followProgress] 拿时间比例乘页数，隐含「每页字数一样多」，长段落章节里
  /// 会提前翻；这里用排版阶段算出来的真实区间，没有那个假设。
  void followOffset(int offset) {
    if (_dragging || _turning || _boundaryPending || !_controller.hasClients) {
      return;
    }
    final pages = widget.layout.pages;
    if (pages.isEmpty) return;
    final target = widget.layout.pageForOffset(offset);
    if (target < 0 || target >= pages.length) return;
    final current = (_attachedPage ?? _controller.initialPage.toDouble())
        .round()
        .clamp(0, pages.length - 1);
    if (target == current) return;
    // 每 200ms 一次 tick，同一个目标不重复下发，否则 jumpToPage 会连着打断
    // 翻页过程，内容是旧的、页码已经在跳。
    final now = DateTime.now();
    if (_lastFollowTarget == target &&
        _lastFollowAt != null &&
        now.difference(_lastFollowAt!) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastFollowTarget = target;
    _lastFollowAt = now;
    final page = _attachedPage ?? _controller.initialPage.toDouble();
    if ((page - target).abs() < 1) return;
    _controller.jumpToPage(target);
  }

  int? _lastFollowTarget;
  DateTime? _lastFollowAt;

  Future<void> _requestBoundary(int direction) async {
    if (_boundaryPending) return;
    // The final chapter's comments page is a stable stop, with no next chapter
    // to request and no text page to bounce back to.
    if (direction > 0 && _hasEndPage) {
      _drainQueuedTurns();
      return;
    }
    if (direction > 0 ? widget.hasNextChapter : widget.hasPreviousChapter) {
      widget.onTurnStart?.call();
    }
    setState(() => _boundaryPending = true);
    final layout = widget.layout;
    try {
      await widget.onBoundary(direction);
    } finally {
      if (mounted && identical(layout, widget.layout)) {
        // The boundary gesture never moves past the committed page. A host
        // rebuild may still be pending, so widget.pageIndex can be stale.
        setState(() => _boundaryPending = false);
        _drainQueuedTurns();
      }
    }
  }

  void _cancelPageDrag() {
    ++_turnEpoch;
    _activePageTurnTarget = null;
    _dragging = false;
    _turnDrag = null;
    _pageDrag?.cancel();
    _pageDrag = null;
    _scrollFrom = null;
  }

  /// 滑动直翻：把页面内容包一层水平拖拽识别。越过阈值（屏宽 20%）时直接
  /// 翻页，不显示 PageView 的滑动预览/动画。它位于页面内容（PageView 子节点）
  /// 之上，比 PageView 自身的拖拽识别器更深，从而在手势竞技场中获胜。
  Widget _wrapSwipe(Widget child) {
    if (!_instantSwipe) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (details) {
        widget.onDragStart();
        _swipeStartDx = details.globalPosition.dx;
        _swipeLastDx = details.globalPosition.dx;
      },
      onHorizontalDragUpdate: (details) {
        _swipeLastDx = details.globalPosition.dx;
      },
      onHorizontalDragEnd: (_) {
        final delta = _swipeLastDx - _swipeStartDx;
        final threshold = MediaQuery.sizeOf(context).width * 0.2;
        if (delta.abs() > threshold) {
          unawaited(turnPage(delta < 0 ? 1 : -1));
        }
      },
      child: child,
    );
  }

  // Manual turn styles share one recognizer. Only the renderer differs:
  // for slide/cover the PageView tracks the finger, while the other effects
  // draw over a stationary page until the destination is committed.
  Widget _wrapTurnDrag(Widget child) {
    if (_instantSwipe) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) {
        if (_pointer == null || _boundaryPending || _turning) return;
        final page = _attachedPage;
        if (page == null ||
            (_usesOverlayTurn && page.round() >= widget.layout.pages.length)) {
          return;
        }
        _dragging = true;
        // Fractional device pixel ratios can leave a settled page one ULP
        // below an integer. Don't select the preceding pair on the next drag.
        final nearest = page.roundToDouble();
        _startPage = (page - nearest).abs() < .000001 ? nearest : page;
        _turnDrag = null;
        _atEdge = false;
        _dragStart = details;
      },
      onHorizontalDragUpdate: _updateTurnDrag,
      onHorizontalDragEnd: (_) => _endTurnDrag(),
      onHorizontalDragCancel: () => _endTurnDrag(cancel: true),
      child: child,
    );
  }

  void _updateTurnDrag(DragUpdateDetails details) {
    if (!_dragging) return;
    final x = details.localPosition.dx;
    var drag = _turnDrag;
    if (drag == null) {
      final startX = _dragStart.localPosition.dx;
      final delta = startX - x;
      // A lone recognizer can win the arena before Flutter's touch slop.
      if (delta.abs() < 6) return;
      final direction = delta.sign.toInt();
      drag = ReaderTurnDrag(
        startX: startX,
        direction: direction,
        width: _viewportWidth,
      );
      _turnDrag = drag;
      final from = direction > 0 ? _startPage.floor() : _startPage.ceil();
      final target = from + direction;
      widget.onDragStart();
      _atEdge = target < 0 || target >= _itemCount;
      if (!_atEdge) {
        widget.onTurnStart?.call();
        if (_usesOverlayTurn) {
          _beginOverlay(from, direction);
        } else if (_followsFinger) {
          _scrollFrom = from;
          _pageDrag = _attachedPosition!.drag(
            _dragStart,
            () => _pageDrag = null,
          );
        }
      }
    }
    drag.update(x);
    if (_atEdge || _motionDisabled) return;
    if (_followsFinger) {
      final direction = drag.direction;
      final target = _scrollFrom! + direction;
      final page = (_startPage + direction * drag.progress).clamp(
        target - (direction > 0 ? 1 : 0),
        target + (direction < 0 ? 1 : 0),
      );
      final offset = _attachedPosition!.pixels - page * _viewportWidth;
      _pageDrag?.update(
        DragUpdateDetails(
          sourceTimeStamp: details.sourceTimeStamp,
          delta: Offset(offset, 0),
          primaryDelta: offset,
          globalPosition: details.globalPosition,
          localPosition: details.localPosition,
        ),
      );
    } else {
      _curlAnimation.value = drag.progress;
    }
  }

  void _endTurnDrag({bool cancel = false}) {
    if (!_dragging) return;
    _dragging = false;
    final drag = _turnDrag;
    _turnDrag = null;
    if (drag == null || _atEdge) {
      if (!cancel && drag != null && drag.advances && drag.distance > 32) {
        unawaited(_requestBoundary(drag.direction));
      } else {
        _drainQueuedTurns();
      }
      return;
    }
    final direction = drag.direction;
    final complete = !cancel && drag.advances;
    if (_motionDisabled) {
      if (complete) _controller.jumpToPage(_startPage.round() + direction);
    } else if (_followsFinger) {
      // animateToPage/jumpToPage replaces and disposes the drag activity.
      _pageDrag = null;
      unawaited(_settleScroll(_scrollFrom! + (complete ? direction : 0)));
    } else {
      unawaited(_settleOverlay(complete ? 1 : 0));
    }
  }

  Future<void> _settleOverlay(double target, {Duration? keyDuration}) async {
    final turn = _curlTurn!;
    _activePageTurnTarget = target == 1 ? turn.toIndex : turn.fromIndex;
    final ready = _rippleReady;
    // The original page is still on screen until both snapshots exist.
    // A cancelled turn can retire immediately without a late flash of ink.
    if (target == 0 && ready != null && !ready.isCompleted) {
      _finishCurlTurn(turn);
      return;
    }
    if (ready != null) await ready.future;
    if (!mounted || !identical(turn, _curlTurn)) return;
    final duration =
        keyDuration ?? _remainingDuration(target - _curlAnimation.value);
    if (duration == Duration.zero) {
      _finishCurlTurn(turn);
      return;
    }
    try {
      await _curlAnimation
          .animateTo(target, duration: duration, curve: Curves.linear)
          .orCancel;
      _finishCurlTurn(turn);
    } on TickerCanceled {
      // A new pointer, a layout change or disposal retired this turn.
    }
  }

  @override
  Widget build(BuildContext context) {
    final turn = widget.chapterTurn;
    final pager = _wrapTurnDrag(_buildAutoReadPreview(_buildPager()));
    // Keep the pager mounted when overlays appear or disappear, preserving its page.
    // 章节内卷页覆盖层：IgnorePointer，不拦截跟手拖拽；覆盖层内的
    // AnimatedBuilder 只重建卷页子树，不重建整个 PageView。
    final delegateOverlay = widget.fullPageTurnController != null;
    final content = Stack(
      fit: StackFit.expand,
      children: [
        pager,
        if (!delegateOverlay && _curlTurn != null)
          Positioned.fill(child: IgnorePointer(child: _buildCurlOverlay())),
        if (!delegateOverlay &&
            turn != null &&
            _chapterTurnOverlayActive &&
            _animatesChapterTurn)
          Positioned.fill(
            child: IgnorePointer(child: _buildChapterTurnOverlay(turn)),
          ),
      ],
    );
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerUp: (event) {
        if (_pointer == event.pointer) _pointer = null;
      },
      onPointerCancel: (event) {
        if (_pointer != event.pointer) return;
        _pointer = null;
        _endTurnDrag(cancel: true);
      },
      onPointerPanZoomStart: _onPointerDown,
      onPointerPanZoomEnd: (event) {
        if (_pointer == event.pointer) _pointer = null;
      },
      child: ClipRect(child: content),
    );
  }

  Widget _buildAutoReadPreview(Widget current) {
    final progress = widget.autoReadProgress;
    final next = progress == null ? null : _buildAutoReadNextSurface();
    return _AutoReadPreview(
      progress: progress,
      accentColor:
          widget.autoReadAccentColor ?? Theme.of(context).colorScheme.primary,
      current: RepaintBoundary(child: current),
      next: next == null
          ? const SizedBox.shrink()
          : RepaintBoundary(child: next),
      showNext: next != null,
    );
  }

  Widget? _buildAutoReadNextSurface() {
    final pages = widget.layout.pages;
    final current = widget.pageIndex;
    if (current >= 0 && current + 1 < pages.length) {
      final nextIndex = current + 1;
      return _buildPageSurface(
        _buildPageForeground(
          pages[nextIndex],
          widget.layout.spec,
          bookmarked: widget.bookmarkedPages.contains(nextIndex),
        ),
      );
    }
    if (!widget.hasNextChapter && widget.endPage != null) {
      return _buildPageSurface(widget.endPage!);
    }
    final nextPage = widget.autoReadNextPage;
    final nextSpec = widget.autoReadNextSpec;
    if (nextPage != null && nextSpec != null) {
      return _buildPageSurface(
        _buildPageForeground(nextPage, nextSpec, bookmarked: false),
      );
    }
    return null;
  }

  Color get _paperColor => Color.alphaBlend(
    widget.backgroundColor,
    widget.layout.spec.preferences.themePreset.backgroundColor,
  );

  Widget _buildPageBackground() {
    final backgroundBuilder = widget.pageBackgroundBuilder;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: ColoredBox(
            // Image backgrounds make backgroundColor transparent. Keep the
            // sheet opaque even before its cropped image is ready to paint.
            color: _paperColor,
          ),
        ),
        if (backgroundBuilder != null)
          Positioned.fill(
            child: IgnorePointer(child: backgroundBuilder(context)),
          ),
      ],
    );
  }

  Widget _buildPageSurface(Widget content) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned.fill(child: _buildPageBackground()),
      Positioned.fill(child: content),
    ],
  );

  Widget _buildPageForeground(
    ReaderTextPage page,
    ReaderLayoutSpec spec, {
    required bool bookmarked,
    Color? bookmarkColor,
  }) => _withBookmark(
    ReaderPageContent(
      page: page,
      spec: spec,
      imageProviderFactory: widget.imageProviderFactory,
    ),
    bookmarked: bookmarked,
    color: bookmarkColor,
    textInset: spec.horizontalPadding,
  );

  /// 章节内卷页的覆盖层：去页卷到目标页上。
  Widget _buildCurlOverlay() {
    final turn = _curlTurn;
    if (turn == null) return const SizedBox.shrink();
    // Build each page once per turn; animation ticks only move the fold.
    final outgoing = _pageWidget(turn.fromIndex);
    final incoming = _pageWidget(turn.toIndex);
    if (_effectiveTurnStyle.usesPageShader) {
      final ready = _rippleReady;
      return ReaderPageRipple(
        style: _effectiveTurnStyle,
        key: ObjectKey(turn),
        outgoing: outgoing,
        incoming: incoming,
        progress: _curlAnimation,
        forward: turn.direction >= 0,
        originY: _rippleOriginY,
        backgroundColor: _paperColor,
        onReady: () {
          if (ready != null && !ready.isCompleted) ready.complete();
        },
      );
    }
    final outgoingSheet = RepaintBoundary(child: outgoing);
    final incomingSheet = RepaintBoundary(child: incoming);
    return AnimatedBuilder(
      animation: _curlAnimation,
      builder: (context, _) => ReaderPageCurl(
        outgoing: outgoingSheet,
        incoming: incomingSheet,
        progress: _curlAnimation.value,
        originY: _rippleOriginY,
        forward: turn.direction >= 0,
        backgroundColor: widget.backgroundColor,
      ),
    );
  }

  /// 覆盖层里的一页：正文页用无手势的 [ReaderPageContent]，末尾评论页
  /// 直接用 host 的 endPage。
  Widget _pageWidget(int index) {
    final pages = widget.layout.pages;
    if (index >= pages.length) {
      return _buildPageSurface(widget.endPage ?? const SizedBox.shrink());
    }
    return _buildPageSurface(
      _withBookmark(
        ReaderPageContent(
          page: pages[index],
          spec: widget.layout.spec,
          imageProviderFactory: widget.imageProviderFactory,
        ),
        bookmarked: widget.bookmarkedPages.contains(index),
      ),
    );
  }

  Widget _withBookmark(
    Widget child, {
    required bool bookmarked,
    Color? color,
    double? textInset,
  }) {
    if (!bookmarked) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        ReaderBookmarkRibbon(
          key: const ValueKey('reader-bookmark-saved-ribbon'),
          textInset: textInset ?? widget.layout.spec.horizontalPadding,
          color:
              color ??
              widget.bookmarkColor ??
              Theme.of(context).colorScheme.primary,
        ),
      ],
    );
  }

  Widget _buildPager() => Semantics(
    onScrollLeft: () => unawaited(turnPage(1)),
    onScrollRight: () => unawaited(turnPage(-1)),
    child: PageView.builder(
      key: ObjectKey(_controller),
      controller: _controller,
      // Prepare the adjacent text pages before a horizontal turn exposes
      // them. Keep the cache bounded to one viewport on either side.
      allowImplicitScrolling:
          _effectiveTurnStyle == ReaderPageTurnStyle.slide ||
          _effectiveTurnStyle == ReaderPageTurnStyle.cover,
      pageSnapping: false,
      physics: const NeverScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      itemCount: _itemCount,
      onPageChanged: (index) {
        if (_scrollFrom == null) _reportPage(index);
      },
      itemBuilder: (context, index) {
        final page = index;
        if (page >= widget.layout.pages.length) {
          return widget.endPage!;
        }
        Widget content = ReaderPageContent(
          key: ValueKey('reader-text-page-$page'),
          page: widget.layout.pages[page],
          spec: widget.layout.spec,
          imageProviderFactory: widget.imageProviderFactory,
          // Paged mode has to forward this too: without it the inner
          // GestureDetector has a null onLongPress and a long press does
          // nothing at all — which is exactly how 翻页 readers saw it, since
          // scroll mode was the only path that passed it down.
          onParagraphLongPress: widget.onParagraphLongPress,
          onParagraphLongPressMoveUpdate: widget.onParagraphLongPressMoveUpdate,
          onParagraphLongPressEnd: widget.onParagraphLongPressEnd,
          selectionScope: widget.selectionScope,
          selection: widget.selection,
          rangeUnderlines: widget.rangeUnderlines,
          narrationRange: widget.narrationRange,
        );
        content = _withBookmark(
          content,
          bookmarked: widget.bookmarkedPages.contains(page),
        );
        if (_effectiveTurnStyle == ReaderPageTurnStyle.cover) {
          content = AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final offset = page - (_attachedPage ?? page.toDouble());
              return _RevealedPage(
                offset: offset > 0 && offset < 1 ? offset * _viewportWidth : 0,
                child: child!,
              );
            },
            child: RepaintBoundary(child: _buildPageSurface(content)),
          );
        }
        return _wrapSwipe(content);
      },
    ),
  );

  /// Paints the animated chapter boundary: the outgoing page slides away while
  /// the incoming page — whatever the rebuilt pagination now shows — slides in.
  ///
  /// Both pages are painted here instead of by the PageView because the turn
  /// crosses a rebuild: the pager underneath has already been re-created for
  /// the new chapter, so only an overlay can show both chapters at once.
  Widget _buildChapterTurnOverlay(ReaderChapterTurn turn) {
    final layout = widget.layout;
    final pages = layout.pages;
    if (pages.isEmpty) return const SizedBox.shrink();
    final incomingIndex = widget.pageIndex.clamp(0, pages.length - 1);
    final incoming = pages[incomingIndex];
    final outgoingPage = _buildTurnPage(
      turn.page,
      turn.spec,
      bookmarked: turn.bookmarked,
      bookmarkColor: turn.bookmarkColor,
    );
    final incomingPage = _buildTurnPage(
      incoming,
      layout.spec,
      bookmarked: widget.bookmarkedPages.contains(incomingIndex),
    );
    final forward = turn.direction >= 0;
    if (_effectiveTurnStyle.usesPageShader) {
      return ReaderPageRipple(
        style: _effectiveTurnStyle,
        key: ValueKey((turn, layout, incomingIndex, _effectiveTurnStyle)),
        outgoing: outgoingPage,
        incoming: incomingPage,
        progress: _chapterTurnAnimation,
        forward: forward,
        originY: turn.rippleOriginY,
        backgroundColor: _paperColor,
        onReady: () {
          if (mounted && identical(widget.chapterTurn, turn)) {
            // Capturing is asynchronous; the chapter stays busy until ready.
            _startChapterTurnAnimation(turn, from: _chapterTurnAnimation.value);
          }
        },
      );
    }
    if (_effectiveTurnStyle == ReaderPageTurnStyle.curl) {
      return AnimatedBuilder(
        animation: _chapterTurnAnimation,
        builder: (context, _) => ReaderPageCurl(
          outgoing: outgoingPage,
          incoming: incomingPage,
          progress: _chapterTurnAnimation.value,
          originY: turn.rippleOriginY,
          forward: forward,
          backgroundColor: widget.backgroundColor,
        ),
      );
    }
    final cover = _effectiveTurnStyle == ReaderPageTurnStyle.cover;
    final background = cover ? null : _buildPageBackground();
    return AnimatedBuilder(
      animation: _chapterTurnAnimation,
      builder: (context, _) => ReaderHorizontalSheets(
        cover: cover,
        background: background,
        left: forward ? outgoingPage : incomingPage,
        right: forward ? incomingPage : outgoingPage,
        fraction: forward
            ? _chapterTurnAnimation.value
            : 1 - _chapterTurnAnimation.value,
      ),
    );
  }

  Widget _buildTurnPage(
    ReaderTextPage page,
    ReaderLayoutSpec spec, {
    required bool bookmarked,
    Color? bookmarkColor,
  }) {
    final foreground = _buildPageForeground(
      page,
      spec,
      bookmarked: bookmarked,
      bookmarkColor: bookmarkColor,
    );
    // Slide moves adjacent text over one fixed background, like PageView.
    // Cover/curl overlap their sheets, so each needs its own opaque background.
    return _effectiveTurnStyle == ReaderPageTurnStyle.slide
        ? foreground
        : _buildPageSurface(foreground);
  }
}

class _AutoReadPreview extends StatelessWidget {
  final ValueListenable<double>? progress;
  final Color accentColor;
  final Widget current;
  final Widget next;
  final bool showNext;

  const _AutoReadPreview({
    required this.progress,
    required this.accentColor,
    required this.current,
    required this.next,
    required this.showNext,
  });

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress ?? const AlwaysStoppedAnimation<double>(0),
    child: current,
    builder: (context, current) => LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : 0.0;
        final active = progress != null && showNext;
        final progressValue = progress?.value ?? 0;
        final pixels = progressValue.isFinite
            ? progressValue.clamp(0.0, height).toDouble()
            : 0.0;
        final devicePixelRatio = MediaQuery.of(context).devicePixelRatio;
        final lineHeight = 1 / devicePixelRatio;
        final maxLineTop = height > lineHeight ? height - lineHeight : 0.0;
        final lineTop =
            (((pixels - lineHeight) * devicePixelRatio).roundToDouble() /
                    devicePixelRatio)
                .clamp(0.0, maxLineTop)
                .toDouble();
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(child: current!),
            if (active)
              Positioned.fill(
                child: ClipRect(
                  key: const ValueKey('reader-auto-read-cover'),
                  clipBehavior: Clip.hardEdge,
                  clipper: _AutoReadTopClipper(pixels),
                  child: IgnorePointer(child: next),
                ),
              ),
            if (active && pixels > 0 && height > 0)
              Positioned(
                left: 0,
                right: 0,
                top: lineTop,
                height: lineHeight,
                child: ColoredBox(
                  key: const ValueKey('reader-auto-read-cover-accent'),
                  color: accentColor,
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _AutoReadTopClipper extends CustomClipper<Rect> {
  final double revealHeight;

  const _AutoReadTopClipper(this.revealHeight);

  @override
  Rect getClip(Size size) => Rect.fromLTWH(
    0,
    0,
    size.width,
    revealHeight.clamp(0.0, size.height).toDouble(),
  );

  @override
  bool shouldReclip(_AutoReadTopClipper oldClipper) =>
      revealHeight != oldClipper.revealHeight;
}

class ReaderPageContent extends StatelessWidget {
  final ReaderTextPage page;
  final ReaderLayoutSpec spec;
  final ReaderImageProviderFactory? imageProviderFactory;
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;
  final (int, int)? narrationRange;

  const ReaderPageContent({
    super.key,
    required this.page,
    required this.spec,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.narrationRange,
  });

  @override
  Widget build(BuildContext context) {
    final columnStride = spec.width + spec.columnGap;
    final content = SizedBox(
      width: spec.pageWidth,
      height: spec.isVertical ? spec.pageHeight : page.height,
      child: Stack(
        children: [
          if (spec.columns > 1)
            Positioned(
              top: 0,
              bottom: 0,
              left: spec.width + spec.columnGap / 2,
              width: 1,
              child: IgnorePointer(
                child: ColoredBox(
                  key: const ValueKey('reader-column-divider'),
                  color: (spec.bodyStyle.color ?? Colors.black).withValues(
                    alpha: 0.08,
                  ),
                ),
              ),
            ),
          for (final fragment in page.fragments)
            Positioned(
              top: spec.isVertical ? 0 : fragment.top,
              left: spec.isVertical
                  ? fragment.top -
                        (fragment.firstLine == fragment.lastLine
                            ? 0
                            : (fragment.lastLine - fragment.firstLine) *
                                  fragment
                                      .block
                                      .lines[fragment.firstLine]
                                      .height)
                  : fragment.column * columnStride,
              width: spec.isVertical
                  ? fragment.height
                  : fragment.block.isTable
                  ? spec.pageWidth
                  : spec.width,
              height: spec.isVertical ? spec.pageHeight : fragment.height,
              child: Builder(
                builder: (context) {
                  final keySuffix = fragment.column == 0
                      ? ''
                      : '-c${fragment.column}';
                  // Marks ride inside the block's own coordinate space (the
                  // OverflowBox child under the -sourceTop shift), so wash and
                  // underlines translate with the fragment and clip at its
                  // bounds; the window tells the hit-test registry which
                  // lines this page shows.
                  final text = ReaderBlockText(
                    block: fragment.block,
                    spec: spec,
                    selection: selection,
                    highlightColor: selectionScope?.washColor,
                  );
                  final marked =
                      selectionScope != null &&
                          !fragment.block.isTitle &&
                          fragment.block.isProse &&
                          fragment.block.lines.isNotEmpty
                      ? ReaderBlockMarkLayer(
                          key: ValueKey(
                            'reader-block-marks-${fragment.block.index}$keySuffix',
                          ),
                          block: fragment.block,
                          spec: spec,
                          scope: selectionScope!,
                          selection: selection,
                          rangeUnderlines: rangeUnderlines,
                          narrationRange: narrationRange,
                          windowTop: fragment.sourceTop,
                          windowBottom: fragment.sourceTop + fragment.height,
                          child: text,
                        )
                      : text;
                  final body = ClipRect(
                    child: spec.isVertical
                        ? OverflowBox(
                            alignment: Alignment.topLeft,
                            minWidth: fragment.block.height,
                            maxWidth: fragment.block.height,
                            minHeight: spec.viewport.height,
                            maxHeight: spec.viewport.height,
                            child: Transform.translate(
                              offset: Offset(
                                fragment.sourceTop +
                                    fragment.height -
                                    fragment.block.height,
                                0,
                              ),
                              child: marked,
                            ),
                          )
                        : OverflowBox(
                            alignment: Alignment.topLeft,
                            minHeight: fragment.block.height,
                            maxHeight: fragment.block.height,
                            child: Transform.translate(
                              offset: Offset(0, -fragment.sourceTop),
                              child: marked,
                            ),
                          ),
                  );
                  if (fragment.block.isCode) return body;
                  return fragment.block.isImage || fragment.block.isTable
                      ? ReaderBlockContent(
                          block: fragment.block,
                          spec: spec,
                          imageProviderFactory: imageProviderFactory,
                          selection: selection,
                          selectionScope: selectionScope,
                        )
                      : Semantics(
                          label: fragment.text,
                          excludeSemantics: true,
                          child: GestureDetector(
                            // Same key the scroll list uses, so both page modes
                            // expose one stable paragraph target.
                            key: ValueKey(
                              'reader-paragraph-press-${fragment.block.index - 1}$keySuffix',
                            ),
                            behavior: HitTestBehavior.translucent,
                            onLongPressStart: onParagraphLongPress == null
                                ? null
                                : (details) => onParagraphLongPress!(
                                    fragment.block,
                                    details.globalPosition,
                                  ),
                            onLongPressMoveUpdate:
                                onParagraphLongPressMoveUpdate == null
                                ? null
                                : (details) => onParagraphLongPressMoveUpdate!(
                                    details.globalPosition,
                                  ),
                            onLongPressEnd: onParagraphLongPressEnd == null
                                ? null
                                : (details) => onParagraphLongPressEnd!(
                                    details.globalPosition,
                                  ),
                            child: body,
                          ),
                        );
                },
              ),
            ),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        spec.paddingLeft,
        spec.pagePadding,
        spec.paddingRight,
        spec.pagePaddingBottom,
      ),
      // Very short landscape windows can be smaller than one scaled text line.
      // Keep that line accessible instead of cropping it or dropping text.
      child: page.height > spec.pageHeight + .001
          ? SingleChildScrollView(primary: false, child: content)
          : Align(alignment: Alignment.topLeft, child: content),
    );
  }
}
