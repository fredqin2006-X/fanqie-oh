import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/book_comment.dart';
import '../../models/chapter_ideas.dart';
import '../../models/comment_identity.dart';
import '../../models/comment_reply.dart';
import '../../services/api_client.dart';
import '../../services/app_log.dart';
import '../../services/reader_preferences.dart';
import '../author_liked_badge.dart';
import '../comment_byline.dart';
import '../comment_emoji.dart';
import '../comment_images.dart';
import '../system_insets_scope.dart';
import 'reader_panel_scroll_anchor.dart';
import 'reader_theme.dart';
import 'heif_illustration_provider.dart';

/// One discussion in a desktop reader session. The reader owns the cache and
/// uses the same chapter, version and paragraph key as the docked sheet.
class ReaderIdeasMemory {
  BookCommentPage? _page;
  final _position = ReaderPanelScrollMemory();
  final _threads = <String, ({CommentReplyPage page, bool collapsed})>{};
  final _expandedText = <String>{};
}

/// Comments for the paragraph whose bubble was tapped.
///
/// Note: the supplied official screenshot defines the sheet layout — see
/// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
class ReaderIdeasSheet extends StatefulWidget {
  final ChapterIdeas ideas;

  /// Loads one page of the paragraph's comments. [cursor] is the previous
  /// page's offset, null on the first request.
  final Future<BookCommentPage> Function(
    ParagraphIdeas paragraph,
    String? cursor,
  )
  loadComments;
  final ReaderThemePreset preset;
  final int? initialParaIndex;

  /// Loads a comment's replies on first expand; null disables the affordance.
  ///
  /// Replies are read-only here for the same reason as the detail page: the
  /// backend exposes counts but no reaction writes (issue #95).
  final Future<CommentReplyPage> Function(BookComment comment)? replyLoader;
  final Future<CommentReplyPage> Function(BookComment comment, String? cursor)?
  pagedReplyLoader;
  final String authorId;
  final Future<String> Function()? loadAuthorId;

  /// 为 true 时不构造头像与评论图片组件，避免发起网络请求与墨水屏刷屏负载。
  final bool hideImages;
  final ValueChanged<bool>? onHideImagesChanged;

  /// Without a dock callback the existing modal header and interactions remain.
  final VoidCallback? onDockClose;
  final ReaderIdeasMemory? memory;
  final Widget? dockPin;
  final String? quote;
  final VoidCallback? onLocate;

  const ReaderIdeasSheet({
    super.key,
    required this.ideas,
    required this.loadComments,
    required this.preset,
    this.initialParaIndex,
    this.replyLoader,
    this.pagedReplyLoader,
    this.authorId = '',
    this.loadAuthorId,
    this.hideImages = false,
    this.onHideImagesChanged,
    this.onDockClose,
    this.memory,
    this.dockPin,
    this.quote,
    this.onLocate,
  });

  @override
  State<ReaderIdeasSheet> createState() => _ReaderIdeasSheetState();
}

class _ReaderIdeasSheetState extends State<ReaderIdeasSheet> {
  ParagraphIdeas? _paragraph;
  BookCommentPage? _page;

  /// Lifecycle of the next page: nothing in flight ([_MoreStatus.idle]), the
  /// request is out ([_MoreStatus.fetching]), the result is waiting for the
  /// fling to end ([_MoreStatus.held]), or the last request failed
  /// ([_MoreStatus.failed]).
  _MoreStatus _moreStatus = _MoreStatus.idle;
  BookCommentPage? _heldPage;

  bool _quoteExpanded = false;
  bool _loading = false;
  bool _failed = false;
  String _loadError = '';
  String _moreError = '';
  late String _authorId = widget.authorId;
  late bool _hideImages = widget.hideImages;
  late final ScrollController _scroll;
  ReaderPanelScrollAnchor? _anchor;
  List<String> _rowIds = const [];
  (double, bool, TextScaler)? _listLayout;
  bool _capturePending = false;

  Color get _textColor => widget.preset.isDark
      ? widget.preset.paletteOf(context).textColor
      : const Color(0xFF111111);

  // 次要文字跟随阅读主题（官方 x4 色表）；写死 #999999 在羊皮纸/护眼绿/
  // 墨水屏上都偏灰，深色下又不够暗。
  Color get _mutedColor => widget.preset.paletteOf(context).mutedTextColor;

  bool get _nearEnd => _scroll.hasClients && _scroll.position.extentAfter < 400;

  @override
  void initState() {
    super.initState();
    final memory = widget.memory;
    _scroll = ScrollController(
      initialScrollOffset: memory?._position.initialOffset ?? 0,
      keepScrollOffset: memory == null,
    );
    final paragraphs = widget.ideas.withIdeas;
    if (paragraphs.isEmpty) return;
    _paragraph = paragraphs.firstWhere(
      (paragraph) => paragraph.paraIndex == widget.initialParaIndex,
      orElse: () => paragraphs.first,
    );
    _page = memory?._page;
    if (memory != null) {
      _anchor = ReaderPanelScrollAnchor(_scroll, memory: memory._position);
    }
    if (_page == null) unawaited(_load());
    final loader = widget.loadAuthorId;
    if (_authorId.isEmpty && loader != null) unawaited(_loadAuthor(loader));
  }

  Future<void> _loadAuthor(Future<String> Function() loader) async {
    try {
      final id = await loader();
      if (mounted && id.isNotEmpty) setState(() => _authorId = id);
    } catch (_) {
      // Comments can still be read without a verified author badge.
    }
  }

