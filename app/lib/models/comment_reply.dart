/// Replies to a book review, from `/api/v1/comments/{id}/replies`.
///
/// The endpoint requires all three of `comment_id`, `group_id` and `book_id`;
/// omitting any of them answers 400. Each entry nests its body under `Common`
/// (capital C), like the paragraph-comment service.
///
/// Note: why replies need a separate call — see
/// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
library;

import 'book_comment.dart';
import 'comment_identity.dart';
import 'comment_image.dart';

class CommentReply {
  const CommentReply({
    this.id = '',
    this.text = '',
    this.imageUrls = const [],
    this.userName = '',
    this.userId = '',
    this.userAvatar = '',
    this.diggCount = 0,
    this.createdAt,
    this.replyToUserName = '',
    this.replyToUserId = '',
    this.replyToReplyId = '',
    this.hasReplyTarget = false,
  });

  final String id;
  final String text;
  final List<String> imageUrls;
  final String userName;
  final String userId;
  final String userAvatar;
  final int diggCount;

  /// Who this reply answers (官方 `reply_to_user_info`).
  ///
  final String replyToUserName;
  final String replyToUserId;
  final String replyToReplyId;

  /// An explicit target can be present without a readable nickname.
  final bool hasReplyTarget;
  final DateTime? createdAt;

  bool get isEmpty => text.trim().isEmpty && imageUrls.isEmpty;

  bool isByCommenter(BookComment comment) {
    if (sameCommentAccount(userId, comment.userId)) return true;
    // Legacy paragraph lists can mask the poster's ID while replies use
    // numeric IDs. Only a masked parent may fall back to identical nickname
    // and private avatar; two explicit accounts never get overridden.
    if (!isMaskedCommentAccount(comment.userId) ||
        !isNumericCommentAccount(userId) ||
        userName.isEmpty ||
        userName != comment.userName) {
      return false;
    }
    final avatar = _avatarAsset(userAvatar);
    return avatar != null && avatar == _avatarAsset(comment.userAvatar);
  }

  // Signed CDN URLs vary in host, size suffix and query. Require the same
  // full resource path with a content key, and reject shared default-avatar
  // paths (e.g. /img/novel-static/<32hex>, /tos-cn-i-0000/<32hex>).
  static final _avatarKey = RegExp(r'/[a-fA-F0-9]{32}$');
  static final _sharedAvatarPath = RegExp(
    r'/(?:novel-static|tos-cn-i-0000|static|default|placeholder)/',
    caseSensitive: false,
  );

  static String? _avatarAsset(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasAuthority || uri.scheme != 'https') return null;
    final path = uri.normalizePath().path.split('~').first;
    if (!_avatarKey.hasMatch(path) || _sharedAvatarPath.hasMatch(path)) {
      return null;
    }
    return path;
  }

  String replyTargetLabel(
    String commentAuthor, {
    String commentAuthorId = '',
    Iterable<CommentReply> loadedReplies = const [],
  }) {
    final target = replyToUserName.trim();
    if (target.isNotEmpty) return '回复 @$target';
    // The live API can omit the target nickname while retaining both IDs.
    // Resolve against the full loaded thread so targets on another page work.
    if (_validId(replyToReplyId)) {
      for (final reply in loadedReplies) {
        if (reply.id == replyToReplyId && reply.userName.trim().isNotEmpty) {
          return '回复 @${reply.userName.trim()}';
        }
      }
    }
    if (_validId(replyToUserId)) {
      if (sameCommentAccount(replyToUserId, commentAuthorId) &&
          commentAuthor.trim().isNotEmpty) {
        return '回复 @${commentAuthor.trim()}';
      }
      for (final reply in loadedReplies) {
        if (sameCommentAccount(reply.userId, replyToUserId) &&
            reply.userName.trim().isNotEmpty) {
          return '回复 @${reply.userName.trim()}';
        }
      }
    }
    if (hasReplyTarget || _validId(replyToReplyId) || _validId(replyToUserId)) {
      return '回复对象未知';
    }
    final author = commentAuthor.trim();
    return author.isEmpty ? '回复本条评论' : '回复 @$author';
  }

  /// Relative publish time, matching the review list.
  String relativeTime({DateTime? now}) {
    final created = createdAt;
    if (created == null) return '';
    final seconds = (now ?? DateTime.now()).difference(created).inSeconds;
    if (seconds < 60) return '刚刚';
    if (seconds < 3600) return '${seconds ~/ 60}分钟前';
    if (seconds < 86400) return '${seconds ~/ 3600}小时前';
    if (seconds < 86400 * 30) return '${seconds ~/ 86400}天前';
    if (seconds < 86400 * 365) return '${seconds ~/ (86400 * 30)}个月前';
    return '${seconds ~/ (86400 * 365)}年前';
  }

  static CommentReply? fromRaw(dynamic entry) {
    if (entry is! Map) return null;
    final raw = entry['reply'] ?? entry;
    if (raw is! Map) return null;
    final common = raw['Common'] ?? raw['common'];
    if (common is! Map) return null;
    final content = common['content'];
    final text = content is Map ? _string(content['text']) : '';
    final imageList = content is Map ? content['image_data_list'] : null;
    final imageUrls = parseCommentImageUrls(
      imageList is Map ? imageList['image_data'] : null,
    );
    if (text.isEmpty && imageUrls.isEmpty) return null;
    final user = common['user_info'];
    final base = user is Map ? user['base_info'] : null;
    final baseMap = base is Map ? base : const {};
    final stat = raw['stat'];
    final statMap = stat is Map ? stat : const {};
    final recipient =
        raw['reply_to_user_info'] ??
        common['reply_to_user_info'] ??
        entry['reply_to_user_info'];
    final targetReplyId = _string(
      raw['reply_to_reply_id'] ??
          common['reply_to_reply_id'] ??
          entry['reply_to_reply_id'],
    );
    return CommentReply(
      id: _string(raw['reply_id']),
      text: text,
      imageUrls: imageUrls,
      userName: _string(baseMap['user_name']),
      userId: commentUserId(baseMap, user is Map ? user : const {}),
      userAvatar: parseCommentAvatarUrl(baseMap['user_avatar']),
      diggCount: _int(statMap['digg_count']),
      createdAt: _timestamp(common['create_timestamp']),
      replyToUserName: _replyToNickname(recipient),
      replyToUserId: _replyToUserId(recipient),
      replyToReplyId: targetReplyId,
      hasReplyTarget:
          (recipient is Map && recipient.isNotEmpty) ||
          (targetReplyId.isNotEmpty && targetReplyId != '0'),
    );
  }
}

