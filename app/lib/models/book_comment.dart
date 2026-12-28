/// Book review entries from `/api/v1/books/{id}/comments`
/// (upstream `/reading/ugc/novel_comment/book/v/`).
///
/// Verified live shape: `data.comment[]` entries carry `text` (not `content`),
/// an integer `score` on a **0-10** scale, `digg_count`, `reply_count`,
/// `read_duration` in seconds, and a nested `user_info`. Page-level counters
/// live next to the list: `comment_cnt` (total reviews) and `context`
/// (a ready-made `2.6万人点评` label).
library;

import 'comment_identity.dart';
import 'comment_image.dart';

/// One book review.
class BookComment {
  const BookComment({
    this.id = '',
    this.text = '',
    this.imageUrls = const [],
    this.score = 0,
    this.diggCount = 0,
    this.replyCount = 0,
    this.readSeconds = 0,
    this.createdAt,
    this.userName = '',
    this.userAvatar = '',
    this.isAuthor = false,
    this.authorLiked = false,
    this.userId = '',
    this.groupId = '',
    this.dateSuffixText = '',
    this.collapsedByServer = false,
    this.hiddenByPermission = false,
  });

  final String id;
  final String text;
  final List<String> imageUrls;

  /// Upstream rating on a 0-10 scale.
  final int score;
  final int diggCount;
  final int replyCount;

  /// How long the reviewer had read the book, in seconds.
  final int readSeconds;
  final DateTime? createdAt;
  final String userName;
  final String userAvatar;
  final bool isAuthor;

  /// 书籍作者给这条评论点过赞：段评看 `user_action.author_digg_time`，
  /// 书评看 `has_author_digg`。官方在昵称后挂一个「作者赞过」小标。
  final bool authorLiked;
  final String userId;
  final String groupId;

  /// Server-rendered relative time (官方 `date_suffix_text`), e.g. 「刚刚」.
  /// Empty means the payload carried none and the local formatter is used.
  final String dateSuffixText;

  /// 官方 `comment_expand_status`: the server already folded this comment.
  final bool collapsedByServer;

  /// 官方 `permission_executed_by`: the comment was hidden by a moderator, so
  /// the list must show a placeholder instead of the body.
  final bool hiddenByPermission;

  /// Upstream scores are 0-10; the五角星 row shows halves of that.
  double get stars => (score.clamp(0, 10)) / 2;

  bool get isEmpty => text.trim().isEmpty && imageUrls.isEmpty;

  /// Relative publish time (`1天前`), matching the official list.
  String relativeTime({DateTime? now}) {
    final created = createdAt;
    if (created == null) return '';
    final reference = now ?? DateTime.now();
    final seconds = reference.difference(created).inSeconds;
    if (seconds < 0) return '刚刚';
    if (seconds < 60) return '刚刚';
    if (seconds < 3600) return '${seconds ~/ 60}分钟前';
    if (seconds < 86400) return '${seconds ~/ 3600}小时前';
    if (seconds < 86400 * 30) return '${seconds ~/ 86400}天前';
    if (seconds < 86400 * 365) return '${seconds ~/ (86400 * 30)}个月前';
    return '${seconds ~/ (86400 * 365)}年前';
  }

  /// Paragraph lists show recent times, then MM-dd or yyyy-MM-dd for older
  /// comments, matching the date line beneath each comment in the reader.
  String paragraphTime({DateTime? now}) {
    final created = createdAt;
    if (created == null) return '';
    final reference = now ?? DateTime.now();
    if (reference.difference(created) < const Duration(days: 1)) {
      return relativeTime(now: reference);
    }
    final month = created.month.toString().padLeft(2, '0');
    final day = created.day.toString().padLeft(2, '0');
    return created.year == reference.year
        ? '$month-$day'
        : '${created.year}-$month-$day';
  }

  /// `阅读14小时后点评` style caption, omitted when the reader did not read.
  String get readDurationLabel {
    if (readSeconds <= 0) return '';
    final hours = readSeconds ~/ 3600;
    if (hours >= 1) return '阅读$hours小时后点评';
    final minutes = readSeconds ~/ 60;
    if (minutes >= 1) return '阅读$minutes分钟后点评';
    return '阅读$readSeconds秒后点评';
  }

  static BookComment? fromRaw(dynamic raw) {
    if (raw is! Map) return null;
    final text = _string(raw['text']);
    final imageUrls = parseCommentImageUrls(raw['image_url']);
    if (text.isEmpty && imageUrls.isEmpty) return null;
    final user = raw['user_info'];
    final userMap = user is Map ? user : const {};
    final base = userMap['base_info'];
    final baseMap = base is Map ? base : const {};
    return BookComment(
      id: _string(raw['comment_id']),
      text: text,
      imageUrls: imageUrls,
      score: _int(raw['score']),
      diggCount: _int(raw['digg_count']),
      replyCount: _int(raw['reply_count']),
      readSeconds: _int(raw['read_duration']),
      createdAt: _timestamp(raw['create_timestamp']),
      userName: _string(userMap['user_name']),
      userId: commentUserId(baseMap, userMap),
      userAvatar: parseCommentAvatarUrl(userMap['user_avatar']),
      isAuthor: userMap['is_author'] == true,
      authorLiked: _authorLikedOf(raw),
      collapsedByServer: _flag(raw['comment_expand_status']),
    );
  }
}

