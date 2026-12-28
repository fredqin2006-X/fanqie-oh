import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';

import '../../models/book_comment.dart';
import '../../models/book_detail.dart';
import '../../services/poster_cache.dart';
import '../app_ui/app_ui_scope.dart';
import '../author_liked_badge.dart';
import '../comment_byline.dart';
import '../comment_emoji.dart';
import '../copyable_text.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';
import '../settings/settings_widgets.dart';
import '../wenku/wenku_ui.dart';
import 'detail_comment_tile.dart';
import 'detail_states.dart';

export 'detail_comment_tile.dart' show DetailCommentTile, ReviewReplyLoader;

/// Review block: the `书评` section heading with the single 「全部」 entry, then
/// the newest three reviews, each clamped to four lines.
///
/// Upstream has no review list on its detail page (reviews live behind
/// `BookCommunityActions`), so the section keeps fqapp's content and adopts the
/// shared section/row rhythm. 档案 uses the 18sp `ArchiveSection` + glass
/// `全部` button from `wenku_archive.dart`; 经典 uses the old 15sp
/// `DetailSectionHeader` and a plain `条数 · 全部 ›` pressable. Both share the
/// same page/comments and the same open-all / load-more callbacks. The
/// aggregate rating card stays gone: the detail page shows the rating once, in
/// the hero. Renders nothing when there are no reviews at all.
class DetailReviews extends StatelessWidget {
  final BookCommentPage page;
  final BookDetail? detail;
  final VoidCallback? onLoadMore;
  final VoidCallback? onOpenAll;
  final bool loadingMore;

  /// The book whose reviews these are.
  final String bookId;

  /// True when the caller already supplies the page gutter (the ported detail
  /// page pads its whole sliver); false adds fqapp's 16dp gutter itself.
  final bool flush;

  /// 分组卡片模式：收进一张纯白分组卡片内，头部单行收口、条间缩进细线。
  final bool card;

  const DetailReviews({
    super.key,
    required this.page,
    this.detail,
    this.onLoadMore,
    this.onOpenAll,
    this.loadingMore = false,
    this.bookId = '',
    this.flush = false,
    this.card = false,
  });

  @override
  Widget build(BuildContext context) {
    if (page.isEmpty && page.totalCount == 0) return const SizedBox.shrink();
    final totalCount = page.totalCount > 0
        ? page.totalCount
        : page.comments.length;
    final displayed = onOpenAll != null
        ? page.comments.take(3).toList()
        : page.comments;
    final action = onOpenAll ?? (loadingMore ? null : onLoadMore);
    final countLabel = '${formatCount(totalCount)} 条';
    if (card) {
      return _buildCardReviews(context, countLabel, action, displayed);
    }
    final horizontal = flush ? 0.0 : homeGutter;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (AppUiScope.isClassic(context))
          // The classic header owns the section gutter (15sp title, plain
          // `条数 · 全部 ›`), so it is not wrapped in the block's own padding.
          _ClassicReviewsHeader(
            countLabel: countLabel,
            action: action,
            loadingMore: loadingMore,
            horizontal: horizontal,
          )
        else
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: Row(
              key: const Key('detail_reviews_header'),
              children: [
                Expanded(
                  child: ArchiveSection(
                    title: '书评',
                    code: '03 / REVIEWS',
                    subtitle: countLabel,
                  ),
                ),
                if (action == null)
                  Text(
                    countLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  )
                else
                  GlassTextButton(
                    key: const Key('detail_reviews_more'),
                    compact: true,
                    onPressed: action,
                    child: loadingMore
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const AppText('全部'),
                  ),
              ],
            ),
          ),
        if (page.comments.isNotEmpty)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: Column(
              children: [
                for (var i = 0; i < displayed.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      color: AppUiScope.isClassic(context)
                          ? HomePalette.of(context).line
                          : Theme.of(context).dividerColor,
                    ),
                  _PreviewReview(
                    key: ValueKey('detail_review_${displayed[i].id}'),
                    comment: displayed[i],
                    bookAuthorId: detail?.author.id ?? '',
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildCardReviews(
    BuildContext context,
    String countLabel,
    VoidCallback? action,
    List<BookComment> displayed,
  ) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        flush ? 0 : homeGutter,
        12,
        flush ? 0 : homeGutter,
        0,
      ),
      child: SurfacePanel(
        ink: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              key: const Key('detail_reviews_header'),
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          '书评',
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.3,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            countLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (action != null)
                    HomePressable(
                      key: const Key('detail_reviews_more'),
                      semanticLabel: '查看全部书评',
                      onTap: action,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 6,
                        ),
                        child: loadingMore
                            ? SizedBox.square(
                                dimension: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.muted,
                                ),
                              )
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '全部',
                                    style: TextStyle(
                                      color: palette.muted,
                                      fontSize: 12.5,
                                      height: 1.3,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    LucideIcons.chevron_right,
                                    size: 15,
                                    color: palette.muted,
                                  ),
                                ],
                              ),
                      ),
                    ),
                ],
              ),
            ),
            if (displayed.isNotEmpty) ...[
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: palette.line,
              ),
              for (var i = 0; i < displayed.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: palette.line,
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _PreviewReview(
                    key: ValueKey('detail_review_${displayed[i].id}'),
                    comment: displayed[i],
                    bookAuthorId: detail?.author.id ?? '',
                    card: true,
                  ),
                ),
              ],
              const SizedBox(height: 4),
            ],
          ],
        ),
      ),
    );
  }
}

