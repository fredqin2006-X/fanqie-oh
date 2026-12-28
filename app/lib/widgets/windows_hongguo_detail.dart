import '../services/poster_cache.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/series_detail.dart';

class WindowsHongguoDetail extends StatelessWidget {
  const WindowsHongguoDetail({
    super.key,
    required this.title,
    required this.coverUrl,
    required this.detail,
    required this.status,
    required this.playEnabled,
    required this.onPlay,
    required this.saved,
    required this.shelfEnabled,
    required this.onToggleShelf,
    required this.onBack,
    required this.onSearch,
    required this.episodes,
    required this.reviews,
    required this.scrollController,
    this.originalBook,
    this.retry,
  });
  final String title;
  final String coverUrl;
  final SeriesDetail detail;
  final String status;
  final bool playEnabled;
  final VoidCallback onPlay;
  final bool saved;
  final bool shelfEnabled;
  final VoidCallback onToggleShelf;
  final VoidCallback onBack;
  final VoidCallback onSearch;
  final Widget episodes;
  final Widget reviews;
  final Widget? originalBook;
  final Widget? retry;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) => Scaffold(
    key: const Key('windows-hongguo-detail'),
    backgroundColor: Colors.black,
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回',
                onPressed: onBack,
                icon: const Icon(Icons.chevron_left),
              ),
              SizedBox(
                width: (MediaQuery.sizeOf(context).width * .22).clamp(
                  80.0,
                  300.0,
                ),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                flex: 3,
                child: Material(
                  color: const Color(0xff111216),
                  borderRadius: BorderRadius.circular(9),
                  child: InkWell(
                    key: const Key('windows-detail-search'),
                    borderRadius: BorderRadius.circular(9),
                    onTap: onSearch,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.search, size: 17, color: Colors.white54),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '搜索短剧、漫剧、演员…',
                              style: TextStyle(color: Colors.white54),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: (MediaQuery.sizeOf(context).width * .22).clamp(
                  80.0,
                  300.0,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: const Color(0xff15161b),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xff2a2b33)),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final posterWidth = constraints.maxWidth < 700
                          ? 130.0
                          : 188.0;
                      final poster = ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          key: const Key('windows-detail-poster'),
                          width: posterWidth,
                          height: posterWidth * 1.34,
                          child: coverUrl.isEmpty
                              ? const ColoredBox(
                                  color: Color(0xff292a33),
                                  child: Icon(Icons.movie_outlined, size: 42),
                                )
                              : CachedNetworkImage(
                                  cacheManager: PosterCache.instance,
                                  memCacheWidth:
                                      (posterWidth *
                                              MediaQuery.devicePixelRatioOf(
                                                context,
                                              ))
                                          .ceil()
                                          .clamp(1, 1200),
                                  fadeInDuration: Duration.zero,
                                  fadeOutDuration: Duration.zero,
                                  imageUrl: coverUrl,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, _, _) => const ColoredBox(
                                    color: Color(0xff292a33),
                                    child: Icon(Icons.movie_outlined, size: 42),
                                  ),
                                ),
                        ),
                      );
                      final info = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (detail.playCount > 0)
                                _tag('${detail.playLabel}热度', accent: true),
                              if (status.isNotEmpty) _tag(status),
                              for (final category in detail.categories)
                                _tag(category),
                            ],
                          ),
                          if (detail.cast.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                const Text(
                                  '主演',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 13,
                                  ),
                                ),
                                for (final actor in detail.cast)
                                  Tooltip(
                                    message: actor.label,
                                    child: _tag(
                                      actor.actor.isEmpty
                                          ? actor.role
                                          : actor.actor,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (detail.intro.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            SelectableText(
                              detail.intro,
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 13,
                                height: 1.55,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                onPressed: playEnabled ? onPlay : null,
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xffff4b3e),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                    vertical: 18,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                icon: const Icon(Icons.play_arrow, size: 18),
                                label: const Text('开始播放'),
                              ),
                              OutlinedButton.icon(
                                onPressed: shelfEnabled ? onToggleShelf : null,
                                icon: Icon(
                                  saved
                                      ? Icons.favorite
                                      : Icons.favorite_border,
                                  size: 18,
                                ),
                                label: Text(saved ? '已追剧' : '追剧'),
                              ),
                            ],
                          ),
                          ?retry,
                        ],
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          poster,
                          const SizedBox(width: 24),
                          Expanded(child: info),
                        ],
                      );
                    },
                  ),
                ),
                episodes,
                reviews,
                ?originalBook,
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _tag(String text, {bool accent = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: accent ? const Color(0xff3e2024) : const Color(0xff24252b),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: accent ? const Color(0xffff6558) : Colors.white70,
        fontSize: 12,
      ),
    ),
  );
}
