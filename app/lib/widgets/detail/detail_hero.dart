import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';
import '../../models/book_detail.dart';
import '../../models/media_item.dart';
import '../copyable_text.dart';
import '../home/home_design.dart';
import '../settings/settings_widgets.dart';
import 'detail_cover_tile.dart';
import 'detail_style.dart';

/// Detail-page masthead: the cover on the left with the title, the author /
/// category meta line, the single rating, the rank pill, the update line and
/// the tags stacked to its right.
///
/// Mockup: 6/16 padding, a 14 gap, a 19/1.3 title, and a 5dp gap between the
/// rows of `.hcol`. Each row appears only when it has data. The title
/// deliberately has no `maxLines` so it always wraps in full rather than
/// truncating.
class DetailHero extends StatelessWidget {
  final MediaItem item;
  final BookDetail? detail;

  /// Opens the author's home. Only called when the payload carried an id.
  final VoidCallback? onOpenAuthor;

  /// Last chapter title used by the `更新至 …` line; the page resolves it from
  /// `BookDetail.lastChapterTitle` or the directory.
  final String? lastChapterTitle;

  /// 桌面两栏布局：去掉顶部色块，封面放大并整体居中。
  final bool desktop;
  final bool compactDesktop;

  /// Keeps the desktop cover beside its metadata when the masthead has a
  /// separate statistics rail.
  final bool horizontalDesktop;

  /// 经典手机版排版:标签用整宽 Wrap 排在封面+元信息区下方,不再被元信息列
  /// 的 20.5dp 裁剪框切掉。默认 false,档案与桌面栏保持原样。
  final bool tagsBelowCover;

  /// 分组卡片模式：将封面、精简元信息、核心指标条与标签收进一张纯白卡片。
  final bool card;

  const DetailHero({
    super.key,
    required this.item,
    this.detail,
    this.onOpenAuthor,
    this.lastChapterTitle,
    this.desktop = false,
    this.compactDesktop = false,
    this.horizontalDesktop = false,
    this.tagsBelowCover = false,
    this.card = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (card) return _buildCardHero(context, palette);
    final title = detail?.title.isNotEmpty == true ? detail!.title : item.title;
    // A 3x accessibility scale cannot fit a cover beside the text on a narrow
    // phone, so the masthead stacks instead of squeezing both into one row.
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 26;
    final centered = desktop && !compactDesktop && !horizontalDesktop;
    final tags = detail?.tags ?? const <String>[];
    final rows = _rows(
      palette,
      centered: centered,
      includeTags: !tagsBelowCover,
    );
    // #477：书名与作者支持长按复制（具体交互与中文选区的取舍见 CopyableText）。
    final info = Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 1),
          child: CopyableText(
            title,
            textKey: const Key('detail_book_title'),
            style: TextStyle(
              color: palette.ink,
              fontSize: horizontalDesktop
                  ? 24
                  : desktop
                  ? 22
                  : 19,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
        ),
        for (var i = 0; i < rows.length; i++) ...[
          SizedBox(height: i == rows.length - 1 ? 7 : 5),
          rows[i],
        ],
      ],
    );
    final cover = DetailCoverTile(
      item: item,
      desktop: desktop,
      compact: compactDesktop,
      horizontalDesktop: horizontalDesktop,
    );

