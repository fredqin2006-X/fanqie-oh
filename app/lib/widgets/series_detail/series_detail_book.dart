import '../../services/poster_cache.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../models/book_detail.dart' show formatWordCount;
import '../../models/series_detail.dart' show SeriesRelateBook;
import '../../services/api_client.dart';
import '../../services/desktop_platform.dart';
import '../app_ui/app_ui_scope.dart';
import '../home/home_design.dart';
import 'series_detail_common.dart';

/// 原著小说：15sp 区块头 + 一张 surface 卡（40×54 封面、书名、
/// `完结 · 186万字` 灰字、右侧小号「立即阅读」胶囊）。
class SeriesDetailBookSection extends StatelessWidget {
  const SeriesDetailBookSection({
    super.key,
    required this.book,
    required this.onOpen,
  });

  final SeriesRelateBook book;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final cardMode = !isWindowsDesktop && AppUiScope.isClassic(context);
    final meta = _meta();
    return SeriesSection(
      key: const ValueKey('series-detail-original-book'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SeriesSectionHeader(title: '原著小说'),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpen,
            child: Container(
              padding: EdgeInsets.all(cardMode ? 12 : 10),
              decoration: BoxDecoration(
                color: cardMode && !palette.eink
                    ? palette.soft
                    : palette.surface,
                borderRadius: BorderRadius.circular(cardMode ? 12 : 10),
                border: palette.eink ? Border.all(color: palette.line) : null,
              ),
              child: Row(
                children: [
                  _cover(palette, radius: cardMode ? 8 : 6),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: cardMode ? 14 : 13,
                            fontWeight: cardMode ? FontWeight.w500 : null,
                            color: palette.ink,
                          ),
                        ),
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cardMode ? palette.surface : null,
                      borderRadius: BorderRadius.circular(cardMode ? 10 : 99),
                      border: Border.all(
                        color: palette.line,
                        width: palette.eink ? 1 : 0.6,
                      ),
                    ),
                    child: Text(
                      '立即阅读',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: cardMode ? FontWeight.w500 : null,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cover(HomePalette palette, {double radius = 6}) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: book.cover.isEmpty
        ? SizedBox(
            width: 40,
            height: 54,
            child: ColoredBox(color: palette.soft),
          )
        : CachedNetworkImage(
            cacheManager: PosterCache.instance,
            memCacheWidth: 120,
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            imageUrl: ApiClient.instance.absoluteUrl(book.cover),
            width: 40,
            height: 54,
            fit: BoxFit.cover,
            errorWidget: (_, _, _) => SizedBox(
              width: 40,
              height: 54,
              child: ColoredBox(color: palette.soft),
            ),
          ),
  );

  /// `creation_status`：书籍语义 0=完结、1=连载；外加字数。
  String _meta() {
    final status = switch (book.status.trim()) {
      '0' => '完结',
      '1' => '连载',
      final other => other,
    };
    final words = formatWordCount(book.wordCount);
    return [
      if (status.isNotEmpty) status,
      if (words.isNotEmpty) words,
    ].join(' · ');
  }
}