  @override
  void didUpdateWidget(ReaderIdeasSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quote != widget.quote) _quoteExpanded = false;
    if (oldWidget.hideImages != widget.hideImages) {
      _hideImages = widget.hideImages;
    }
  }

  void _toggleHideImages() {
    final next = !_hideImages;
    setState(() => _hideImages = next);
    widget.onHideImagesChanged?.call(next);
  }

  @override
  void dispose() {
    _anchor?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _capturePosition() {
    final anchor = _anchor;
    if (anchor == null || _capturePending || anchor.isRestoring) return;
    _capturePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _capturePending = false;
      if (mounted) anchor.capture();
    });
  }

  /// Pagination runs on scroll notifications only. The request goes out as soon
  /// as the footer comes into view, hiding the network latency under the
  /// ongoing motion; the append itself waits for the motion to stop — laying
  /// out twenty fresh rows mid-fling shows up as a dropped frame (measured
  /// 28-41ms in the frame-cost test).
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth == 0 && _anchor != null) {
      // Searching for an unmounted row must not load more pages. A real
      // scroll takes precedence over any remaining correction frames.
      if (notification is UserScrollNotification ||
          notification is ScrollStartNotification &&
              notification.dragDetails != null) {
        _anchor!.cancel();
      }
      if (_anchor!.isRestoring) return false;
      _capturePosition();
    }
    if (notification is ScrollEndNotification) {
      unawaited(_settleAfterScroll());
    } else if (_moreStatus == _MoreStatus.idle &&
        _page != null &&
        _page!.hasMore &&
        notification.metrics.extentAfter < 400) {
      unawaited(_fetchNextPage());
    }
    return false;
  }

  /// Runs once the motion has stopped: apply a held page, then keep feeding
  /// pages while the reader stays parked near the end of the list.
  Future<void> _settleAfterScroll() async {
    if (!mounted) return;
    if (_moreStatus == _MoreStatus.held) {
      final held = _heldPage!;
      _heldPage = null;
      setState(() {
        _mergePage(held);
        _moreStatus = _MoreStatus.idle;
      });
    }
    // After the first page the list may not be built yet at this point (the
    // spinner shows instead), so the near-end check waits for the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_moreStatus == _MoreStatus.idle &&
          _page != null &&
          _page!.hasMore &&
          _nearEnd) {
        unawaited(_fetchNextPage());
      }
    });
  }

  Future<void> _load() async {
    final paragraph = _paragraph;
    if (paragraph == null || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
      _loadError = '';
      _moreError = '';
    });
    try {
      final page = await widget.loadComments(paragraph, null);
      if (!mounted) return;
      setState(() {
        _page = page;
        if (page.comments.isNotEmpty) widget.memory?._page = page;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loadError = _commentErrorMessage(error);
        _loading = false;
      });
    }
  }

  Future<void> _fetchNextPage() async {
    final paragraph = _paragraph;
    final page = _page;
    if (paragraph == null || page == null || !page.hasMore) return;
    // failed means the retry button asked for this same page again.
    if (_moreStatus == _MoreStatus.fetching ||
        _moreStatus == _MoreStatus.held ||
        _loading) {
      return;
    }
    setState(() {
      _moreStatus = _MoreStatus.fetching;
      _moreError = '';
    });
    try {
      final next = await widget.loadComments(paragraph, '${page.nextOffset}');
      if (!mounted) return;
      if (Scrollable.recommendDeferredLoadingForContext(context) && _nearEnd) {
        // Still flinging fast: hold the rows so the append lands in an idle
        // frame. The spinner keeps turning as the "more coming" signal.
        setState(() {
          _heldPage = next;
          _moreStatus = _MoreStatus.held;
        });
        return;
      }
      setState(() {
        _mergePage(next);
        _moreStatus = _MoreStatus.idle;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _moreStatus = _MoreStatus.failed;
        _moreError = _commentErrorMessage(error);
      });
    }
  }

  /// Upstream pages never overlap, but a defensive merge keeps the list stable
  /// if the backend ever echoes the last item. Called inside setState.
  void _mergePage(BookCommentPage next) {
    final page = _page!;
    final seen = page.comments.map((c) => c.id).toSet();
    _page = BookCommentPage(
      comments: List.unmodifiable([
        ...page.comments,
        ...next.comments.where((c) => !seen.contains(c.id)),
      ]),
      totalCount: next.totalCount,
      hasMore: next.hasMore,
      nextOffset: next.nextOffset,
    );
    widget.memory?._page = _page;
  }

  @override
  Widget build(BuildContext context) {
    final total = (_page?.totalCount ?? 0) > 0
        ? _page!.totalCount
        : _paragraph?.count ?? 0;
    final close = widget.onDockClose;
    final title = Text(
      '$total条评论',
      key: const Key('reader-ideas-title'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: _textColor,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    );
    final media = IconButton(
      key: const Key('reader-ideas-toggle-media'),
      tooltip: _hideImages ? '显示头像和图片' : '隐藏头像和图片',
      onPressed: _toggleHideImages,
      color: _textColor,
      iconSize: close == null ? 22 : 19,
      icon: Icon(_hideImages ? LucideIcons.image_off : LucideIcons.image),
    );
    if (close != null) {
      final quote = widget.quote;
      final palette = widget.preset.paletteOf(context);
      return Material(
        color: palette.sheetColor,
        child: Column(
          children: [
            SizedBox(
              height: 54,
              child: Row(
                children: [
                  const SizedBox(width: 16),
                  Expanded(child: title),
                  ?widget.dockPin,
                  media,
                  IconButton(
                    key: const Key('reader-ideas-close'),
                    tooltip: '收起评论',
                    onPressed: close,
                    color: _textColor,
                    iconSize: 19,
                    icon: const Icon(LucideIcons.x),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (quote != null && quote.isNotEmpty) _quoteCard(quote),
            Expanded(child: _commentArea()),
          ],
        ),
      );
    }
    return SafeArea(
      top: false,
      child: Column(
        children: [
          SizedBox(
            height: 56,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 56),
                  child: title,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: IconButton(
                      key: const Key('reader-ideas-close'),
                      tooltip: '收起评论',
                      onPressed: () => Navigator.pop(context),
                      color: _textColor,
                      iconSize: 26,
                      icon: const Icon(LucideIcons.chevron_down),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: media,
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _bottomComments()),
        ],
      ),
    );
  }

  Widget _bottomComments() {
    final quote = widget.quote;
    final comments = _commentArea();
    if (quote == null || quote.isEmpty) return comments;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Even a chapter-length paragraph must leave the discussion usable.
        final height = constraints.maxHeight * .4;
        return Column(
          children: [
            if (height >= 48)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height),
                child: _quoteCard(quote),
              ),
            Expanded(child: comments),
          ],
        );
      },
    );
  }

  Widget _quoteCard(String quote) {
    final accent = widget.preset.paletteOf(context).accentColor;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Ink(
        decoration: BoxDecoration(
          color: accent.withValues(alpha: .08),
          border: Border(left: BorderSide(width: 2, color: accent)),
        ),
        child: LayoutBuilder(
          builder: (context, limits) => _quoteContent(context, quote, limits),
        ),
      ),
    );
  }

  Widget _quoteContent(
    BuildContext context,
    String quote,
    BoxConstraints limits,
  ) {
    const padding = EdgeInsets.all(10);
    final style = TextStyle(color: _textColor, fontSize: 14, height: 1.5);
    final docked = widget.onDockClose != null;
    String? hint;
    IconData? icon;
    VoidCallback? action;
    var expanded = false;
    if (docked) {
      hint = '回到原段落';
      icon = LucideIcons.undo_2;
      action = widget.onLocate;
    } else {
      // Measure without the chevron so a short quote needs no extra control.
      final space = limits.deflate(padding);
      final painter = TextPainter(
        text: TextSpan(
          text: quote,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: space.maxWidth);
      if (painter.didExceedMaxLines || painter.height > space.maxHeight) {
        expanded = _quoteExpanded;
        hint = expanded ? '收起原文' : '展开原文';
        icon = expanded ? LucideIcons.chevron_up : LucideIcons.chevron_down;
        action = () => setState(() => _quoteExpanded = !_quoteExpanded);
      }
      painter.dispose();
    }
    final card = InkWell(
      key: Key(docked ? 'reader-ideas-quote' : 'reader-ideas-bottom-quote'),
      onTap: action,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            Expanded(
              child: expanded
                  ? SingleChildScrollView(
                      primary: false,
                      child: Text(quote, style: style),
                    )
                  : Text(
                      quote,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
            ),
            if (icon != null) ...[
              const SizedBox(width: 8),
              Icon(
                icon,
                size: 16,
                color: widget.preset.paletteOf(context).accentColor,
              ),
            ],
          ],
        ),
      ),
    );
    return hint == null ? card : Tooltip(message: hint, child: card);
  }

  Widget _commentArea() {
    if (_loading) {
      // 骨架屏替掉光秃秃的转圈：形状照着评论行摆，减少加载完成时的跳动。
      return _CommentSkeleton(mutedColor: _mutedColor, hideImages: _hideImages);
    }
    if (_failed) {
      return _centeredStatus(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '评论加载失败',
                style: TextStyle(color: _mutedColor, fontSize: 13),
              ),
              if (_loadError.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _loadError,
                  key: const Key('reader-ideas-error'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _mutedColor, fontSize: 12),
                ),
              ],
              TextButton(
                key: const Key('reader-ideas-retry'),
                onPressed: _load,
                child: Text('重试', style: TextStyle(color: _textColor)),
              ),
            ],
          ),
        ),
      );
    }
    final comments = _page?.comments ?? const <BookComment>[];
    if (comments.isEmpty) {
      // 空态用阅读页自己的段评气泡素材（不再引外部图片），配色跟主题。
      return _EmptyIdeas(
        mutedColor: _mutedColor,
        accentColor: widget.preset.paletteOf(context).accentColor,
      );
    }
    // Pagination only appends. Derive stable keys once per loaded page, with
    // a distinct positional fallback for blank or repeated backend ids.
    if (_anchor != null && _rowIds.length != comments.length) {
      final seen = <String>{};
      _rowIds = [
        for (final (i, comment) in comments.indexed)
          if (comment.id.isNotEmpty && seen.add(comment.id))
            'id:${comment.id}'
          else
            'row:$i',
      ];
    }
    final list = NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
        key: const Key('reader-ideas-comments'),
        controller: _scroll,
        padding: EdgeInsets.fromLTRB(16, _hideImages ? 0 : 10, 16, 20),
        // One extra footer slot while more pages exist or the last fetch failed.
        itemCount:
            comments.length +
            ((_page!.hasMore || _moreStatus == _MoreStatus.failed) ? 1 : 0),
        addAutomaticKeepAlives: true,
        itemBuilder: (context, index) {
          if (index >= comments.length) {
            return _moreFooter();
          }
          final row = _CommentRow(
            key: ValueKey((index, comments[index].id)),
            comment: comments[index],
            memory: widget.memory,
            bookAuthorId: _authorId,
            // 官方发布条配置里的 textColor 与 mentionColor：正文与 @提及随主题走。
            textColor: widget.preset.paletteOf(context).paraCommentTextColor,
            mutedColor: _mutedColor,
            mentionColor: widget.preset
                .paletteOf(context)
                .paraCommentMentionColor,
            hideImages: _hideImages,
            docked: widget.onDockClose != null,
            replyLoader: widget.replyLoader,
            pagedReplyLoader: widget.pagedReplyLoader,
          );
          final anchor = _anchor;
          if (anchor == null) return row;
          return KeyedSubtree(
            key: anchor.keyFor(_rowIds[index], index: index),
            child: SizeChangedLayoutNotifier(child: row),
          );
        },
      ),
    );
    if (_anchor == null) return list;
    return LayoutBuilder(
      builder: (context, bounds) {
        final layout = (
          bounds.maxWidth,
          _hideImages,
          MediaQuery.textScalerOf(context),
        );
        if (_listLayout != layout) {
          _listLayout = layout;
          _anchor!.restore(rowIds: _rowIds);
        }
        // Expanding or collapsing replies can change the first visible row
        // without a scroll event. Capture after layout, never during restore.
        return NotificationListener<SizeChangedLayoutNotification>(
          onNotification: (_) {
            _capturePosition();
            return false;
          },
          child: list,
        );
      },
    );
  }

  /// Bottom slot: a thin spinner while the next page loads, a retry label when
  /// it failed, nothing when the paragraph is exhausted.
  Widget _moreFooter() {
    if (_moreStatus == _MoreStatus.fetching ||
        _moreStatus == _MoreStatus.held) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: _mutedColor,
            ),
          ),
        ),
      );
    }
    if (_moreStatus == _MoreStatus.failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_moreError.isNotEmpty)
              Text(
                _moreError,
                key: const Key('reader-ideas-more-error'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _mutedColor, fontSize: 12),
              ),
            TextButton(
              onPressed: () => unawaited(_fetchNextPage()),
              child: Text('加载失败，点击重试', style: TextStyle(color: _textColor)),
            ),
          ],
        ),
      );
    }
    return Center(
      child: TextButton(
        onPressed: () => unawaited(_fetchNextPage()),
        child: Text('加载更多评论', style: TextStyle(color: _textColor)),
      ),
    );
  }
}