/// A page of reviews plus the counters the detail page header shows.
class BookCommentPage {
  const BookCommentPage({
    this.comments = const [],
    this.totalCount = 0,
    this.scoreCount = 0,
    this.scoreContext = '',
    this.hasMore = false,
    this.nextOffset = 0,
  });

  final List<BookComment> comments;

  /// `comment_cnt`: total number of reviews.
  final int totalCount;

  /// `score_cnt`: number of users who left a rating.
  final int scoreCount;

  /// `context`: upstream display string such as `2.6万人点评`.
  final String scoreContext;
  final bool hasMore;
  final int nextOffset;

  bool get isEmpty => comments.isEmpty;

  /// Header label: `书评 · 24364`, or just `书评` when the count is unknown.
  String get headerLabel => totalCount > 0 ? '书评 · $totalCount' : '书评';

  /// Reviews labelled with the ready-made upstream string when present.
  String get scoreLabel {
    if (scoreContext.isNotEmpty) return scoreContext;
    if (scoreCount > 0) return '${formatCount(scoreCount)}人点评';
    return '';
  }

  static BookCommentPage fromPayload(Map<String, dynamic> payload) {
    final data = resolveCommentData(payload);
    if (data == null) return const BookCommentPage();
    final raw = data['comment'];
    final comments = <BookComment>[];
    if (raw is List) {
      for (final entry in raw) {
        final comment = BookComment.fromRaw(entry);
        if (comment != null) comments.add(comment);
      }
    }
    return BookCommentPage(
      comments: List.unmodifiable(comments),
      totalCount: _int(data['comment_cnt']),
      scoreCount: _int(data['score_cnt']),
      scoreContext: _string(data['context']),
      hasMore: data['has_more'] == true,
      nextOffset: _int(data['next_offset']),
    );
  }
}

/// Unwraps `{code, data}` (and a nested `data.data`) down to the comment page.
Map<String, dynamic>? resolveCommentData(Map<String, dynamic> payload) {
  dynamic data = payload['data'] ?? payload;
  if (data is Map && data['data'] is Map) data = data['data'];
  if (data is! Map) return null;
  return Map<String, dynamic>.from(data);
}

/// Parses the `/novel/commentapi/comment/list/` response used by paragraph
/// comments (段评).
///
/// That service nests each entry as `data_list[i].comment` and reports page
/// counters under `common_list_info`, unlike the book-review endpoint's flat
/// `comment[]` plus `comment_cnt`. Both are normalized to [BookCommentPage].
BookCommentPage parseParagraphComments(Map<String, dynamic> payload) {
  // ApiClient.paragraphComments surfaces business errors before parsing so
  // the sheet can offer a retry. Keep direct parsing tolerant of unusable data.
  final code = payload['code'];
  if (code != null && code != 0 && code != 200) {
    return const BookCommentPage();
  }
  final raw = payload['data'];
  if (raw is! Map) return const BookCommentPage();
  final page = Map<String, dynamic>.from(raw);
  final info = page['common_list_info'];
  final infoMap = info is Map ? info : const {};

  final comments = <BookComment>[];
  final list = page['data_list'];
  if (list is List) {
    for (final entry in list) {
      if (entry is! Map) continue;
      final parsed = _paragraphComment(entry['comment'], entry['stat']);
      if (parsed != null) comments.add(parsed);
    }
  }
  return BookCommentPage(
    comments: List.unmodifiable(comments),
    totalCount: _int(infoMap['total']),
    hasMore: infoMap['has_more'] == true,
    nextOffset: _cursorOffset(_string(infoMap['cursor'])),
  );
}