/// Old `书评` heading: 15sp `DetailSectionHeader` with `条数 · 全部 ›` as a
/// plain pressable, exactly the pre-#291 block. No glass, no archive code.
class _ClassicReviewsHeader extends StatelessWidget {
  const _ClassicReviewsHeader({
    required this.countLabel,
    required this.action,
    required this.loadingMore,
    required this.horizontal,
  });

  final String countLabel;
  final VoidCallback? action;
  final bool loadingMore;

  /// Section gutter, once: the rows below use the same value.
  final double horizontal;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final action = this.action;
    final label = action == null ? countLabel : '$countLabel · 全部 ›';
    final style = TextStyle(color: palette.muted, fontSize: 12);
    return DetailSectionHeader(
      key: const Key('detail_reviews_header'),
      title: '书评',
      padding: EdgeInsets.fromLTRB(horizontal, homeSectionGap, horizontal, 10),
      action: action == null
          ? Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            )
          : HomePressable(
              key: const Key('detail_reviews_more'),
              semanticLabel: '查看全部书评',
              onTap: action,
              borderRadius: BorderRadius.circular(6),
              child: loadingMore
                  ? const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
            ),
    );
  }
}

/// Compact review row used on the detail page.
///
/// Upstream rhythm: 22dp round avatar, 12dp name with a muted `★ 10`, then the
/// review clamped to four lines. Likes, replies and the score summary stay in
/// the 「全部书评」 sheet, not in the preview.
class _PreviewReview extends StatelessWidget {
  final BookComment comment;
  final String bookAuthorId;
  final bool card;
  const _PreviewReview({
    super.key,
    required this.comment,
    required this.bookAuthorId,
    this.card = false,
  });

  @override
  Widget build(BuildContext context) {
    if (comment.collapsedByServer) {
      return DetailCommentTile(comment: comment, bookAuthorId: bookAuthorId);
    }

    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final score = comment.score;
    final scoreLabel = score == score.roundToDouble()
        ? score.toInt().toString()
        : score.toString();
    return Padding(
      padding: EdgeInsets.symmetric(vertical: card ? 12 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _avatar(context),
              const SizedBox(width: 8),
              Expanded(
                child: CommentByline(
                  name: AppText(
                    comment.userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: card ? palette.ink : scheme.onSurface,
                      fontSize: card ? 13 : 12,
                      fontWeight: card ? FontWeight.w500 : null,
                      height: 1.4,
                    ),
                  ),
                  userId: comment.userId,
                  bookAuthorId: bookAuthorId,
                  trailing: [
                    if (comment.authorLiked)
                      AuthorLikedBadge(
                        key: ValueKey(
                          'detail_preview_author_liked_${comment.id}',
                        ),
                        mutedColor: card
                            ? palette.muted
                            : scheme.onSurfaceVariant,
                      ),
                  ],
                ),
              ),
              if (comment.score > 0) ...[
                const SizedBox(width: 8),
                AppText(
                  '★ $scoreLabel',
                  style: TextStyle(
                    color: card ? palette.muted : scheme.onSurfaceVariant,
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: card ? 6 : 4),
          if (comment.text.isNotEmpty)
            // #477：书评正文同样长按选中复制；表情句仍交给 CommentEmojiText 渲染。
            CopyableText(
              comment.text,
              child: CommentEmojiText(
                key: ValueKey('detail_review_text_${comment.id}'),
                text: comment.text,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: card ? palette.ink : scheme.onSurface,
                  fontSize: card ? 13.5 : 13,
                  height: card ? 1.55 : 1.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 22dp round avatar showing the first character of the name.
  Widget _avatar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = comment.userName.trim();
    final fallback = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Text(
          name.isEmpty ? '读' : name.substring(0, 1),
          textScaler: TextScaler.noScaling,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
        ),
      ),
    );
    final avatar = comment.userAvatar;
    return ClipOval(
      child: SizedBox.square(
        dimension: 22,
        child: avatar.isEmpty
            ? fallback
            : CachedNetworkImage(
                cacheManager: PosterCache.instance,
                imageUrl: avatar,
                fit: BoxFit.cover,
                memCacheWidth: 44,
                errorWidget: (context, _, _) => fallback,
              ),
      ),
    );
  }
}
