import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../models/shuqi_book.dart';
import '../home/home_design.dart';
import 'search_media_tile.dart';

/// 经典搜索的列表行：无封面，书名 + 一行次级信息。
///
/// 长度信息放在种类旁边：500 章的长篇和 100 章的短篇差别很大，扫结果时就
/// 应该看得出来。文字格式与档案主题的 [SearchNovelRow] 共用
/// [searchMediaMeta]，两种版式不会对同一本书给出不同的信息。
class ClassicSearchResultRow extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;

  const ClassicSearchResultRow({
    super.key,
    required this.item,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (palette.isMinimal) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: palette.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              palette.custom != null ? HomePalette.panelRadiusOf(context) : 16,
            ),
            side: BorderSide(
              color: palette.line,
              width: palette.eink ? 1 : 0.6,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            splashColor: palette.accentText.withValues(alpha: 0.08),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.ink,
                      fontSize: 15,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    [
                      if (isShuqiItem(item)) '书旗',
                      searchMediaMeta(item),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 13),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.line, width: 0.5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                [
                  if (isShuqiItem(item)) '书旗',
                  searchMediaMeta(item),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.muted, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