/// Builds one comment from a `data_list[]` entry.
///
/// Note: the counters live inside `comment.stat` — see
/// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
///
/// The counters live **inside** `comment.stat`, not beside it; reading a sibling
/// `stat` silently reported zero likes for every paragraph comment.
BookComment? _paragraphComment(dynamic comment, dynamic stat) {
  if (comment is! Map) return null;
  final common = comment['common'];
  final commonMap = common is Map ? common : const {};
  final content = commonMap['content'];
  final contentMap = content is Map ? content : const {};
  final text = _string(contentMap['text']);
  final imageList = contentMap['image_data_list'];
  final images = imageList is Map ? imageList['image_data'] : null;
  final imageUrls = parseCommentImageUrls(images);
  if (text.isEmpty && imageUrls.isEmpty) return null;
  final user = commonMap['user_info'];
  final userMap = user is Map ? user : const {};
  final base = userMap['base_info'];
  final baseMap = base is Map ? base : const {};
  // Prefer the comment's own counters, and keep the sibling form working for
  // any payload that puts them there.
  final statMap = (comment['stat'] ?? stat) is Map
      ? (comment['stat'] ?? stat) as Map
      : const {};
  final tag = userMap['user_tag'];
  final tagMap = tag is Map ? tag : const {};
  return BookComment(
    id: _string(comment['comment_id'] ?? commonMap['comment_id']),
    text: text,
    imageUrls: imageUrls,
    diggCount: _int(statMap['digg_count']),
    replyCount: _replyCountOf(statMap, comment, commonMap),
    readSeconds: _int(statMap['read_duration']),
    createdAt: _timestamp(commonMap['create_timestamp']),
    userName: _string(baseMap['user_name']),
    userAvatar: parseCommentAvatarUrl(baseMap['user_avatar']),
    isAuthor: tagMap['is_author'] == true,
    authorLiked: _authorLikedOf(comment),
    // The legacy paragraph response repeats the book author's ID in
    // user_id_str on every row. Only user_id identifies the person posting.
    userId: commentUserId(baseMap, userMap),
    groupId: _string(comment['group_id'] ?? commonMap['group_id']),
    dateSuffixText: _string(commonMap['date_suffix_text']),
    collapsedByServer: _flag(
      comment['comment_expand_status'] ?? commonMap['comment_expand_status'],
    ),
    hiddenByPermission: _flag(
      comment['permission_executed_by'] ?? commonMap['permission_executed_by'],
    ),
  );
}

/// Truthiness for a server flag that may arrive as bool, number or string.
bool _flag(dynamic value) {
  if (value == null) return false;
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value.toString().trim();
  return text.isNotEmpty && text != '0' && text.toLowerCase() != 'false';
}

/// 作者是否赞过这条评论。
///
/// 段评只给 `user_action.author_digg_time`（点赞时间戳，0/缺省表示没点过），
/// 书评列表给扁平字段 `has_author_digg`；两种都接受。
bool _authorLikedOf(dynamic raw) {
  if (raw is! Map) return false;
  if (_flag(raw['has_author_digg'])) return true;
  final action = raw['user_action'];
  return action is Map && _flag(action['author_digg_time']);
}

/// 回复数在几个地方出现过：段评放在 `comment.stat.reply_count`，书评列表放在
/// 扁平字段，短剧用 `sub_comment_count`。取第一个非零值——同一个键优先，
/// 避免上游把回复数搬到别的层级后整块评论都不显示回复入口。
int _replyCountOf(Map statMap, Map commentMap, Map commonMap) {
  final candidates = <dynamic>[
    statMap['reply_count'],
    commentMap['reply_count'],
    commonMap['reply_count'],
    commentMap['reply_cnt'],
    statMap['sub_comment_count'],
  ];
  for (final value in candidates) {
    final parsed = _int(value);
    if (parsed > 0) return parsed;
  }
  return 0;
}

/// The upstream cursor is a JSON string such as `{"offset":20}`; keep the
/// offset so callers can page without parsing it themselves.
int _cursorOffset(String cursor) {
  final match = RegExp(r'"offset"\s*:\s*(\d+)').firstMatch(cursor);
  if (match != null) return int.tryParse(match.group(1)!) ?? 0;
  // The live comment list answers with a plain numeric string (`"cursor":"20"`),
  // not the offset object some endpoints use.
  return int.tryParse(cursor.trim()) ?? 0;
}

/// Business error carried inside a 200 response. The timeline endpoint answers
/// with `code=1301008 / no available speech text` when a book has no subtitles,/// which callers treat as "feature unavailable" rather than a failure.
bool isUnavailableCode(dynamic code) {
  const unavailable = {1301008};
  final value = code is int ? code : int.tryParse('$code');
  return value != null && unavailable.contains(value);
}

/// `79528 -> 7.9万`; reused by the comment summary line.
String formatCount(int value) {
  if (value < 10000) return '$value';
  if (value < 100000000) {
    final text = (value / 10000).toStringAsFixed(1);
    return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}万';
  }
  final text = (value / 100000000).toStringAsFixed(1);
  return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}亿';
}

/// Upstream timestamps are seconds; tolerate milliseconds as well.
DateTime? _timestamp(dynamic value) {
  final raw = value is int ? value : int.tryParse('$value');
  if (raw == null || raw <= 0) return null;
  final milliseconds = raw > 100000000000 ? raw : raw * 1000;
  if (milliseconds > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(milliseconds);
}

String _string(dynamic value) => value == null ? '' : '$value'.trim();

int _int(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : 0;
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}
