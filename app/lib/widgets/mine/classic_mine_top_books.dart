// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/reading_stats.dart';
import '../../services/poster_cache.dart';
import '../home/home_cell_blocks.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../home/home_sheet.dart';
import 'mine_top_books.dart' show formatMineTopBookMeta;
import 'reading_rank_controls.dart';

typedef ClassicMineOpenEntry = void Function(Map<String, dynamic> entry);

void _ignoreRankQuery(String _) {}

void _ignoreRankSort(ReadingRankSort _) {}

/// 读得最多：按时长排列的条目，超过 `previewCount` 条时右上角「全部」打开
/// 完整列表。取代旧统计页的 最近阅读 / 最近封面 / 阅读排行 三块。
class ClassicMineTopBooks extends StatelessWidget {
  /// 默认预览行数。
  static const defaultPreviewCount = 5;

  final List<ReadingRankItem> rank;
  final ClassicMineOpenEntry onOpen;
  final String query;
  final ReadingRankSort sort;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<ReadingRankSort>? onSortChanged;
  final bool showControls;

  /// 预览行数;超过本值时才出现「全部」入口。
  final int previewCount;

  const ClassicMineTopBooks({
    super.key,
    required this.rank,
    required this.onOpen,
    this.query = '',
    this.sort = ReadingRankSort.duration,
    this.onQueryChanged,
    this.onSortChanged,
    this.showControls = false,
    this.previewCount = defaultPreviewCount,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final visible = filterAndSortReadingRank(rank, query: query, sort: sort);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSectionHeader(
          title: '读得最多',
          action: rank.length > previewCount
              ? HomeBlockMore(
                  label: '全部',
                  onTap: () => showClassicMineRankSheet(
                    context,
                    rank,
                    onOpen,
                    query: query,
                    sort: sort,
                    onQueryChanged: onQueryChanged,
                    onSortChanged: onSortChanged,
                    showControls: showControls,
                  ),
                )
              : null,
        ),
        if (showControls)
          ReadingRankControls(
            query: query,
            sort: sort,
            resultCount: visible.length,
            onQueryChanged: onQueryChanged ?? _ignoreRankQuery,
            onSortChanged: onSortChanged ?? _ignoreRankSort,
            padding: const EdgeInsets.symmetric(
              horizontal: homeGutter,
              vertical: 10,
            ),
          ),
        if (rank.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: homeGutter),
            child: Text(
              '读过的书会按时长排在这里',
              style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
            ),
          )
        else if (visible.isEmpty)
          Padding(
            key: const ValueKey('reading-rank-no-match'),
            padding: const EdgeInsets.fromLTRB(homeGutter, 2, homeGutter, 12),
            child: Text(
              '没有匹配的阅读记录',
              style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
            ),
          )
        else
          for (var i = 0; i < visible.length && i < previewCount; i++)
            ClassicMineRankRow(
              rank: i + 1,
              item: visible[i],
              onTap: () => onOpen(visible[i].entry),
            ),
      ],
    );
  }
}

/// 完整排行。点一行先收起弹层，再交给 [onOpen] 打开原内容。
Future<void> showClassicMineRankSheet(
  BuildContext context,
  List<ReadingRankItem> rank,
  ClassicMineOpenEntry onOpen, {
  String query = '',
  ReadingRankSort sort = ReadingRankSort.duration,
  ValueChanged<String>? onQueryChanged,
  ValueChanged<ReadingRankSort>? onSortChanged,
  bool showControls = false,
}) async {
  await showHomeSheet<void>(
    context: context,
    title: '全部 ${rank.length} 本',
    contentPadding: EdgeInsets.zero,
    children: [
      ReadingRankBrowser(
        rank: rank,
        query: query,
        sort: sort,
        onQueryChanged: onQueryChanged,
        onSortChanged: onSortChanged,
        showControls: showControls,
        rowBuilder: (context, index, item) => ClassicMineRankRow(
          rank: index,
          item: item,
          onTap: () {
            Navigator.pop(context);
            onOpen(item.entry);
          },
        ),
      ),
    ],
  );
}

class ClassicMineRankRow extends StatelessWidget {
  final int rank;
  final ReadingRankItem item;
  final VoidCallback onTap;

  const ClassicMineRankRow({
    super.key,
    required this.rank,
    required this.item,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      semanticLabel: item.title,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: homeGutter,
          vertical: 7,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: rank <= 3 ? palette.accentText : palette.muted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            _Cover(url: item.entry['cover']?.toString() ?? ''),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    formatMineTopBookMeta(item.entry),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      color: palette.muted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              formatReadingDuration(item.minutes),
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                color: palette.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  final String url;

  const _Cover({required this.url});

  static const _width = 36.0;
  static const _height = 48.0;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final placeholder = Container(
      width: _width,
      height: _height,
      color: palette.soft,
      child: Icon(LucideIcons.book_open, size: 16, color: palette.muted),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: url.isEmpty
          ? placeholder
          : CachedNetworkImage(
              cacheManager: PosterCache.instance,
              imageUrl: url,
              width: _width,
              height: _height,
              fit: BoxFit.cover,
              memCacheWidth: 108,
              memCacheHeight: 144,
              errorWidget: (_, _, _) => placeholder,
            ),
    );
  }
}