/// Lifecycle of the next page request; see [_onScrollNotification].
enum _MoreStatus { idle, fetching, held, failed }

/// Avatar beside the name and body; date, reply and reactions below the body.
///
/// Tapping the reply counter expands that comment's replies in place. They load
/// on first tap only: a paragraph can carry many comments and most are never
/// expanded (issue #95).
class _CommentRow extends StatefulWidget {
  final BookComment comment;
  final ReaderIdeasMemory? memory;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;
  final Future<CommentReplyPage> Function(BookComment comment)? replyLoader;
  final Future<CommentReplyPage> Function(BookComment comment, String? cursor)?
  pagedReplyLoader;
  final String bookAuthorId;
  final bool hideImages;
  final bool docked;

  const _CommentRow({
    super.key,
    required this.comment,
    required this.memory,
    required this.docked,
    required this.bookAuthorId,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
    this.hideImages = false,
    this.replyLoader,
    this.pagedReplyLoader,
  });

  @override
  State<_CommentRow> createState() => _CommentRowState();
}

class _CommentRowState extends State<_CommentRow>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive =>
      _replies != null ||
      _loading ||
      _empty ||
      _revealImages ||
      _revealedReplyKeys.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final page = _replies;
    if (page != null && !identical(page, _lastBuiltReplyPage)) {
      _lastBuiltReplyPage = page;
      AppLog.d(
        'reader-replies',
        'event=build comment=${comment.id} loaded=${page.replies.length} '
            'hasMore=${page.hasMore} collapsed=$_repliesCollapsed',
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(page, _replies)) return;
        AppLog.d(
          'reader-replies',
          'event=post_frame comment=${comment.id} loaded=${page.replies.length} '
              'framesEnabled=${WidgetsBinding.instance.framesEnabled} '
              'lifecycle=${WidgetsBinding.instance.lifecycleState?.name}',
        );
      });
    }
    final row = _buildRow(context);
    if (!widget.hideImages) return row;
    return Container(
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: textColor.withValues(alpha: .12)),
        ),
      ),
      child: row,
    );
  }

  /// Long comments show a preview. Server-folded comments stay hidden until
  /// the reader explicitly opens them.
  static const _collapseChars = 160;
  bool _bodyExpanded = false;
  bool _revealImages = false;
  final Set<String> _revealedReplyKeys = <String>{};

  bool get _folded => widget.comment.collapsedByServer;
  bool get _long => widget.comment.text.length > _collapseChars;
  bool get _bodyCollapsed => !_bodyExpanded && _long;

  CommentReplyPage? _replies;
  CommentReplyPage? _lastBuiltReplyPage;
  bool _repliesCollapsed = false;
  bool _loading = false;
  bool _failed = false;
  String _replyError = '';

  /// 上游明确回了「没有回复」（code=0 但 reply_list 为空）。这跟请求失败不是
  /// 一回事：段评的 reply_count 常常大于 0，实际上游早把这批回复清掉了。
  bool _empty = false;

  BookComment get comment => widget.comment;
  Color get textColor => widget.textColor;
  Color get mutedColor => widget.mutedColor;

  /// Zero-reply comments get no collapsible footer (issue #173); the official
  /// list only appends one when replies remain.
  bool get _hasReplies => comment.replyCount > 0;

  @override
  void initState() {
    super.initState();
    final memory = widget.memory;
    if (memory == null || comment.id.isEmpty || comment.hiddenByPermission) {
      return;
    }
    // Manual image reveals and permission to read folded content are local
    // to this opening. A restored thread must respect the current filters.
    _bodyExpanded = !_folded && memory._expandedText.contains(comment.id);
    final saved = memory._threads[comment.id];
    if (saved != null) {
      _replies = saved.page;
      _repliesCollapsed = _folded || saved.collapsed;
    }
  }

  void _rememberReplies() {
    final page = _replies;
    if (page == null) return;
    widget.memory?._threads[comment.id] = (
      page: page,
      collapsed: _repliesCollapsed,
    );
  }

  @override
  void didUpdateWidget(_CommentRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    var keepAliveChanged = false;
    if (oldWidget.comment.id != widget.comment.id) {
      _bodyExpanded = false;
      _revealImages = false;
      _revealedReplyKeys.clear();
      _replies = null;
      _failed = false;
      _empty = false;
      _loading = false;
      _repliesCollapsed = false;
      keepAliveChanged = true;
    } else {
      if (!oldWidget.comment.collapsedByServer && _folded) {
        _bodyExpanded = false;
        _revealImages = false;
        _revealedReplyKeys.clear();
        _repliesCollapsed = true;
        keepAliveChanged = true;
      }
      if (!oldWidget.hideImages && widget.hideImages) {
        if (_revealImages || _revealedReplyKeys.isNotEmpty) {
          keepAliveChanged = true;
        }
        _revealImages = false;
        _revealedReplyKeys.clear();
      }
    }
    if (keepAliveChanged) updateKeepAlive();
  }

  Future<void> _toggleReplies() async {
    if (_loading) {
      AppLog.d('reader-replies', 'event=tap_pending comment=${comment.id}');
      return;
    }
    // Loaded replies are kept in memory, so collapsing and reopening does not
    // issue another request.
    if (_replies != null) {
      setState(() {
        _repliesCollapsed = !_repliesCollapsed;
        _rememberReplies();
      });
      AppLog.d(
        'reader-replies',
        'event=toggle comment=${comment.id} collapsed=$_repliesCollapsed '
            'loaded=${_replies!.replies.length}',
      );
      return;
    }
    await _loadReplies();
  }

  Future<void> _loadReplies() async {
    if (_loading) return;
    final loader = widget.pagedReplyLoader;
    final legacyLoader = widget.replyLoader;
    if ((loader == null && legacyLoader == null) ||
        comment.id.isEmpty ||
        _empty) {
      return;
    }
    final previous = _replies;
    if (previous != null && (!previous.hasMore || loader == null)) return;
    final commentId = comment.id;
    final cursor = previous?.cursor;
    setState(() {
      _loading = true;
      _failed = false;
      _replyError = '';
      _repliesCollapsed = false;
    });
    updateKeepAlive();
    AppLog.d('reader-replies', 'event=dispatch comment=$commentId mode=manual');
    try {
      final page = loader != null
          ? await loader(comment, cursor)
          : await legacyLoader!(comment);
      AppLog.d(
        'reader-replies',
        'event=result comment=$commentId mode=manual mounted=$mounted '
            'parsed=${page.replies.length} total=${page.totalCount}',
      );
      if (!mounted || comment.id != commentId) return;
      if (loader != null &&
          page.hasMore &&
          (page.cursor.isEmpty || page.cursor == cursor)) {
        throw StateError('Reply pagination cursor did not advance');
      }
      final seen =
          previous?.replies.map((reply) => reply.id).toSet() ?? <String>{};
      final appended = page.replies
          .where((reply) => reply.id.isEmpty || seen.add(reply.id))
          .toList();
      setState(() {
        _empty = previous == null && page.isEmpty && !page.hasMore;
        if (!_empty) {
          _replies = CommentReplyPage(
            replies: List.unmodifiable([...?previous?.replies, ...appended]),
            totalCount: page.totalCount > 0
                ? page.totalCount
                : previous?.totalCount ?? 0,
            hasMore: page.hasMore,
            cursor: page.cursor,
          );
          _rememberReplies();
        }
        _loading = false;
      });
      AppLog.d(
        'reader-replies',
        'event=apply comment=$commentId cursorIn=${cursor ?? ""} '
            'cursorOut=${page.cursor} before=${previous?.replies.length ?? 0} '
            'parsed=${page.replies.length} appended=${appended.length} '
            'after=${_replies?.replies.length ?? 0} hasMore=${page.hasMore}',
      );
      updateKeepAlive();
    } catch (error) {
      AppLog.w(
        'reader-replies',
        'event=error comment=$commentId mode=manual mounted=$mounted '
            'type=${error.runtimeType}',
      );
      if (!mounted || comment.id != commentId) return;
      setState(() {
        _failed = true;
        _replyError = _commentErrorMessage(error);
        _loading = false;
      });
    }
  }

  /// Reply counter: tap to expand, chevron rotates with the state.
  ///
  /// The three labels follow the official state machine
  /// (`xt1/e0.java` `A2()`, driven by the holder's state):
  ///
  /// | 状态 | 文案 | 箭头 |
  /// | --- | --- | --- |
  /// | 可展开 | `展开%d条回复` (strings `b9g`) | 0° |
  /// | 已展开 | `收起` (strings `b9i`) | 180° |
  /// | 加载中 | `加载中` (strings `b9j`) | — |
  ///
  /// Without a loader it stays a plain count, exactly as before: an offline
  /// caller must not get a control that can only fail.
  Widget _replyCounter(TextStyle metaStyle) {
    final canOpen =
        (widget.replyLoader != null || widget.pagedReplyLoader != null) &&
        comment.id.isNotEmpty;
    final open = _replies != null && !_repliesCollapsed;
    final labelText = formatCount(comment.replyCount);
    // 不可展开时保留原来的只读计数，不冒充「展开 N 条回复」。
    if (!canOpen) {
      return Text('回复 $labelText', style: metaStyle);
    }
    final String text;
    if (_loading && !open) {
      text = '加载中';
    } else if (!open && _empty) {
      // 上游确实没有回复：直说，而不是让用户反复点「展开 N 条回复」。
      text = '暂无回复';
    } else if (!open) {
      text = '展开 $labelText 条回复';
    } else {
      text = '收起';
    }
    // 「暂无回复」是终态：不挂点击、不画箭头，避免用户反复点一个只会再空一次的入口。
    final inert = !open && _empty;
    final actionStyle = widget.hideImages && !inert
        ? metaStyle.copyWith(color: widget.mentionColor)
        : metaStyle;
    return GestureDetector(
      key: ValueKey('reader_reply_toggle_${comment.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: inert ? null : () => unawaited(_toggleReplies()),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: widget.hideImages ? 36 : 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.hideImages) ...[
              Container(
                width: 24,
                height: 1,
                color: mutedColor.withValues(alpha: 0.45),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(text, style: actionStyle)),
            if (!inert) ...[
              const SizedBox(width: 2),
              // 官方是把同一个箭头旋转 0°/180°，这里用上下箭头等价表达。
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: const Duration(milliseconds: 160),
                child: Icon(
                  LucideIcons.chevron_down,
                  size: 13,
                  color: actionStyle.color,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _replyFooter(TextStyle metaStyle) {
    final compact = widget.hideImages;
    final hasMore = !_repliesCollapsed && _replies?.hasMore == true;
    final actions = <Widget>[
      if (hasMore && widget.pagedReplyLoader != null)
        TextButton(
          key: ValueKey('reader_reply_more_${comment.id}'),
          onPressed: _loading ? null : _loadReplies,
          style: compact
              ? TextButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                )
              : null,
          child: Text(
            _loading ? '加载中' : '继续展开',
            style: compact && !_loading
                ? metaStyle.copyWith(color: widget.mentionColor)
                : metaStyle,
          ),
        ),
      if (hasMore && widget.pagedReplyLoader == null)
        Text('仅显示部分回复', style: metaStyle),
      if (!compact) const SizedBox(height: 4),
      _replyCounter(metaStyle),
    ];
    if (!compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: actions,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 20,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: actions,
      ),
    );
  }

  // 无图模式放到昵称行右侧，普通模式仍在正文下方。点赞数只读。
  Widget _metadataRow(Widget leading, TextStyle metaStyle) {
    return Row(
      children: [
        Expanded(child: leading),
        const SizedBox(width: 8),
        Semantics(
          label: '${comment.diggCount}人点赞',
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.heart,
                size: widget.hideImages ? 16 : 20,
                color: mutedColor,
              ),
              const SizedBox(width: 5),
              Text(
                comment.diggCount > 0 ? formatCount(comment.diggCount) : '点赞',
                style: metaStyle,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        // 官方更多菜单里能用的只有「复制」：api_client 只有
        // list / replies / add / reply / digg，没有举报、屏蔽、
        // 不喜欢的接口，所以那几项不放——不放点了没反应的入口。
        IconButton(
          key: ValueKey('reader_ideas_more_${comment.id}'),
          onPressed: _openMoreMenu,
          padding: EdgeInsets.zero,
          // 不加 compact 密度：它会再把最小尺寸减 8，变成 24 高。
          // 不用默认 40 高的 padded 热区，但保留 36x32 的最小
          // 点按区域，避免按钮小到难以点中。
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const Size(36, 32),
          ),
          icon: Icon(
            LucideIcons.ellipsis,
            size: 18,
            color: mutedColor,
            semanticLabel: '更多',
          ),
        ),
      ],
    );
  }

  Widget _buildRow(BuildContext context) {
    // 官方优先用服务端下发的时间文案（`date_suffix_text`），没有才本地算。
    final time = comment.dateSuffixText.isNotEmpty
        ? comment.dateSuffixText
        : comment.paragraphTime();
    final metaStyle = TextStyle(color: mutedColor, fontSize: 12.5, height: 1.3);
    final bodyVisible = !_folded || _bodyExpanded;
    final compact = widget.hideImages;
    final showReplyAction =
        compact && _hasReplies && (_replies == null || _repliesCollapsed);
    final name = Text(
      comment.userName.isEmpty ? '读者' : comment.userName,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _commentNameStyle(compact, textColor, mutedColor),
    );
    // 官方 `permission_executed_by`：被管理员隐藏的评论只留一行态，不再展示正文。
    // 列表接口不会回「已删除」的评论，所以这里没有对应的已删形态。
    if (comment.hiddenByPermission) {
      return Padding(
        key: ValueKey('reader_ideas_hidden_${comment.id}'),
        padding: compact ? EdgeInsets.zero : const EdgeInsets.only(bottom: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!widget.hideImages) ...[
              _IdeaAvatar(
                url: comment.userAvatar,
                size: 32,
                mutedColor: mutedColor,
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  name,
                  const SizedBox(height: 6),
                  Text(
                    '已为你隐藏不可见评论',
                    style: TextStyle(color: mutedColor, fontSize: 14),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final byline = CommentByline(
      name: name,
      userId: comment.userId,
      bookAuthorId: widget.bookAuthorId,
      trailing: [
        if (comment.authorLiked)
          AuthorLikedBadge(
            key: const ValueKey('reader_author_liked_badge'),
            mutedColor: mutedColor,
            minHeight: MediaQuery.textScalerOf(context).scale(14 * 1.3),
          ),
        if (compact && bodyVisible && time.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(time, style: metaStyle),
          ),
      ],
    );
    return Padding(
      padding: compact ? EdgeInsets.zero : const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!widget.hideImages) ...[
            _IdeaAvatar(
              url: comment.userAvatar,
              size: 32,
              mutedColor: mutedColor,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (compact && bodyVisible)
                  _metadataRow(byline, metaStyle)
                else ...[
                  byline,
                  const SizedBox(height: 8),
                ],
                if (!bodyVisible)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '已为你折叠该评论',
                      style: TextStyle(color: mutedColor, fontSize: 12.5),
                    ),
                  ),
                if (bodyVisible && comment.text.isNotEmpty)
                  CommentEmojiText(
                    key: ValueKey('reader-ideas-body-${comment.id}'),
                    text: comment.text,
                    mentionColor: widget.mentionColor,
                    maxLines: _bodyCollapsed ? 6 : null,
                    overflow: _bodyCollapsed ? TextOverflow.ellipsis : null,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 16,
                      height: 1.5,
                    ),
                  ),
                if (_folded || _long)
                  GestureDetector(
                    key: ValueKey('reader_ideas_expand_${comment.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() {
                        _bodyExpanded = !_bodyExpanded;
                        if (!_folded && comment.id.isNotEmpty) {
                          if (_bodyExpanded) {
                            widget.memory?._expandedText.add(comment.id);
                          } else {
                            widget.memory?._expandedText.remove(comment.id);
                          }
                        }
                        if (_folded && !_bodyExpanded) {
                          _revealImages = false;
                          _revealedReplyKeys.clear();
                          _repliesCollapsed = true;
                        }
                      });
                      if (_folded && !_bodyExpanded) updateKeepAlive();
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        _bodyExpanded ? '收起' : '展开',
                        style: TextStyle(color: mutedColor, fontSize: 12.5),
                      ),
                    ),
                  ),
                if (bodyVisible &&
                    comment.imageUrls.isNotEmpty &&
                    (!compact || _revealImages)) ...[
                  if (comment.text.isNotEmpty) const SizedBox(height: 8),
                  CommentImages(
                    imageUrls: comment.imageUrls,
                    docked: widget.docked,
                    desktopGallery: true,
                  ),
                ],
                if (bodyVisible && _failed) ...[
                  const SizedBox(height: 2),
                  if (_replyError.isNotEmpty)
                    Text(
                      _replyError,
                      key: ValueKey('reader_reply_error_text_${comment.id}'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: mutedColor, fontSize: 12),
                    ),
                  // 失败文案本身就是重试入口：官方在这里是静默的，但用户
                  // 点开过就应该能再试一次，而不是被一句「失败」卡住。
                  TextButton(
                    key: ValueKey('reader_reply_error_${comment.id}'),
                    onPressed: _loading ? null : _loadReplies,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '回复加载失败，点击重试',
                      style: TextStyle(color: mutedColor, fontSize: 12.5),
                    ),
                  ),
                ],
                if (bodyVisible && !compact) ...[
                  const SizedBox(height: 6),
                  _metadataRow(Text(time, style: metaStyle), metaStyle),
                ],
                // 无图时两项共用一行，放大字体时自然换行。收起入口留在回复末尾。
                if (bodyVisible &&
                    compact &&
                    (comment.imageUrls.isNotEmpty || showReplyAction))
                  Wrap(
                    spacing: 20,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (comment.imageUrls.isNotEmpty)
                        _CommentImageToggle(
                          key: ValueKey(
                            'reader_ideas_${_revealImages ? 'revealed' : 'hidden'}_images_${comment.id}',
                          ),
                          count: comment.imageUrls.length,
                          revealed: _revealImages,
                          color: widget.mentionColor,
                          onTap: () {
                            setState(() => _revealImages = !_revealImages);
                            updateKeepAlive();
                          },
                        ),
                      if (showReplyAction) _replyCounter(metaStyle),
                    ],
                  ),
                // 回复始终跟在主评论和配图之后。
                if (_replies case final CommentReplyPage loaded
                    when bodyVisible && !_repliesCollapsed) ...[
                  const SizedBox(height: 8),
                  _ReplyList(
                    key: ValueKey('reader_reply_list_${comment.id}'),
                    page: loaded,
                    comment: comment,
                    bookAuthorId: widget.bookAuthorId,
                    textColor: textColor,
                    mutedColor: mutedColor,
                    mentionColor: widget.mentionColor,
                    hideImages: widget.hideImages,
                    docked: widget.docked,
                    revealedReplyKeys: _revealedReplyKeys,
                    onToggleReplyImages: (replyKey) {
                      setState(() {
                        if (!_revealedReplyKeys.remove(replyKey)) {
                          _revealedReplyKeys.add(replyKey);
                        }
                      });
                      updateKeepAlive();
                    },
                  ),
                ],
                if (bodyVisible && _hasReplies && !showReplyAction)
                  _replyFooter(metaStyle),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 更多菜单：只有「复制」是真能用的，其余官方项没有接口支撑。
  Future<void> _openMoreMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => RawSystemInsets(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('reader_ideas_more_copy'),
                leading: const Icon(LucideIcons.copy, size: 20),
                title: const Text('复制'),
                onTap: () => Navigator.pop(sheetContext, 'copy'),
              ),
            ],
          ),
        ),
      ),
    );
    if (action != 'copy' || !mounted) return;
    await Clipboard.setData(ClipboardData(text: widget.comment.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制'), behavior: SnackBarBehavior.floating),
    );
  }
}

