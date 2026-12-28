import 'dart:math' as math;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

/// All coordinates are relative to the complete reading window, including
/// both panels. A newly opened panel consumes the margin nearest it first.
@immutable
class DesktopReaderLayout {
  const DesktopReaderLayout._(
    this.left,
    this.width,
    this.directoryWidth,
    this.commentsWidth,
    this.canDockDirectory,
    this.canDockComments,
  );

  final double left;
  final double width;
  final double directoryWidth;
  final double commentsWidth;
  final bool canDockDirectory;
  final bool canDockComments;

  static const minDirectory = 216.0;
  static const maxDirectory = 420.0;
  static const minComments = 320.0;
  static const maxComments = 560.0;
  static const minText = 540.0;

  factory DesktopReaderLayout.resolve({
    required Size view,
    required bool directory,
    required bool comments,
    required double directoryWidth,
    required double commentsWidth,
    required double pageWidth,
    required bool Function(Size) spreadAt,
    required bool protectSpread,
  }) {
    final w = view.width;
    final canComment = w >= minComments + minText && view.height >= 340;
    final right = canComment && comments
        ? commentsWidth
              .clamp(minComments, math.min(maxComments, w - minText))
              .toDouble()
        : 0.0;
    // If the viewport shrinks, give an active discussion priority over
    // the table of contents without changing either saved width.
    final space = w - right;
    final available = math.min(maxDirectory, math.max(0.0, space - minText));
    final request = directoryWidth.clamp(minDirectory, maxDirectory).toDouble();
    final proposed = math.min(available, request);
    bool spread(double width) => spreadAt(Size(width, view.height));
    final canDirectory =
        space >= minDirectory + minText &&
        w >= 1000 &&
        view.height >= 300 &&
        !(protectSpread && spread(space) && !spread(space - proposed));
    final leftPanel = canDirectory && directory ? proposed : 0.0;
    final remaining = space - leftPanel;
    final width = spread(remaining)
        ? remaining
        : math.min(pageWidth, remaining);
    final left = ((w - width) / 2).clamp(
      leftPanel,
      math.max(leftPanel, space - width),
    );
    return DesktopReaderLayout._(
      left.toDouble(),
      width,
      leftPanel,
      right,
      canDirectory,
      canComment,
    );
  }
}

/// Preview the divider position while dragging. A single commit at the end
/// avoids repaginating entire chapters and persisting preferences per pixel.
class DesktopReaderDivider extends StatefulWidget {
  const DesktopReaderDivider({
    super.key,
    required this.onDelta,
    required this.color,
    required this.label,
    required this.minimum,
    required this.maximum,
  });
  final ValueChanged<double> onDelta;
  final Color color;
  final String label;
  final double minimum, maximum;

  @override
  State<DesktopReaderDivider> createState() => _DesktopReaderDividerState();
}

class _DesktopReaderDividerState extends State<DesktopReaderDivider> {
  bool hover = false;
  double? start;
  double dx = 0;
  void finish(bool commit) {
    final value = dx;
    setState(() {
      start = null;
      dx = 0;
    });
    if (commit && value != 0) widget.onDelta(value);
  }

  @override
  Widget build(BuildContext context) {
    final active = hover || start != null;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (d) =>
            setState(() => start = d.globalPosition.dx),
        onHorizontalDragUpdate: (d) => setState(
          () => dx = (d.globalPosition.dx - start!).clamp(
            widget.minimum,
            widget.maximum,
          ),
        ),
        onHorizontalDragEnd: (_) => finish(true),
        onHorizontalDragCancel: () => finish(false),
        child: Semantics(
          label: widget.label,
          onIncrease: () => widget.onDelta(16),
          onDecrease: () => widget.onDelta(-16),
          child: Transform.translate(
            offset: Offset(dx, 0),
            child: Center(
              child: Container(
                width: active ? 3 : 2,
                height: active ? double.infinity : 34,
                decoration: BoxDecoration(
                  color: active
                      ? widget.color
                      : widget.color.withValues(alpha: .35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
