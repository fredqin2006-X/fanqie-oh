import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/media_item.dart';
import '../models/real_drama_feed.dart';
import '../pages/real_drama_provider.dart';
import '../services/desktop_platform.dart';
import 'home/home_design.dart';
import 'home/home_media_card.dart';
import 'tablet_layout.dart';

/// 短剧页顶栏「真人剧」频道视图。
///
/// 复用 `/api/v1/recommend/series-feed` 真人短剧榜单源（`selected_items=playlet`），
/// 提供二级榜单切换（热播/推荐/新剧/热搜/必看/收藏）、三级题材筛选（快捷条 +
/// 分组抽屉）、零 AI 混入保障与无缝触底翻页。
class RealDramaChannelView extends ConsumerStatefulWidget {
  const RealDramaChannelView({
    super.key,
    required this.active,
    required this.topInset,
    required this.bottomInset,
    required this.onOpenItem,
  });

  final bool active;
  final double topInset;
  final double bottomInset;
  final ValueChanged<MediaItem> onOpenItem;

  @override
  ConsumerState<RealDramaChannelView> createState() =>
      _RealDramaChannelViewState();
}

class _RealDramaChannelViewState extends ConsumerState<RealDramaChannelView> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(ref.read(realDramaProvider.notifier).ensureLoaded());
      });
    }
  }

  @override
  void didUpdateWidget(covariant RealDramaChannelView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(ref.read(realDramaProvider.notifier).ensureLoaded());
      });
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!widget.active || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    if (pos.extentAfter < 600) {
      unawaited(ref.read(realDramaProvider.notifier).loadMore());
    }
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.offset > 0) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _selectBoard(String boardId) async {
    _scrollToTop();
    await ref.read(realDramaProvider.notifier).selectBoard(boardId);
  }

  Future<void> _selectCategory(String categoryId) async {
    _scrollToTop();
    await ref.read(realDramaProvider.notifier).selectCategory(categoryId);
  }

  Future<void> _openCategorySheet(RealDramaState state) async {
    final board = state.activeBoard;
    if (!board.hasCategories) return;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HomePalette.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) => _CategoryFilterSheet(
        board: board,
        selectedCategoryId: state.selectedCategoryId,
      ),
    );
    if (chosen != null && mounted) {
      await _selectCategory(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(realDramaProvider);
    final palette = HomePalette.of(context);
    final wide =
        isWindowsDesktop ||
        TabletLayout.activeOf(context, minWidth: 720) ||
        MediaQuery.sizeOf(context).width >= 840;
    final horizontalPad = wide && isWindowsDesktop ? 20.0 : 12.0;

    return ColoredBox(
      key: const Key('real_drama_channel_view'),
      color: palette.canvas,
      child: Padding(
        padding: EdgeInsets.only(top: widget.topInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _BoardSelectorBar(
              boards: state.boards,
              selectedBoardId: state.selectedBoardId,
              horizontalPad: horizontalPad,
              onSelect: (id) => unawaited(_selectBoard(id)),
            ),
            if (state.activeBoard.hasCategories)
              _CategorySelectorBar(
                options: state.categoryOptions,
                selectedCategoryId: state.selectedCategoryId,
                horizontalPad: horizontalPad,
                onSelect: (id) => unawaited(_selectCategory(id)),
                onOpenAll: () => unawaited(_openCategorySheet(state)),
              ),
            const SizedBox(height: 6),
            Expanded(
              child: _buildBody(
                context,
                state: state,
                palette: palette,
                wide: wide,
                horizontalPad: horizontalPad,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required RealDramaState state,
    required HomePalette palette,
    required bool wide,
    required double horizontalPad,
  }) {
    final accent = palette.eink ? palette.ink : const Color(0xFFFA6725);
    final onAccent = palette.eink ? palette.canvas : Colors.white;

    if (state.error != null && state.items.isEmpty && !state.loading) {
      return Center(
        key: const Key('real_drama_error'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.wifi_off, size: 36, color: palette.muted),
              const SizedBox(height: 12),
              Text(
                state.error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: palette.muted),
              ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: onAccent,
                ),
                onPressed: () =>
                    unawaited(ref.read(realDramaProvider.notifier).refresh()),
                child: const Text('点击重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (state.loading && state.items.isEmpty) {
      return Center(
        key: const Key('real_drama_loading'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.2, color: accent),
            ),
            const SizedBox(height: 12),
            Text(
              '正在加载真人短剧…',
              style: TextStyle(fontSize: 13, color: palette.muted),
            ),
          ],
        ),
      );
    }

    if (state.items.isEmpty) {
      final activeCat = state.activeCategory;
      final isFiltered = activeCat != null && !activeCat.isAll;
      return Center(
        key: const Key('real_drama_empty'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.clapperboard, size: 36, color: palette.muted),
              const SizedBox(height: 12),
              Text(
                isFiltered
                    ? '当前榜单已加载 ${state.rawCount} 部真人剧，暂未匹配到「${activeCat.label}」'
                    : '暂无真人短剧内容',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: palette.muted),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (isFiltered && state.hasMore)
                    OutlinedButton(
                      onPressed: state.loadingMore
                          ? null
                          : () => unawaited(
                              ref.read(realDramaProvider.notifier).loadMore(),
                            ),
                      child: Text(state.loadingMore ? '正在查找…' : '继续加载更多'),
                    ),
                  if (isFiltered)
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: onAccent,
                      ),
                      onPressed: () => unawaited(_selectCategory('')),
                      child: const Text('查看全部题材'),
                    )
                  else
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: onAccent,
                      ),
                      onPressed: () => unawaited(
                        ref.read(realDramaProvider.notifier).refresh(),
                      ),
                      child: const Text('重新加载'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final columns = wide
        ? (MediaQuery.sizeOf(context).width / 190).floor().clamp(3, 9)
        : 3;
    final bottomPad = isWindowsDesktop ? 24.0 : widget.bottomInset + 20.0;

    return RefreshIndicator(
      color: accent,
      onRefresh: () => ref.read(realDramaProvider.notifier).refresh(),
      child: CustomScrollView(
        key: const Key('real_drama_grid'),
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(horizontalPad, 6, horizontalPad, 12),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: wide && isWindowsDesktop ? 12 : 8,
                mainAxisSpacing: 16,
                childAspectRatio: wide ? 0.58 : 0.47,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final item = state.items[index];
                return _RealDramaCard(
                  key: ValueKey('real_drama_card_${item.id}'),
                  item: item,
                  rank: state.selectedCategoryId.isEmpty ? index + 1 : null,
                  onTap: () => widget.onOpenItem(item),
                );
              }, childCount: state.items.length),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: 4, bottom: bottomPad),
              child: _FooterBar(
                loadingMore: state.loadingMore,
                hasMore: state.hasMore,
                accent: accent,
                muted: palette.muted,
                onLoadMore: () =>
                    unawaited(ref.read(realDramaProvider.notifier).loadMore()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BoardSelectorBar extends StatelessWidget {
  const _BoardSelectorBar({
    required this.boards,
    required this.selectedBoardId,
    required this.horizontalPad,
    required this.onSelect,
  });

  final List<RealDramaBoard> boards;
  final String selectedBoardId;
  final double horizontalPad;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = palette.eink ? palette.ink : const Color(0xFFFA6725);
    final selectedBg = palette.eink
        ? palette.ink
        : (palette.dark ? const Color(0x33FA6725) : const Color(0xFFFFF1E8));
    final selectedFg = palette.eink ? palette.canvas : accent;

    return SizedBox(
      key: const Key('real_drama_board_bar'),
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: horizontalPad),
        itemCount: boards.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final board = boards[index];
          final selected = board.id == selectedBoardId;
          return GestureDetector(
            key: Key('real_drama_board_${board.id}'),
            onTap: () => onSelect(board.id),
            behavior: HitTestBehavior.opaque,
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: selected ? selectedBg : palette.soft,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected
                      ? (palette.eink ? palette.ink : const Color(0x66FA6725))
                      : palette.line,
                  width: 0.8,
                ),
              ),
              child: Text(
                board.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? selectedFg : palette.ink,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CategorySelectorBar extends StatelessWidget {
  const _CategorySelectorBar({
    required this.options,
    required this.selectedCategoryId,
    required this.horizontalPad,
    required this.onSelect,
    required this.onOpenAll,
  });

  final List<RealDramaCategoryOption> options;
  final String selectedCategoryId;
  final double horizontalPad;
  final ValueChanged<String> onSelect;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = palette.eink ? palette.ink : const Color(0xFFFA6725);
    final selectedFg = palette.eink ? palette.canvas : accent;
    final selectedBg = palette.eink
        ? palette.ink
        : (palette.dark ? const Color(0x28FA6725) : const Color(0xFFFFF4ED));

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SizedBox(
        key: const Key('real_drama_category_bar'),
        height: 30,
        child: Row(
          children: [
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.only(left: horizontalPad, right: 8),
                itemCount: options.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final option = options[index];
                  final selected = option.id == selectedCategoryId;
                  return GestureDetector(
                    key: Key(
                      'real_drama_cat_${option.id.isEmpty ? 'all' : option.id}',
                    ),
                    onTap: () => onSelect(option.id),
                    behavior: HitTestBehavior.opaque,
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: selected ? selectedBg : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected
                              ? (palette.eink
                                    ? palette.ink
                                    : const Color(0x55FA6725))
                              : palette.line,
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        option.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected ? selectedFg : palette.muted,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: EdgeInsets.only(right: horizontalPad),
              child: GestureDetector(
                key: const Key('real_drama_more_categories'),
                onTap: onOpenAll,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: palette.soft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.line, width: 0.7),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.sliders_horizontal,
                        size: 12,
                        color: palette.ink,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '筛选',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: palette.ink,
                        ),
                      ),
                    ],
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

class _CategoryFilterSheet extends StatelessWidget {
  const _CategoryFilterSheet({
    required this.board,
    required this.selectedCategoryId,
  });

  final RealDramaBoard board;
  final String selectedCategoryId;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final accent = palette.eink ? palette.ink : const Color(0xFFFA6725);
    final selectedBg = palette.eink
        ? palette.ink
        : (palette.dark ? const Color(0x33FA6725) : const Color(0xFFFFF1E8));
    final selectedFg = palette.eink ? palette.canvas : accent;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.7;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '${board.label} · 题材筛选',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: palette.ink,
                    ),
                  ),
                  const Spacer(),
                  if (selectedCategoryId.isNotEmpty)
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(''),
                      child: Text('重置', style: TextStyle(color: accent)),
                    ),
                  IconButton(
                    icon: Icon(LucideIcons.x, size: 18, color: palette.muted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final group in board.categoryGroups) ...[
                        if (group.name.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 10, bottom: 8),
                            child: Text(
                              group.name,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: palette.muted,
                              ),
                            ),
                          ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final opt in group.options)
                              GestureDetector(
                                onTap: () => Navigator.of(context).pop(opt.id),
                                behavior: HitTestBehavior.opaque,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: opt.id == selectedCategoryId
                                        ? selectedBg
                                        : palette.soft,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: opt.id == selectedCategoryId
                                          ? (palette.eink
                                                ? palette.ink
                                                : const Color(0x66FA6725))
                                          : palette.line,
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Text(
                                    opt.label,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: opt.id == selectedCategoryId
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: opt.id == selectedCategoryId
                                          ? selectedFg
                                          : palette.ink,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RealDramaCard extends StatelessWidget {
  const _RealDramaCard({
    super.key,
    required this.item,
    required this.rank,
    required this.onTap,
  });

  final MediaItem item;
  final int? rank;
  final VoidCallback onTap;

  String? get _subtitle {
    final cats = item.categories.take(2).join('·');
    final ep = item.ep.trim();
    final epText = RegExp(r'^\d+$').hasMatch(ep) ? '$ep集' : ep;
    final parts = [if (cats.isNotEmpty) cats, if (epText.isNotEmpty) epText];
    if (parts.isEmpty) return null;
    return parts.join('·');
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final subtitle = _subtitle;
    final rankValue = rank;
    final tagText = item.badge.trim();

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x0A000000),
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) => StoryCover(
                        item: item,
                        cacheWidth: (constraints.maxWidth * pixelRatio).ceil(),
                        alignment: Alignment.topCenter,
                      ),
                    ),
                    if (rankValue != null && rankValue <= 99)
                      Positioned(
                        top: 6,
                        left: 6,
                        child: _RankBadge(rank: rankValue, eink: palette.eink),
                      ),
                    if (tagText.isNotEmpty)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xB3000000),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            tagText,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.dark
                              ? palette.line
                              : const Color(0x0F000000),
                          width: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.25,
              color: palette.ink,
            ),
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  color: palette.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RankBadge extends StatelessWidget {
  const _RankBadge({required this.rank, required this.eink});

  final int rank;
  final bool eink;

  @override
  Widget build(BuildContext context) {
    final bg = eink
        ? Colors.black
        : switch (rank) {
            1 => const Color(0xE6E53935),
            2 => const Color(0xE6FB8C00),
            3 => const Color(0xE6D89614),
            _ => const Color(0xAD18181B),
          };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        'TOP $rank',
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: Colors.white,
          height: 1.2,
        ),
      ),
    );
  }
}

class _FooterBar extends StatelessWidget {
  const _FooterBar({
    required this.loadingMore,
    required this.hasMore,
    required this.accent,
    required this.muted,
    required this.onLoadMore,
  });

  final bool loadingMore;
  final bool hasMore;
  final Color accent;
  final Color muted;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (loadingMore) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8),
              Text('正在加载更多真人剧…', style: TextStyle(fontSize: 12, color: muted)),
            ],
          ),
        ),
      );
    }
    if (!hasMore) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            '已到底部 · 全程无 AI 剧混入',
            style: TextStyle(fontSize: 12, color: muted),
          ),
        ),
      );
    }
    return Center(
      child: TextButton(
        onPressed: onLoadMore,
        child: Text('加载更多', style: TextStyle(fontSize: 12, color: muted)),
      ),
    );
  }
}