    final masthead = (stacked || centered)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: cover),
              const SizedBox(height: 18),
              info,
            ],
          )
        : Row(
            crossAxisAlignment: horizontalDesktop
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              cover,
              const SizedBox(width: 14),
              Expanded(child: info),
            ],
          );

    return Padding(
      padding: desktop
          ? horizontalDesktop
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(0, 16, 0, 0)
          : const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: tagsBelowCover
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                masthead,
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _HeroTags(tags: tags, centered: false, wrap: true),
                ],
              ],
            )
          : masthead,
    );
  }

  Widget _buildCardHero(BuildContext context, HomePalette palette) {
    final title = detail?.title.isNotEmpty == true ? detail!.title : item.title;
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 26;
    final authorName = detail?.author.name.isNotEmpty == true
        ? detail!.author.name
        : item.author.trim();
    final category = detail?.category.trim() ?? '';
    final rank = detail?.rankLabel ?? '';
    final latest = lastChapterTitle?.trim() ?? '';
    final updating = detail?.creationStatus == 1 && latest.isNotEmpty
        ? '更新至 $latest'
        : '';
    final tags = detail?.tags ?? const <String>[];

    final metrics = _cardMetrics();

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CopyableText(
          title,
          textKey: const Key('detail_book_title'),
          style: TextStyle(
            color: palette.ink,
            fontSize: 18.5,
            fontWeight: FontWeight.w700,
            height: 1.3,
          ),
        ),
        if (authorName.isNotEmpty || category.isNotEmpty) ...[
          const SizedBox(height: 6),
          _MetaLine(
            palette: palette,
            author: detail?.author,
            fallbackAuthor: item.author,
            parts: category.isEmpty ? const [] : [category],
            onOpenAuthor: onOpenAuthor,
            centered: false,
          ),
        ],
        if (rank.isNotEmpty) ...[
          const SizedBox(height: 8),
          _RankPill(palette: palette, label: rank, card: true),
        ],
        if (updating.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            updating,
            key: const Key('detail_update_line'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: 12, height: 1.4),
          ),
        ],
      ],
    );

    final cover = DetailCoverTile(item: item);
    final header = stacked
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: cover),
              const SizedBox(height: 16),
              info,
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cover,
              const SizedBox(width: 14),
              Expanded(child: info),
            ],
          );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: SurfacePanel(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            if (metrics.isNotEmpty) ...[
              const SizedBox(height: 14),
              Divider(height: 1, thickness: 0.6, color: palette.line),
              const SizedBox(height: 12),
              Row(
                key: const Key('detail_rating_line'),
                children: [
                  for (var i = 0; i < metrics.length; i++) ...[
                    if (i > 0)
                      Container(width: 0.6, height: 26, color: palette.line),
                    Expanded(
                      child: _HeroMetricCell(
                        palette: palette,
                        value: metrics[i].value,
                        label: metrics[i].label,
                        starred: metrics[i].starred,
                      ),
                    ),
                  ],
                ],
              ),
            ],
            if (tags.isNotEmpty) ...[
              const SizedBox(height: 14),
              _HeroTags(tags: tags, centered: false, wrap: true, card: true),
            ],
          ],
        ),
      ),
    );
  }

  List<({String value, String label, bool starred})> _cardMetrics() {
    final result = <({String value, String label, bool starred})>[];
    final score = detail?.scoreLabel ?? '';
    final readers = detail?.readLabel ?? '';
    final words = detail?.wordLabel ?? '';
    final status = detail?.statusLabel ?? '';
    if (score.isNotEmpty) {
      result.add((value: score, label: '评分', starred: true));
    }
    if (readers.isNotEmpty) {
      final clean = readers.replaceAll('人在读', '').replaceAll('在读', '').trim();
      result.add((
        value: clean.isEmpty ? readers : clean,
        label: '人在读',
        starred: false,
      ));
    }
    if (words.isNotEmpty) {
      result.add((
        value: words,
        label: status.isEmpty ? '字数' : status,
        starred: false,
      ));
    } else if (status.isNotEmpty) {
      result.add((value: status, label: '状态', starred: false));
    }
    return result;
  }

  /// The optional meta / rating / rank / update / tags rows, in mockup order.
  List<Widget> _rows(
    HomePalette palette, {
    required bool centered,
    required bool includeTags,
  }) {
    final authorName = detail?.author.name.isNotEmpty == true
        ? detail!.author.name
        : item.author.trim();
    final metaParts = detail?.metaParts ?? const <String>[];
    final score = detail?.scoreLabel ?? '';
    final readers = detail?.readLabel ?? '';
    final rank = detail?.rankLabel ?? '';
    final latest = lastChapterTitle?.trim() ?? '';
    final updating = detail?.creationStatus == 1 && latest.isNotEmpty
        ? '更新至 $latest'
        : '';
    final tags = detail?.tags ?? const <String>[];
    return [
      if (authorName.isNotEmpty || metaParts.isNotEmpty)
        _MetaLine(
          palette: palette,
          author: detail?.author,
          fallbackAuthor: item.author,
          parts: metaParts,
          onOpenAuthor: onOpenAuthor,
          centered: centered,
        ),
      if (score.isNotEmpty || readers.isNotEmpty)
        _RatingLine(
          palette: palette,
          score: score,
          readers: readers,
          centered: centered,
        ),
      if (rank.isNotEmpty) _RankPill(palette: palette, label: rank),
      if (updating.isNotEmpty)
        Text(
          updating,
          key: const Key('detail_update_line'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: palette.muted, fontSize: 12, height: 1.5),
        ),
      if (includeTags && tags.isNotEmpty)
        _HeroTags(tags: tags, centered: centered),
    ];
  }
}

class _HeroMetricCell extends StatelessWidget {
  final HomePalette palette;
  final String value;
  final String label;
  final bool starred;

  const _HeroMetricCell({
    required this.palette,
    required this.value,
    required this.label,
    required this.starred,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (starred) ...[
              Icon(LucideIcons.star, size: 13, color: detailStarColor(palette)),
              const SizedBox(width: 3),
            ],
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  fontFeatures: detailNumericFeatures,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: palette.muted, fontSize: 11.5, height: 1.25),
        ),
      ],
    );
  }
}

/// `科幻热榜 第3名` — rank pill in the hero's right column.
class _RankPill extends StatelessWidget {
  final HomePalette palette;
  final String label;
  final bool card;