/// Read-only reply list under an expanded paragraph comment.
class _ReplyList extends StatelessWidget {
  final CommentReplyPage page;
  final BookComment comment;
  final String bookAuthorId;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;
  final bool hideImages;
  final bool docked;
  final Set<String> revealedReplyKeys;
  final ValueChanged<String> onToggleReplyImages;

  const _ReplyList({
    super.key,
    required this.page,
    required this.comment,
    required this.bookAuthorId,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
    required this.hideImages,
    required this.docked,
    required this.revealedReplyKeys,
    required this.onToggleReplyImages,
  });

  @override
  Widget build(BuildContext context) {
    if (page.isEmpty) return const SizedBox.shrink();
    final ownerId = page.threadOwnerId(comment);
    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 回复间距统一在这里处理。
        for (var i = 0; i < page.replies.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          Builder(
            builder: (context) {
              final reply = page.replies[i];
              final replyKey = reply.id.isNotEmpty ? reply.id : 'idx_$i';
              return _ReplyTile(
                reply: reply,
                bookAuthorId: bookAuthorId,
                isThreadOwner:
                    ownerId != null &&
                    sameCommentAccount(reply.userId, ownerId),
                replyKey: replyKey,
                targetLabel: reply.replyTargetLabel(
                  comment.userName,
                  commentAuthorId: comment.userId,
                  loadedReplies: page.replies,
                ),
                textColor: textColor,
                mutedColor: mutedColor,
                mentionColor: mentionColor,
                hideImages: hideImages,
                docked: docked,
                imagesRevealed: revealedReplyKeys.contains(replyKey),
                onToggleImages: () => onToggleReplyImages(replyKey),
              );
            },
          ),
        ],
      ],
    );
    if (!hideImages) return list;
    return Container(
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(width: 2, color: textColor.withValues(alpha: .16)),
        ),
      ),
      child: list,
    );
  }
}

