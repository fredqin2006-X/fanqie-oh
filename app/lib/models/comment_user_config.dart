//! Comment entry switches from `POST /novel/commentapi/user_config/get/v1/`.
//!
//! Core forwards it as `GET /api/v1/comments/config?book_id=&comment_source=`.
//! The upstream returns per-book switches plus two id maps whose keys are
//! channel ids; the reader only needs [show] and the lite-mode flag today, so
//! the maps are kept raw instead of invented into typed settings.
library;

/// Per-book comment switches.
class CommentUserConfig {
  const CommentUserConfig({
    this.show = true,
    this.hasParaCommentLiteMode = false,
    this.canPublishVoiceComment = false,
    this.availableBidList = const [],
    this.userModifyTime = 0,
    this.user = const {},
    this.server = const {},
  });

  /// False hides the paragraph-comment entry points for this book. Missing or
  /// failed payloads fall back to [visible] so the reader never loses comments
  /// because of a config request.
  final bool show;

  /// Upstream's lite-mode switch for paragraph comments.
  final bool hasParaCommentLiteMode;

  /// Whether the voice-comment composer may be offered.
  final bool canPublishVoiceComment;

  /// Book ids the composer may publish to (`available_bid_list`).
  final List<String> availableBidList;

  /// Epoch seconds of the last user-side change; 0 when absent.
  final int userModifyTime;

  /// Raw `user` map (channel id → 0/1).
  final Map<String, int> user;

  /// Raw `server` map (channel id → 0/1).
  final Map<String, int> server;

  static const CommentUserConfig visible = CommentUserConfig();

  static CommentUserConfig fromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! Map) return visible;
    return CommentUserConfig(
      show: _flag(data['show'], fallback: true),
      hasParaCommentLiteMode: _flag(data['has_para_comment_lite_mode']),
      canPublishVoiceComment: _flag(data['can_publish_voice_comment']),
      availableBidList: _bidList(data['available_bid_list']),
      userModifyTime: _int(data['user_modify_time']),
      user: _flagMap(data['user']),
      server: _flagMap(data['server']),
    );
  }

  static bool _flag(Object? value, {bool fallback = false}) {
    if (value == null) return fallback;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = '$value';
    return text == '1' || text == 'true';
  }

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  static List<String> _bidList(Object? value) {
    if (value is! List) return const [];
    final out = <String>[];
    for (final item in value) {
      final id = '$item'.trim();
      if (id.isNotEmpty) out.add(id);
    }
    return out;
  }

  static Map<String, int> _flagMap(Object? value) {
    if (value is! Map) return const {};
    final out = <String, int>{};
    value.forEach((key, raw) {
      out['$key'] = _flag(raw) ? 1 : 0;
    });
    return out;
  }
}
