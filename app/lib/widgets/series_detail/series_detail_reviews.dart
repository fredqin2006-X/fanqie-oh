import '../../services/poster_cache.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../services/desktop_platform.dart';
import '../../models/book_detail.dart' show formatCounter;
import '../../models/playlet_comment.dart';
import '../../services/api_client.dart';
import '../app_ui/app_ui_scope.dart';
import '../comment_emoji.dart';
import '../copyable_text.dart';
import '../home/home_cell_blocks.dart' show HomeBlockMore;
import '../home/home_design.dart';
import 'series_detail_common.dart';

/// 剧评：头部 `剧评 · 952` + 右侧「全部 ›」，下面是竖排的评论行。
///
/// 版式稿：行内 22dp 头像 + 12sp 昵称 + 紧跟其后的 12sp 相对时间（8dp 间距，
/// 不推到右边缘），正文 13/1.5 最多 4 行，行间 1px 分隔线。桌面只保留最大
/// 宽度，不铺满整屏。
class SeriesDetailReviews extends StatelessWidget {
  const SeriesDetailReviews({
    super.key,
    required this.comments,
    required this.total,
    required this.loading,
    required this.failed,
    required this.onRetry,
    required this.onShowAll,
  });

  static const maxListWidth = 420.0;

  final List<PlayletComment> comments;
  final int total;
  final bool loading;
  final bool failed;
  final VoidCallback onRetry;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return SeriesSection(
      key: const ValueKey('series-detail-comment-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SeriesSectionHeader(
            title: total > 0 ? '剧评 · ${formatCounter('$total')}' : '剧评',
            action: comments.isEmpty
                ? null
                : HomeBlockMore(
                    key: const ValueKey('series-detail-comments-all'),
                    onTap: onShowAll,
                    label: '全部',
                  ),
          ),
          _body(context, palette),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, HomePalette palette) {
    if (loading) return const SeriesDetailSkeleton();
    if (failed) {
      return SeriesRetryInline(message: '剧评加载失败', onRetry: onRetry);
    }
    if (comments.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          '暂无剧评',
          key: const ValueKey('series-detail-comments-empty'),
          style: TextStyle(fontSize: 13, color: palette.muted),
        ),
      );
    }
    final cardMode = !isWindowsDesktop && AppUiScope.isClassic(context);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWindowsDesktop || cardMode ? double.infinity : maxListWidth,
      ),
      child: Column(
        key: const ValueKey('series-detail-comment-list'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < comments.length; i++)
            _row(
              palette,
              comments[i],
              last: i == comments.length - 1,
              cardMode: cardMode,
            ),
        ],
      ),
    );
  }

  Widget _row(
    HomePalette palette,
    PlayletComment comment, {
    required bool last,
    required bool cardMode,
  }) {
    final ink = isWindowsDesktop ? Colors.white : palette.ink;
    final muted = isWindowsDesktop ? Colors.white54 : palette.muted;
    return Container(
      padding: EdgeInsets.symmetric(
        vertical: isWindowsDesktop
            ? 16
            : cardMode
            ? 12
            : 10,
        horizontal: isWindowsDesktop ? 16 : 0,
      ),
      margin: isWindowsDesktop ? const EdgeInsets.only(bottom: 10) : null,
      decoration: BoxDecoration(
        color: isWindowsDesktop ? const Color(0xff15161b) : null,
        borderRadius: isWindowsDesktop ? BorderRadius.circular(12) : null,
        border: isWindowsDesktop
            ? Border.all(color: const Color(0xff2a2b33))
            : last
            ? null
            : Border(
                bottom: BorderSide(
                  color: palette.line,
                  width: cardMode ? 0.6 : 1,
                ),
              ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: cardMode ? 24 : 22,
                height: cardMode ? 24 : 22,
                decoration: BoxDecoration(
                  color: isWindowsDesktop
                      ? const Color(0xff292a31)
                      : palette.soft,
                  shape: BoxShape.circle,
                  border: palette.eink ? Border.all(color: palette.line) : null,
                ),
                clipBehavior: Clip.antiAlias,
                alignment: Alignment.center,
                child: comment.userAvatar.isEmpty
                    ? _initial(palette, comment)
                    : CachedNetworkImage(
                        cacheManager: PosterCache.instance,
                        memCacheWidth: 72,
                        fadeInDuration: Duration.zero,
                        fadeOutDuration: Duration.zero,
                        imageUrl: ApiClient.instance.absoluteUrl(
                          comment.userAvatar,
                        ),
                        fit: BoxFit.cover,
                        errorWidget: (_, _, _) => _initial(palette, comment),
                      ),
              ),
              const SizedBox(width: 8),
              if (cardMode)
                Expanded(
                  child: Text(
                    comment.userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: ink,
                    ),
                  ),
                )
              else
                Flexible(
                  child: Text(
                    comment.userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: ink),
                  ),
                ),
              const SizedBox(width: 8),
              Text(
                relativeTime(comment.createdAt),
                style: TextStyle(fontSize: cardMode ? 11.5 : 12, color: muted),
              ),
            ],
          ),
          SizedBox(height: cardMode ? 6 : 4),
          // #477：剧评正文也可长按选中复制。
          CopyableText(
            comment.text,
            child: CommentEmojiText(
              text: comment.text,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: cardMode ? 13.5 : 13,
                height: cardMode ? 1.55 : 1.5,
                color: ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _initial(HomePalette palette, PlayletComment comment) => Text(
    comment.userName.isEmpty
        ? '?'
        : String.fromCharCode(comment.userName.runes.first),
    style: TextStyle(
      fontSize: 11,
      color: isWindowsDesktop ? Colors.white : palette.ink,
    ),
  );
}

/// 相对时间：刚刚 / N 分钟前 / N 小时前 / N 天前，超过 30 天给日期。
String relativeTime(DateTime? time) {
  if (time == null) return '';
  final local = time.toLocal();
  final diff = DateTime.now().difference(local);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}
