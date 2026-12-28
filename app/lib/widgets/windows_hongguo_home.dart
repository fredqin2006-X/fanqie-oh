import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/media_item.dart';
import '../pages/home_provider.dart';
import 'home/home_media_card.dart' show StoryCover;

// Both wings reuse the existing feed notifier, including its cache and cursors.
final windowsDramaWing = NotifierProvider.autoDispose<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: dramaTabIndex,
    usesLocalTabs: true,
    keepManjuInVideoFeed: true,
  ),
);
final windowsComicWing = NotifierProvider.autoDispose<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: HomeNotifier.tabs.indexOf('漫剧'),
    usesLocalTabs: true,
  ),
);

class WindowsHongguoHome extends ConsumerStatefulWidget {
  const WindowsHongguoHome({
    super.key,
    required this.channels,
    required this.onChannel,
    required this.onBrowseAll,
    required this.onSearch,
    required this.onRank,
    required this.onCategory,
    required this.onOpen,
  });
  final List<String> channels;
  final ValueChanged<int> onChannel;
  final VoidCallback onBrowseAll;
  final VoidCallback onSearch;
  final VoidCallback onRank;
  final VoidCallback onCategory;
  final ValueChanged<MediaItem> onOpen;
  @override
  ConsumerState<WindowsHongguoHome> createState() => _WindowsHongguoHomeState();
}