  const _RankPill({
    required this.palette,
    required this.label,
    this.card = false,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const Key('detail_rank_pill'),
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: card ? 2 : 1),
        decoration: BoxDecoration(
          color: detailRankFill(palette),
          borderRadius: BorderRadius.circular(card ? 8 : 99),
          border: palette.eink
              ? Border.all(color: palette.line, width: 1)
              : null,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.accentText,
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
      ),
    );
  }
}

/// Genre tags in the hero: one clipped line on phones, a centred wrap on the
/// wide desktop masthead.
///
/// [wrap] is the 经典 phone variant: pills keep their own height, so scaled
/// glyphs are neither clipped vertically nor pushed past the right edge.
class _HeroTags extends StatelessWidget {
  final List<String> tags;
  final bool centered;
  final bool wrap;
  final bool card;

  const _HeroTags({
    required this.tags,
    required this.centered,
    this.wrap = false,
    this.card = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    Widget pill(String tag) => Container(
      padding: EdgeInsets.symmetric(horizontal: 9, vertical: card ? 3 : 2),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(card ? 8 : 99),
        border: palette.eink ? Border.all(color: palette.line) : null,
      ),
      child: Text(
        tag,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: palette.muted, fontSize: 11.5, height: 1.4),
      ),
    );
    if (wrap) {
      return Wrap(
        key: const Key('detail_hero_tags'),
        spacing: 6,
        runSpacing: 6,
        children: [for (final tag in tags) pill(tag)],
      );
    }
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < tags.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          pill(tags[i]),
        ],
      ],
    );
    return SizedBox(
      key: const Key('detail_hero_tags'),
      height: 20.5,
      child: centered
          ? Center(child: row)
          : ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                maxWidth: double.infinity,
                child: row,
              ),
            ),
    );
  }
}

/// `作者 › · 分类 · 完结 · 238万字`. The author is the only tappable part.
class _MetaLine extends StatelessWidget {
  final HomePalette palette;
  final BookAuthor? author;
  final String fallbackAuthor;
  final List<String> parts;
  final VoidCallback? onOpenAuthor;
  final bool centered;

  const _MetaLine({
    required this.palette,
    required this.author,
    required this.fallbackAuthor,
    required this.parts,
    required this.onOpenAuthor,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    final name = author?.name.isNotEmpty == true
        ? author!.name
        : fallbackAuthor.trim();
    final tail = parts.join(' · ');
    if (name.isEmpty && tail.isEmpty) return const SizedBox.shrink();
    final canOpen =
        name.isNotEmpty &&
        author?.id.isNotEmpty == true &&
        onOpenAuthor != null;
    final style = TextStyle(color: palette.muted, fontSize: 12, height: 1.5);
    final children = <Widget>[
      if (name.isNotEmpty)
        canOpen
            ? HomePressable(
                semanticLabel: '查看 $name 的主页',
                onTap: onOpenAuthor!,
                borderRadius: BorderRadius.circular(4),
                // 点按必须由 CopyableText 自己接：选区区比这里的按钮更深，
                // 否则跳作者主页会被它抢走（见 CopyableText.onTap）。
                child: CopyableText(
                  '$name ›',
                  textKey: const Key('detail_author_name'),
                  style: style.copyWith(color: palette.ink),
                  onTap: onOpenAuthor,
                  // 作者行看着像按钮，保留按下回弹（拖动/长按都不影响）。
                  pressFeedback: true,
                ),
              )
            : CopyableText(name, style: style),
      if (tail.isNotEmpty)
        Text(
          '${name.isEmpty ? '' : ' · '}$tail',
          key: const Key('detail_meta_line'),
          style: style,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 0),
      child: centered
          ? Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            )
          : Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            ),
    );
  }
}

/// `★ 8.7 · 12.4万人在读` — the one rating on the page.
class _RatingLine extends StatelessWidget {
  final HomePalette palette;
  final String score;
  final String readers;
  final bool centered;

  const _RatingLine({
    required this.palette,
    required this.score,
    required this.readers,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    if (score.isEmpty && readers.isEmpty) return const SizedBox.shrink();
    final readLabel = readers.isEmpty
        ? ''
        : (readers.endsWith('在读') ? readers : '$readers人在读');
    return Padding(
      padding: EdgeInsets.zero,
      child: Row(
        key: const Key('detail_rating_line'),
        mainAxisSize: centered ? MainAxisSize.min : MainAxisSize.max,
        children: [
          if (score.isNotEmpty) ...[
            Text(
              '★',
              style: TextStyle(
                color: detailStarColor(palette),
                fontSize: 12,
                height: 1.5,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              score,
              style: TextStyle(
                color: palette.ink,
                fontSize: 14,
                fontWeight: FontWeight.w500,
                height: 1.5,
                fontFeatures: detailNumericFeatures,
              ),
            ),
          ],
          if (score.isNotEmpty && readLabel.isNotEmpty)
            Text(' · ', style: TextStyle(color: palette.muted, fontSize: 12)),
          if (readLabel.isNotEmpty)
            Flexible(
              child: Text(
                readLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.muted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }
}
