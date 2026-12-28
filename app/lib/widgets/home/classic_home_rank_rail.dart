import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/media_item.dart';
import 'home_design.dart';
import 'home_media_card.dart';
import 'home_shelf.dart';

const double _rankCardWidth = 100;
const double _rankCoverHeight = 140;
const double _rankCardGap = 12;

/// 最小触控尺寸（Material 48dp）：「更多」与榜单胶囊共用。
const double _minTapSize = 48;
const double _boardGap = 4;
const double _rankTopInset = 8;

/// f329399's horizontal TOP-cover rail. Only presentation lives here:
/// HomeRankCell retains the selected board, loader and request generation.
class ClassicHomeRankRail extends StatelessWidget {
  const ClassicHomeRankRail({
    super.key,
    required this.title,
    required this.names,
    required this.selectedIndex,
    required this.books,
    required this.loading,
    required this.onSelect,
    required this.onOpen,
    required this.onMore,
    this.gutter = homeGutter,
  });

  /// 上游区块名。经典首页不再绘制可见标题，仅作为区块语义标签保留。
  final String title;
  final List<String> names;
  final int selectedIndex;
  final List<MediaItem> books;
  final bool loading;
  final ValueChanged<int> onSelect;
  final ValueChanged<MediaItem> onOpen;
  final VoidCallback onMore;

  /// 「更多」、榜签视口和卡片共用的左右留白。
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final boardRowHeight = math.max(_minTapSize, scaler.scale(13) * 1.2 + 16);
    final railHeight =
        _rankCoverHeight +
        8 +
        scaler.scale(13) * 1.35 * 2 +
        4 +
        (scaler.scale(11) * 1.3).ceilToDouble();
    return Semantics(
      container: true,
      label: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: _rankTopInset),
            child: SizedBox(
              width: double.infinity,
              height: boardRowHeight,
              child: Row(
                children: [
                  SizedBox(width: gutter),
                  Expanded(
                    child: names.isEmpty
                        ? const SizedBox.shrink()
                        : _BoardChips(
                            names: names,
                            selectedIndex: selectedIndex,
                            onSelect: onSelect,
                            rowHeight: boardRowHeight,
                          ),
                  ),
                  ClassicHomeBlockMore(onTap: onMore),
                  SizedBox(width: gutter),
                ],
              ),
            ),
          ),
          if (loading)
            SizedBox(
              height: railHeight,
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: HomePalette.accentOf(context),
                  ),
                ),
              ),
            )
          else
            SizedBox(
              height: railHeight,
              child: ListView.separated(
                key: const Key('classic_home_rank_rail'),
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemCount: books.length,
                separatorBuilder: (_, _) => const SizedBox(width: _rankCardGap),
                itemBuilder: (context, index) {
                  final item = books[index];
                  return _RankCard(
                    key: ValueKey('rank:${item.kind}:${item.id}'),
                    item: item,
                    rank: index + 1,
                    onTap: () => onOpen(item),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Original 12sp action and arrow, with no archive label or code.
class ClassicHomeBlockMore extends StatelessWidget {
  const ClassicHomeBlockMore({
    super.key,
    required this.onTap,
    this.label = '更多',
  });

  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Align(
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    color: palette.muted,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(LucideIcons.chevron_right, size: 13, color: palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Board filters shown in the horizontally scrollable part of the action row.
class _BoardChips extends StatelessWidget {
  const _BoardChips({
    required this.names,
    required this.selectedIndex,
    required this.onSelect,
    required this.rowHeight,
  });

  final List<String> names;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final double rowHeight;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final duration = palette.eink || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var index = 0; index < names.length; index++)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: index == 0 ? 0 : _boardGap,
              ),
              child: Semantics(
                button: true,
                selected: index == selectedIndex,
                label: names[index],
                onTap: () => onSelect(index),
                excludeSemantics: true,
                child: InkWell(
                  onTap: () => onSelect(index),
                  borderRadius: BorderRadius.circular(18),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: _minTapSize),
                    child: SizedBox(
                      height: rowHeight,
                      child: Center(
                        child: AnimatedContainer(
                          duration: duration,
                          curve: Curves.easeOutCubic,
                          constraints: const BoxConstraints(minHeight: 36),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: index == selectedIndex
                                ? palette.ink
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Center(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: AnimatedDefaultTextStyle(
                              duration: duration,
                              curve: Curves.easeOutCubic,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.2,
                                fontWeight: index == selectedIndex
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: index == selectedIndex
                                    ? palette.canvas
                                    : palette.muted,
                              ),
                              child: Text(names[index], maxLines: 1),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RankCard extends StatelessWidget {
  const _RankCard({
    super.key,
    required this.item,
    required this.rank,
    required this.onTap,
  });

  final MediaItem item;
  final int rank;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final score = item.score;
    final meta = item.rankTags.isNotEmpty
        ? item.rankTags.first
        : item.author.isNotEmpty
        ? item.author
        : score != null
        ? homeScoreText(score)
        : '';
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      semanticLabel: '$rank ${item.title}',
      child: SizedBox(
        width: _rankCardWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RankCover(item: item, rank: rank),
            const SizedBox(height: 8),
            SizedBox(
              height: scaler.scale(13) * 1.35 * 2,
              child: Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  color: palette.muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RankCover extends StatelessWidget {
  const _RankCover({required this.item, required this.rank});

  final MediaItem item;
  final int rank;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _rankCardWidth,
      height: _rankCoverHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            StoryCover(item: item, cacheWidth: 200),
            if (rank <= 3)
              Positioned(
                left: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xB3000000),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'TOP $rank',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
