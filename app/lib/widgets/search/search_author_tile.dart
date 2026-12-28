import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../services/app_style_tokens.dart';
import '../../services/poster_cache.dart';
import '../home/home_design.dart';

class SearchAuthorTile extends StatelessWidget {
  const SearchAuthorTile({
    super.key,
    required this.author,
    required this.onTap,
  });

  final SearchAuthor author;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final tokens = AppStyleTokens.of(context);
    final radius = tokens.isArchive ? 14.0 : tokens.panelRadius.toDouble();
    final accent = HomePalette.accentOf(context);
    final work = author.representativeWorkTitle;
    final semanticsLabel = [
      '作者 ${author.name}',
      if (work.isNotEmpty) '代表作《$work》',
      '查看全部作品',
    ].join('，');

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        button: true,
        label: semanticsLabel,
        child: Material(
          color: palette.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
            side: BorderSide(
              color: palette.line,
              width: palette.eink ? 1 : 0.7,
            ),
          ),
          child: InkWell(
            onTap: onTap,
            splashColor: accent.withValues(alpha: 0.08),
            highlightColor: accent.withValues(alpha: 0.04),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              child: Row(
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.soft,
                      border: Border.all(color: accent.withValues(alpha: 0.28)),
                    ),
                    child: ClipOval(child: _avatar(palette, accent)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Icon(
                              CupertinoIcons.person_fill,
                              size: 12,
                              color: accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '作者',
                              style: TextStyle(
                                color: accent,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.4,
                              ),
                            ),
                            if (author.level.isNotEmpty) ...[
                              const SizedBox(width: 7),
                              Flexible(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    author.level,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: accent,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          author.name,
                          key: const Key('search-author-name'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 16,
                            height: 1.25,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (work.isNotEmpty) ...[
                          const SizedBox(height: 7),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: Icon(
                                  CupertinoIcons.book,
                                  size: 13,
                                  color: palette.muted,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  '代表作《$work》',
                                  key: const Key('search-author-featured-work'),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: palette.muted,
                                    fontSize: 12.5,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '全部作品',
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Icon(
                        CupertinoIcons.chevron_right,
                        size: 15,
                        color: palette.muted,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _avatar(HomePalette palette, Color accent) {
    final fallback = ColoredBox(
      color: palette.soft,
      child: Center(
        child: Icon(CupertinoIcons.person, size: 27, color: accent),
      ),
    );
    if (author.avatar.isEmpty) return fallback;
    return CachedNetworkImage(
      cacheManager: PosterCache.instance,
      imageUrl: author.avatar,
      fit: BoxFit.cover,
      memCacheWidth: 128,
      errorWidget: (context, _, _) => fallback,
    );
  }
}
