import 'dart:math' as math;

import 'package:flutter/material.dart';
// Flutter-OH 3.44 does not re-export ScrollCacheExtent through material.dart.
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../models/chapter_media.dart';
import '../../models/comic_reading_mode.dart';
import '../../services/comic_page_layout.dart';
import '../reader/reader_scroll_anchor.dart';
import 'comic_image_tile.dart';
import 'comic_page_sliver.dart';

/// 漫画页面视图：条漫连续滚动，单页模式按阅读方向翻页。
///
/// 只负责版式与手势，进度记录、布局缓存和图片尺寸回调都由调用方持有，
/// 行为与拆分前保持一致（同一组 ValueKey 与滚动控制器）。
class ComicReaderViewport extends StatelessWidget {
  const ComicReaderViewport({
    super.key,
    required this.images,
    required this.generation,
    required this.mode,
    required this.ensurePageController,
    required this.scrollController,
    required this.layoutFor,
    required this.takeLayoutCorrection,
    required this.hasLayoutCorrection,
    required this.onPageChanged,
    required this.onImageReady,
    required this.onImageFailed,
    required this.onOpenImage,
    required this.pageNumberAt,
    this.chapterTail,
    this.providerFactory,
  });

  final List<ComicImage> images;
  final int generation;
  final ComicReadingMode mode;

  /// 翻页模式第一次构建时创建 [PageController]（章节切换后会重置）。
  final PageController Function() ensurePageController;
  final ScrollController scrollController;
  final ComicPageLayout Function(double width) layoutFor;
  final double Function() takeLayoutCorrection;
  final bool Function() hasLayoutCorrection;
  final ValueChanged<int> onPageChanged;
  final void Function(int index, int width, int height) onImageReady;
  final ValueChanged<int> onImageFailed;
  final ValueChanged<int> onOpenImage;
  final int Function(int index) pageNumberAt;
  final Widget? chapterTail;
  final ImageProvider<Object> Function(ComicImage image)? providerFactory;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.min(math.max(constraints.maxWidth, 1.0), 900.0);
      if (mode.isPaged) {
        return Directionality(
          key: ValueKey(mode),
          textDirection: TextDirection.ltr,
          child: _pagedView(width, ensurePageController()),
        );
      }
      return _stripView(width, layoutFor(width));
    },
  );

  Widget _pagedView(double width, PageController controller) =>
      PageView.builder(
        key: const ValueKey('comic-reader-paged-view'),
        controller: controller,
        allowImplicitScrolling: true,
        scrollDirection: mode == ComicReadingMode.pageVertical
            ? Axis.vertical
            : Axis.horizontal,
        reverse: mode == ComicReadingMode.pageRightToLeft,
        itemCount: images.length + (chapterTail == null ? 0 : 1),
        onPageChanged: onPageChanged,
        itemBuilder: (context, index) =>
            index < images.length ? _tile(width, index) : chapterTail!,
      );

  Widget _stripView(double width, ComicPageLayout layout) => CustomScrollView(
    key: const ValueKey('comic-reader-pages'),
    controller: scrollController,
    scrollCacheExtent: const ScrollCacheExtent.viewport(1),
    semanticChildCount: images.length,
    slivers: [
      ReaderScrollAnchor(
        takeCorrection: takeLayoutCorrection,
        hasPendingCorrection: hasLayoutCorrection(),
        sliver: ComicPageSliver(
          layout: layout,
          delegate: SliverChildBuilderDelegate(
            (context, index) => Padding(
              padding: EdgeInsets.only(
                bottom: index < images.length - 1 ? mode.pageGap : 0,
              ),
              child: _tile(width, index),
            ),
            addAutomaticKeepAlives: false,
            childCount: images.length,
          ),
        ),
      ),
      if (chapterTail != null) SliverToBoxAdapter(child: chapterTail),
    ],
  );

  Widget _tile(double width, int index) => Center(
    child: SizedBox(
      width: width,
      child: ComicImageTile(
        key: ValueKey('comic-image-$generation-$index'),
        image: images[index],
        pageNumber: pageNumberAt(index),
        providerFactory: providerFactory,
        onReady: (w, h) => onImageReady(index, w, h),
        onFailure: () => onImageFailed(index),
        onTap: () => onOpenImage(index),
      ),
    ),
  );
}
