import '../../services/poster_cache.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../app_ui/app_ui_scope.dart';
import '../copyable_text.dart';
import '../home/home_design.dart';
import '../settings/settings_widgets.dart';
import 'series_detail_theme.dart';

/// 头部：封面、标题、`全80集 · 8.7万次播放`、分类标签，紧接播放 / 收藏。
///
/// 尺寸照版式稿右机的渲染结果：外边距 4/16，封面 96×136 圆角 6；标题是
/// 浏览器默认 `h1` 的样子（26sp / 1.5 行高 / 上下各 0.67em ≈ 17.4 外边距），
/// 所以它比封面低一截、也比封面的字更大；状态行 12（1.5 行高），标签 11
/// （1.5 行高，胶囊高 20.5）；动作行上距 14、间距 8、高 40。
class SeriesDetailHero extends StatelessWidget {
  const SeriesDetailHero({
    super.key,
    required this.title,
    required this.coverUrl,
    required this.statusLine,
    required this.categories,
    required this.playLabel,
    required this.playEnabled,
    required this.onPlay,
    required this.saved,
    required this.shelfEnabled,
    required this.shelfBusy,
    required this.onToggleShelf,
  });

  final String title;

  /// 已解析成绝对地址；空串表示没有封面。
  final String coverUrl;
  final String statusLine;
  final List<String> categories;
  final String playLabel;
  final bool playEnabled;
  final VoidCallback onPlay;
  final bool saved;
  final bool shelfEnabled;
  final bool shelfBusy;
  final VoidCallback onToggleShelf;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (AppUiScope.isClassic(context)) {
      return _buildCardHero(palette);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _cover(palette),
              const SizedBox(width: 14),
              Expanded(child: _titleColumn(palette)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: _actions(palette),
        ),
      ],
    );
  }

  Widget _buildCardHero(HomePalette palette) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: SurfacePanel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _cover(palette, radius: 10, width: 90, height: 126),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CopyableText(
                      title,
                      textKey: const ValueKey('series-detail-title'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18.5,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: palette.ink,
                      ),
                    ),
                    if (statusLine.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        statusLine,
                        key: const ValueKey('series-detail-status'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: palette.muted,
                        ),
                      ),
                    ],
                    if (categories.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        key: const ValueKey('series-detail-categories'),
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final name in categories)
                            _tag(palette, name, radius: 8),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _actions(palette, card: true),
        ],
      ),
    ),
  );

  Widget _titleColumn(HomePalette palette) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        // 浏览器 `h1` 默认 margin-block: 0.67em（26sp → 17.4）。
        padding: const EdgeInsets.symmetric(vertical: 17.4),
        // #477：剧名可长按复制（交互取舍见 CopyableText）。
        child: CopyableText(
          title,
          textKey: const ValueKey('series-detail-title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 26,
            height: 1.5,
            fontWeight: FontWeight.w700,
            color: palette.ink,
          ),
        ),
      ),
      if (statusLine.isNotEmpty)
        Text(
          statusLine,
          key: const ValueKey('series-detail-status'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, height: 1.5, color: palette.muted),
        ),
      if (categories.isNotEmpty) ...[
        const SizedBox(height: 10),
        Wrap(
          key: const ValueKey('series-detail-categories'),
          spacing: 6,
          runSpacing: 6,
          children: [for (final name in categories) _tag(palette, name)],
        ),
      ],
    ],
  );

  Widget _tag(HomePalette palette, String name, {double radius = 99}) =>
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: 9,
          vertical: radius < 99 ? 3 : 2,
        ),
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(radius),
          border: palette.eink ? Border.all(color: palette.line) : null,
        ),
        child: Text(
          name,
          style: TextStyle(fontSize: 11.5, height: 1.4, color: palette.muted),
        ),
      );

  Widget _cover(
    HomePalette palette, {
    double radius = 6,
    double width = 96,
    double height = 136,
  }) => Container(
    width: width,
    height: height,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      border: palette.eink ? Border.all(color: palette.line) : null,
    ),
    child: coverUrl.isEmpty
        ? ColoredBox(
            color: palette.soft,
            child: Icon(LucideIcons.clapperboard, color: palette.muted),
          )
        : CachedNetworkImage(
            cacheManager: PosterCache.instance,
            memCacheWidth: (width * 3).ceil(),
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            imageUrl: coverUrl,
            fit: BoxFit.cover,
            errorWidget: (_, _, _) => ColoredBox(
              color: palette.soft,
              child: Icon(LucideIcons.clapperboard, color: palette.muted),
            ),
          ),
  );

  Widget _actions(HomePalette palette, {bool card = false}) {
    final OutlinedBorder shape = card
        ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))
        : const StadiumBorder();
    final minHeight = card ? 44.0 : 40.0;
    return Row(
      key: const ValueKey('series-detail-actions'),
      children: [
        Expanded(
          child: FilledButton(
            key: const ValueKey('series-detail-play-button'),
            onPressed: playEnabled ? onPlay : null,
            style: FilledButton.styleFrom(
              backgroundColor: seriesAccent(palette),
              foregroundColor: seriesOnAccent(palette),
              disabledBackgroundColor: palette.soft,
              disabledForegroundColor: palette.muted,
              elevation: 0,
              minimumSize: Size(0, minHeight),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: shape,
              textStyle: TextStyle(
                fontSize: card ? 14 : 13,
                fontWeight: card ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(LucideIcons.play, size: 17),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    playLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        OutlinedButton(
          key: const ValueKey('series-detail-fav-button'),
          onPressed: shelfBusy || !shelfEnabled ? null : onToggleShelf,
          style: OutlinedButton.styleFrom(
            foregroundColor: card && saved ? palette.muted : palette.ink,
            backgroundColor: card && saved ? palette.soft : palette.surface,
            disabledForegroundColor: palette.muted,
            side: BorderSide(
              color: palette.line,
              width: palette.eink ? 1 : 0.6,
            ),
            minimumSize: Size(0, minHeight),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: shape,
            textStyle: TextStyle(
              fontSize: card ? 13.5 : 13,
              fontWeight: FontWeight.w500,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.star, size: 16),
              const SizedBox(width: 5),
              Text(saved ? '已收藏' : '收藏'),
            ],
          ),
        ),
      ],
    );
  }
}