class _ReplyTile extends StatelessWidget {
  final CommentReply reply;
  final String bookAuthorId;
  final bool isThreadOwner;
  final String replyKey;
  final String targetLabel;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;
  final bool hideImages;
  final bool docked;
  final bool imagesRevealed;
  final VoidCallback onToggleImages;

  const _ReplyTile({
    required this.reply,
    required this.bookAuthorId,
    required this.isThreadOwner,
    required this.replyKey,
    required this.targetLabel,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
    required this.hideImages,
    required this.docked,
    required this.imagesRevealed,
    required this.onToggleImages,
  });

  @override
  Widget build(BuildContext context) {
    final time = reply.relativeTime();
    final name = reply.userName.isEmpty ? '读者' : reply.userName;
    final imageToggle = hideImages && reply.imageUrls.isNotEmpty
        ? _CommentImageToggle(
            key: ValueKey(
              'reader_reply_${imagesRevealed ? 'revealed' : 'hidden'}_images_$replyKey',
            ),
            count: reply.imageUrls.length,
            revealed: imagesRevealed,
            color: mentionColor,
            onTap: onToggleImages,
          )
        : null;
    final body = Text.rich(
      TextSpan(
        style: TextStyle(color: textColor, fontSize: 16, height: 1.5),
        children: [
          TextSpan(
            text: reply.text.isEmpty ? targetLabel : '$targetLabel：',
            style: TextStyle(color: mentionColor),
          ),
          if (reply.text.isNotEmpty)
            ...commentEmojiSpans(
              reply.text,
              fontSize: 16,
              mentionColor: mentionColor,
            ),
        ],
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!hideImages) ...[
          _IdeaAvatar(
            key: ValueKey('reader_reply_avatar_${reply.id}'),
            url: reply.userAvatar,
            size: 32,
            mutedColor: mutedColor,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 昵称与主评论同一套排版，时间跟在昵称后面。
              CommentByline(
                name: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _commentNameStyle(hideImages, textColor, mutedColor),
                ),
                userId: reply.userId,
                bookAuthorId: bookAuthorId,
                isThreadOwner: isThreadOwner,
                trailing: [
                  if (time.isNotEmpty)
                    Text(
                      time,
                      style: TextStyle(color: mutedColor, fontSize: 12.5),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              // 纯图回复的入口紧跟回复对象，用 Wrap 避免行内组件重复缩放文字。
              if (imageToggle != null && !imagesRevealed && reply.text.isEmpty)
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [body, imageToggle],
                )
              else ...[
                body,
                if (reply.imageUrls.isNotEmpty &&
                    (!hideImages || imagesRevealed)) ...[
                  const SizedBox(height: 6),
                  CommentImages(
                    imageUrls: reply.imageUrls,
                    docked: docked,
                    desktopGallery: true,
                  ),
                ],
                ?imageToggle,
              ],
            ],
          ),
        ),
      ],
    );
  }
}

