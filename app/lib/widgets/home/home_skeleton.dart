import 'package:flutter/material.dart';

import 'home_archive.dart';
import 'home_design.dart';
import 'home_shelf.dart';

/// Shared pulsing skeleton shell reused by both archive and classic home views.
class HomeSkeletonFrame extends StatefulWidget {
  const HomeSkeletonFrame({
    super.key,
    required this.loadingStatus,
    this.showLoadingStatus = false,
    required this.continueRow,
    required this.sectionHeader,
    required this.card,
  });

  final String loadingStatus;
  final bool showLoadingStatus;
  final Widget continueRow;
  final Widget sectionHeader;
  final Widget card;

  @override
  State<HomeSkeletonFrame> createState() => _HomeSkeletonFrameState();
}

class _HomeSkeletonFrameState extends State<HomeSkeletonFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      if (_pulse.isAnimating) _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final body = Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showLoadingStatus)
            Padding(
              padding: const EdgeInsets.fromLTRB(homeGutter, 8, homeGutter, 4),
              child: Semantics(
                key: const ValueKey('home-loading-status'),
                liveRegion: true,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: palette.accentText,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      widget.loadingStatus,
                      style: TextStyle(fontSize: 13, color: palette.muted),
                    ),
                  ],
                ),
              ),
            ),
          widget.continueRow,
          Padding(
            padding: const EdgeInsets.fromLTRB(
              homeGutter,
              homeSectionGap,
              homeGutter,
              homeHeaderGap,
            ),
            child: widget.sectionHeader,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: homeGutter),
            child: Column(
              children: [
                for (var row = 0; row < 2; row++) ...[
                  if (row > 0) const SizedBox(height: 20),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var column = 0; column < 3; column++) ...[
                        if (column > 0) const SizedBox(width: homeGridGap),
                        Expanded(child: widget.card),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    if (!animate) return body;
    return FadeTransition(
      opacity: Tween<double>(
        begin: 0.6,
        end: 1,
      ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
      child: body,
    );
  }
}

class HomeSkeletonBar extends StatelessWidget {
  const HomeSkeletonBar({super.key, this.height, this.width, this.radius = 3});

  final double? height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

class HomeSkeleton extends StatelessWidget {
  const HomeSkeleton({
    super.key,
    this.loadingStatus = '正在加载内容…',
    this.showLoadingStatus = false,
  });

  final String loadingStatus;
  final bool showLoadingStatus;

  @override
  Widget build(BuildContext context) => HomeSkeletonFrame(
    loadingStatus: loadingStatus,
    showLoadingStatus: showLoadingStatus,
    continueRow: _ContinueSkeleton(),
    sectionHeader: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSkeletonBar(width: 68, height: 8, radius: 2),
        SizedBox(height: 7),
        HomeSkeletonBar(width: 112, height: 20, radius: 3),
      ],
    ),
    card: _CardSkeleton(),
  );
}

class _ContinueSkeleton extends StatelessWidget {
  const _ContinueSkeleton();

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 10, homeGutter, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(homePanelRadius),
        ),
        child: const Row(
          children: [
            HomeSkeletonBar(width: 52, height: 11, radius: 2),
            SizedBox(width: 8),
            Expanded(child: HomeSkeletonBar(height: 12, radius: 2)),
          ],
        ),
      ),
    );
  }
}

class _CardSkeleton extends StatelessWidget {
  const _CardSkeleton();

  @override
  Widget build(BuildContext context) {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 5 / 7,
          child: HomeSkeletonBar(radius: homeCoverRadius),
        ),
        SizedBox(height: 8),
        HomeSkeletonBar(height: homeCardTitleSize, radius: 2),
        SizedBox(height: 5),
        FractionallySizedBox(
          widthFactor: 0.36,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: 8, radius: 1.5),
        ),
        SizedBox(height: 4),
        FractionallySizedBox(
          widthFactor: 0.5,
          alignment: Alignment.centerLeft,
          child: HomeSkeletonBar(height: homeCardMetaSize, radius: 2),
        ),
      ],
    );
  }
}