class _WindowsHongguoHomeState extends ConsumerState<WindowsHongguoHome> {
  bool _initialLoading = true;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      if (!mounted) return;
      try {
        await Future.wait([
          _loadDramaWingWithTopUp(),
          ref.read(windowsComicWing.notifier).load(),
        ]);
      } finally {
        if (mounted) setState(() => _initialLoading = false);
      }
    });
  }

  Future<void> _loadDramaWingWithTopUp({bool manualRefresh = false}) async {
    final notifier = ref.read(windowsDramaWing.notifier);
    await notifier.load(manualRefresh: manualRefresh);
    for (var step = 0; step < 3; step++) {
      if (!mounted) return;
      final state = ref.read(windowsDramaWing);
      final liveCount = state.items
          .where((item) => item.isLiveActionDrama)
          .length;
      if (liveCount >= 4 || !state.hasMore || state.error != null) break;
      await notifier.loadMore();
    }
  }

  void _reload() {
    unawaited(_loadDramaWingWithTopUp(manualRefresh: true));
    unawaited(ref.read(windowsComicWing.notifier).load(manualRefresh: true));
  }

  @override
  Widget build(BuildContext context) {
    final drama = ref.watch(windowsDramaWing);
    final comic = ref.watch(windowsComicWing);
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: Material(
        key: const Key('windows-hongguo-home'),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = math.max(720.0, constraints.maxHeight);
            final cardWidth = (width * .155).clamp(90.0, 210.0);
            final cardHeight = cardWidth * 1.38;
            final lowerCardTop = math
                .min(.635, (height - cardHeight - 16) / height)
                .toDouble();
            return SingleChildScrollView(
              child: SizedBox(
                height: height,
                child: Stack(
                  children: [
                    const Positioned.fill(
                      child: CustomPaint(painter: _OrbitBackground()),
                    ),
                    for (var wing = 0; wing < 2; wing++) ...[
                      Positioned(
                        left: width * (wing == 0 ? .055 : .765),
                        top: height * .19,
                        child: _WingLabel(comic: wing == 1),
                      ),
                      for (var i = 0; i < 4; i++)
                        Positioned(
                          left:
                              width *
                              (wing == 0
                                  ? [.055, .275, .095, .28][i]
                                  : [.58, .775, .565, .765][i]),
                          top:
                              height *
                              (wing == 0
                                  ? [.235, .055, lowerCardTop, lowerCardTop][i]
                                  : [
                                      .055,
                                      .235,
                                      lowerCardTop,
                                      lowerCardTop,
                                    ][i]),
                          width: cardWidth,
                          height: cardHeight,
                          child: _wingCard(
                            wing == 0 ? drama : comic,
                            wing,
                            i,
                            initialLoading: _initialLoading,
                          ),
                        ),
                    ],
                    Positioned(
                      top: height * .425,
                      left: width * .31,
                      right: width * .31,
                      child: Column(
                        children: [
                          Container(
                            height: 56,
                            decoration: BoxDecoration(
                              color: const Color(0xee17181e),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: Colors.white24),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x16000000),
                                  blurRadius: 28,
                                  offset: Offset(0, 12),
                                ),
                              ],
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(24),
                                    onTap: widget.onSearch,
                                    child: const Padding(
                                      padding: EdgeInsets.all(16),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.search,
                                            color: Colors.white70,
                                            size: 20,
                                          ),
                                          SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              '搜索短剧、漫剧、演员…',
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '刷新双星',
                                  onPressed: _reload,
                                  icon: const Icon(
                                    Icons.refresh,
                                    color: Colors.white60,
                                    size: 18,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '排行榜',
                                  onPressed: widget.onRank,
                                  icon: const Icon(
                                    Icons.trending_up,
                                    color: Colors.white60,
                                    size: 18,
                                  ),
                                ),
                                IconButton(
                                  tooltip: '分类',
                                  onPressed: widget.onCategory,
                                  icon: const Icon(
                                    Icons.grid_view,
                                    color: Colors.white60,
                                    size: 18,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 2,
                            runSpacing: 4,
                            children: [
                              const Chip(
                                label: Text('双星'),
                                visualDensity: VisualDensity.compact,
                              ),
                              for (var i = 0; i < widget.channels.length; i++)
                                TextButton(
                                  style: TextButton.styleFrom(
                                    foregroundColor: const Color(0xffa9a0b3),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                  ),
                                  onPressed: () => widget.onChannel(i),
                                  child: Text(widget.channels[i]),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      bottom: 12,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: TextButton(
                          onPressed: widget.onBrowseAll,
                          child: const Text(
                            '浏览全部短剧与漫剧',
                            style: TextStyle(color: Color(0xff99909f)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _wingCard(
    HomeState state,
    int wing,
    int index, {
    required bool initialLoading,
  }) {
    final items = state.items
        .where((item) => wing == 0 ? item.isLiveActionDrama : item.isManjuOrAi)
        .toList();
    if (index >= items.length) {
      return Container(
        decoration: BoxDecoration(
          color: wing == 0
              ? const Color(0x0a24242a)
              : Colors.white.withValues(alpha: .04),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Center(
          child: state.isLoading || initialLoading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: () => unawaited(
                    wing == 0
                        ? _loadDramaWingWithTopUp(manualRefresh: true)
                        : ref
                              .read(windowsComicWing.notifier)
                              .load(manualRefresh: true),
                  ),
                  child: Text(
                    state.error != null ? '加载失败 · 重试' : '暂无内容 · 刷新',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: wing == 0 ? Colors.black45 : Colors.white54,
                    ),
                  ),
                ),
        ),
      );
    }
    final item = items[index];
    return Semantics(
      button: true,
      label: '打开${item.title}',
      child: Material(
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        elevation: 10,
        shadowColor: const Color(0x44000000),
        color: const Color(0xff24242c),
        child: InkWell(
          onTap: () => widget.onOpen(item),
          child: Stack(
            fit: StackFit.expand,
            children: [
              StoryCover(item: item, cacheWidth: 420),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xee000000)],
                  ),
                ),
              ),
              Positioned(
                left: 12,
                right: 10,
                bottom: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    if (item.ep.isNotEmpty)
                      Text(
                        '● ${item.ep}',
                        style: TextStyle(
                          color: wing == 0
                              ? const Color(0xffff8d81)
                              : const Color(0xffa58aff),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WingLabel extends StatelessWidget {
  const _WingLabel({required this.comic});
  final bool comic;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(
      color: comic ? const Color(0xff181521) : Colors.white,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(
        color: comic ? const Color(0xff3c3158) : const Color(0xfff3d9d6),
      ),
    ),
    child: Text(
      comic ? '● 漫剧翼' : '● 真人剧翼',
      style: TextStyle(
        color: comic ? const Color(0xffbda3ff) : const Color(0xffd55d50),
        fontSize: 12,
      ),
    ),
  );
}

class _OrbitBackground extends CustomPainter {
  const _OrbitBackground();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff09080f),
    );
    final left = Path()
      ..lineTo(size.width * .62, 0)
      ..lineTo(size.width * .39, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      left,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xfff3f3f7), Color(0xfffff4f0)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_OrbitBackground oldDelegate) => false;
}