TextStyle _commentNameStyle(bool compact, Color textColor, Color mutedColor) =>
    TextStyle(
      color: compact ? Color.lerp(mutedColor, textColor, .55) : mutedColor,
      fontWeight: compact ? FontWeight.w600 : null,
      fontSize: 14,
      height: 1.3,
    );

/// 只显示本地图标和数量，点开后才构建该条的 CommentImages。
class _CommentImageToggle extends StatelessWidget {
  const _CommentImageToggle({
    super.key,
    required this.count,
    required this.revealed,
    required this.color,
    required this.onTap,
  });

  final int count;
  final bool revealed;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = switch (count) {
      _ when revealed => '收起图片',
      1 => '查看图片',
      _ => '查看 $count 张图片',
    };
    return Semantics(
      button: true,
      expanded: revealed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                revealed ? LucideIcons.image_off : LucideIcons.image,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(color: color, fontSize: 12.5, height: 1.3),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Round avatar shared by paragraph comments and their replies.
class _IdeaAvatar extends StatelessWidget {
  final String url;
  final double size;
  final Color mutedColor;

  const _IdeaAvatar({
    super.key,
    required this.url,
    required this.size,
    required this.mutedColor,
  });

  Widget _fallback() => ColoredBox(
    color: mutedColor.withValues(alpha: 0.12),
    child: Icon(LucideIcons.user, size: size * 0.56, color: mutedColor),
  );

  @override
  Widget build(BuildContext context) => ClipOval(
    child: SizedBox.square(
      dimension: size,
      child: url.isEmpty
          ? _fallback()
          : Image(
              image: shouldUseHeifBridge(url)
                  ? HeifIllustrationProvider(
                      url,
                      maxWidth: (size * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      maxHeight: (size * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                    )
                  : ResizeImage.resizeIfNeeded(
                      (size * MediaQuery.devicePixelRatioOf(context)).round(),
                      null,
                      NetworkImage(url),
                    ),
              fit: BoxFit.cover,
              // The upstream serves 144px avatars for small slots; decode once
              // at the display size instead of keeping full-size surfaces
              // alive for every row.
              gaplessPlayback: true,
              filterQuality: FilterQuality.low,
              frameBuilder: (context, child, frame, _) =>
                  frame == null ? _fallback() : child,
              errorBuilder: (context, _, _) => _fallback(),
            ),
    ),
  );
}

/// Loading placeholder shaped like the comment rows it will be replaced by.
///
/// 官方列表在拿到第一页前铺的是同形状的灰块（详情页那套
/// `FakeReaderLoadingFragment`），不是一个居中的转圈：形状对得上，加载完成
/// 时列表不会整块跳动。
class _CommentSkeleton extends StatelessWidget {
  const _CommentSkeleton({required this.mutedColor, this.hideImages = false});

  final Color mutedColor;
  final bool hideImages;

  @override
  Widget build(BuildContext context) {
    final bar = mutedColor.withValues(alpha: 0.12);
    Widget line(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bar,
        borderRadius: BorderRadius.circular(height / 2),
      ),
    );
    return ListView(
      key: const Key('reader-ideas-skeleton'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (var i = 0; i < 4; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!hideImages) ...[
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: bar,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      line(72, 12),
                      const SizedBox(height: 9),
                      line(double.infinity, 12),
                      const SizedBox(height: 6),
                      line(180, 12),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Empty state built from the reader's own bubble artwork.
///
/// The official panel shows a small illustration plus 「这里缺个灵魂评论」 /
/// 「期待你的第一条评论」. The artwork here is the in-text bubble mask the reader
/// already ships (`assets/images/bubble/`), tinted with the theme accent — no
/// new external image.
// A quote can leave less room than the empty or retry state in short windows.
Widget _centeredStatus({Key? key, required Widget child}) => Center(
  key: key,
  child: SingleChildScrollView(primary: false, child: child),
);

class _EmptyIdeas extends StatelessWidget {
  const _EmptyIdeas({required this.mutedColor, required this.accentColor});

  final Color mutedColor;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    return _centeredStatus(
      key: const Key('reader-ideas-empty'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: 0.45,
            child: Image.asset(
              'assets/images/bubble/para_bubble_plain_large.webp',
              width: 64,
              height: 64,
              color: accentColor,
              colorBlendMode: BlendMode.srcIn,
              gaplessPlayback: true,
              semanticLabel: null,
            ),
          ),
          const SizedBox(height: 10),
          Text('这里缺个灵魂评论', style: TextStyle(color: mutedColor, fontSize: 13.5)),
          const SizedBox(height: 4),
          Text(
            '发条评论，和大家一起讨论',
            style: TextStyle(
              color: mutedColor.withValues(alpha: 0.75),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

/// User-facing failure line: keeps the upstream business message and code
/// (e.g. `未知异常（错误码 110001）`) instead of a blank catch that left the
/// reader unable to tell a server failure from an empty paragraph.
String _commentErrorMessage(Object error) {
  if (error is ApiException) {
    final code = error.upstreamCode;
    final message = error.message.trim().isEmpty
        ? '请求失败'
        : error.message.trim();
    return code == null ? message : '$message（错误码 $code）';
  }
  final text = error.toString().trim();
  if (text.isEmpty) return '请求失败';
  return text.startsWith('Exception: ') ? text.substring(11) : text;
}
