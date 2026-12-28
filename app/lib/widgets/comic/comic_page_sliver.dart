import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../services/comic_page_layout.dart';

/// Uses the chapter's cumulative heights to lay out only the visible pages.
class ComicPageSliver extends SliverMultiBoxAdaptorWidget {
  const ComicPageSliver({
    super.key,
    required this.layout,
    required super.delegate,
  });

  final ComicPageLayout layout;

  @override
  RenderSliverMultiBoxAdaptor createRenderObject(BuildContext context) =>
      _RenderComicPages(
        layout,
        childManager: context as SliverMultiBoxAdaptorElement,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSliverMultiBoxAdaptor renderObject,
  ) {
    (renderObject as _RenderComicPages).pageLayout = layout;
  }
}

class _RenderComicPages extends RenderSliverFixedExtentBoxAdaptor {
  _RenderComicPages(this._layout, {required super.childManager});

  ComicPageLayout _layout;

  set pageLayout(ComicPageLayout value) {
    if (identical(value, _layout)) return;
    _layout = value;
    markNeedsLayout();
  }

  @override
  double? get itemExtent => null;

  @override
  ItemExtentBuilder get itemExtentBuilder => _pageExtent;

  double? _pageExtent(int index, SliverLayoutDimensions _) =>
      index < _layout.pageCount ? _layout.heightAt(index) : null;

  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _layout.offsetForPosition(index.toDouble());

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _layout.positionAtOffset(scrollOffset).floor();

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      math.max(0, _layout.positionAtOffset(scrollOffset).ceil() - 1);

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _layout.totalHeight;

  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) => _layout.totalHeight;
}
