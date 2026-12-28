import 'package:flutter/material.dart';

/// Chrome around the 段评 sheet: a grabber that grows it from its resting
/// height to near-full-screen.
///
/// The numbers below are the official client's panel-geometry contract —
/// `ParaCommentDialogConfig` in the shipped build
/// (`com.dragon.read.base.ssconfig.template.ParaCommentDialogConfig`):
///
/// * `init_view_height_percent` — resting height as a fraction of the space the
///   route offers;
/// * `enable_expand` — an upward drag grows the panel to [maxFactor];
/// * `above_comment_px` — the gap the official panel leaves above the list so
///   the paragraph stays visible. In the reader that gap is the quoted
///   paragraph the sheet renders under its title.
///
/// `enable_swipe` is deliberately *not* implemented here: the modal route's own
/// drag already closes the sheet, and stacking a second vertical drag recognizer
/// over a scrollable list makes the first fling unreliable.
///
/// Sizing follows [LayoutBuilder]'s incoming constraints rather than
/// `MediaQuery`, because that is what the previous `FractionallySizedBox` did
/// and what the sheet route actually hands down. The grabber is inside the
/// fraction, so adding it does not change where the panel's top edge lands.
class ReaderIdeasPanel extends StatefulWidget {
  const ReaderIdeasPanel({
    super.key,
    required this.child,
    required this.handleColor,
    this.initialFactor = 0.69,
    this.maxFactor = 0.94,
    this.enableExpand = true,
  });

  /// The sheet body; it must size itself to the box it is given.
  final Widget child;

  /// Colour of the grabber, which has to read on the sheet's own background.
  final Color handleColor;

  /// `init_view_height_percent`: the height the panel rests at.
  ///
  /// 0.69 is what the supplied official screenshot measures; the configs
  /// shipped with this build run from roughly 0.55 to 0.69.
  final double initialFactor;

  /// Height an expanded panel takes. The official panel leaves the status bar
  /// clear, hence just under full screen.
  final double maxFactor;

  /// `enable_expand`: whether an upward drag grows the panel.
  final bool enableExpand;

  @override
  State<ReaderIdeasPanel> createState() => _ReaderIdeasPanelState();
}

class _ReaderIdeasPanelState extends State<ReaderIdeasPanel> {
  late double _factor = _floor;

  /// Frozen for the duration of a drag so a mid-flight relayout (the route
  /// resizing, a keyboard opening) cannot make the panel jump.
  double _dragHeight = 0;
  bool _dragging = false;

  double get _floor => widget.initialFactor.clamp(0.2, widget.maxFactor);
  double get _ceiling => widget.maxFactor.clamp(_floor, 1.0);
  bool get _canDrag => widget.enableExpand && _ceiling > _floor;

  void _onDragStart(DragStartDetails details, double available) {
    _dragHeight = available;
    setState(() => _dragging = true);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_dragHeight <= 0) return;
    setState(() {
      _factor = (_factor - details.delta.dy / _dragHeight).clamp(
        _floor,
        _ceiling,
      );
    });
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final midpoint = (_floor + _ceiling) / 2;
    final goExpanded =
        velocity < -250 || (velocity <= 250 && _factor > midpoint);
    setState(() {
      _dragging = false;
      _factor = goExpanded ? _ceiling : _floor;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // A bottom sheet can be laid out against an unbounded height when its
        // parent is a scroll view; fall back to the viewport in that case.
        final available = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;
        final grabber = _canDrag
            ? GestureDetector(
                key: const Key('reader-ideas-grabber'),
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (details) =>
                    _onDragStart(details, available),
                onVerticalDragUpdate: _onDragUpdate,
                onVerticalDragEnd: _onDragEnd,
                child: SizedBox(
                  height: 22,
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: widget.handleColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              )
            : const SizedBox(height: 8);
        return AnimatedContainer(
          key: const Key('reader-ideas-panel'),
          duration: _dragging
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          height: available * _factor,
          child: Column(
            children: [
              grabber,
              Expanded(child: widget.child),
            ],
          ),
        );
      },
    );
  }
}