bool _validId(String id) => id.isNotEmpty && id != '0';

String _replyToUserId(dynamic raw) {
  if (raw is! Map) return '';
  final user = raw['user_info'];
  final userMap = user is Map ? user : raw;
  final base = userMap['base_info'];
  final baseMap = base is Map ? base : const {};
  return commentUserId(baseMap, userMap);
}

/// A page of replies plus whether more remain.
class CommentReplyPage {
  const CommentReplyPage({
    this.replies = const [],
    this.totalCount = 0,
    this.hasMore = false,
    this.cursor = '',
  });

  static const empty = CommentReplyPage();

  final List<CommentReply> replies;
  final int totalCount;
  final bool hasMore;
  final String cursor;

  bool get isEmpty => replies.isEmpty;
  bool get isNotEmpty => replies.isNotEmpty;

  /// A later page may reveal that two accounts share a display profile.
  /// In that case only a direct account match can establish ownership.
  String? threadOwnerId(BookComment comment) {
    String? candidate;
    var ambiguous = false;
    for (final reply in replies) {
      if (!reply.isByCommenter(comment)) continue;
      final accountId = commentAccountId(reply.userId);
      if (sameCommentAccount(reply.userId, comment.userId)) return accountId;
      if (candidate != null && !sameCommentAccount(candidate, accountId)) {
        ambiguous = true;
      }
      candidate = accountId;
    }
    return ambiguous ? null : candidate;
  }

  String get headerLabel => totalCount > 0 ? '共 $totalCount 条回复' : '回复';

  static CommentReplyPage fromPayload(Map<String, dynamic> payload) {
    final code = payload['code'];
    if (code != null && code != 0 && code != 200) return empty;
    final envelope = payload['data'];
    final data = envelope is Map && envelope['data'] is Map
        ? envelope['data']
        : envelope;
    if (data is! Map) return empty;
    final replies = <CommentReply>[];
    final raw = data['reply_list'] ?? data['data_list'];
    if (raw is List) {
      for (final entry in raw) {
        final reply = CommentReply.fromRaw(entry);
        if (reply != null) replies.add(reply);
      }
    }
    // 短剧使用 common_list_info，小说旧接口使用 comment_list_info。
    final info = data['common_list_info'] ?? data['comment_list_info'];
    final infoMap = info is Map ? info : const {};
    return CommentReplyPage(
      replies: List.unmodifiable(replies),
      totalCount: _int(infoMap['total']),
      hasMore: infoMap['has_more'] == true,
      cursor: _string(infoMap['cursor']),
    );
  }
}

String _string(dynamic value) => value == null ? '' : '$value'.trim();

int _int(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : 0;
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

/// Nickname inside 官方 `reply_to_user_info`.
///
/// The official payload nests it as `user_info.base_info.nick_name`; the flat
/// `nick_name` / `user_name` forms are accepted so a shape change degrades to
/// the prefix disappearing rather than to a crash.
String _replyToNickname(dynamic raw) {
  if (raw is! Map) return '';
  final user = raw['user_info'];
  final userMap = user is Map ? user : raw;
  final base = userMap['base_info'];
  final baseMap = base is Map ? base : const {};
  for (final value in [
    baseMap['nick_name'],
    baseMap['user_name'],
    userMap['nick_name'],
    userMap['user_name'],
    raw['nick_name'],
    raw['user_name'],
  ]) {
    final name = _string(value);
    if (name.isNotEmpty) return name;
  }
  return '';
}

/// Seconds upstream; milliseconds tolerated.
DateTime? _timestamp(dynamic value) {
  final raw = value is int ? value : int.tryParse('$value');
  if (raw == null || raw <= 0) return null;
  final milliseconds = raw > 100000000000 ? raw : raw * 1000;
  if (milliseconds > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(milliseconds);
}
