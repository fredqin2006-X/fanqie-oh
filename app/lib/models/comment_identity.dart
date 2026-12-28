/// Book details may prefix a novel author's account with its namespace.
String commentAccountId(Object? value) {
  if (value is! String && value is! int) return '';
  final raw = value.toString().trim();
  final id = raw.startsWith('2_') ? raw.substring(2) : raw;
  return id == '0' || id == '-1' || id == 'null' ? '' : id;
}

final RegExp _numericAccount = RegExp(r'^[0-9]*[1-9][0-9]*$');

/// Masked tokens (`#...`) are per-request obfuscation, not a stable account.
bool isMaskedCommentAccount(Object? value) {
  return commentAccountId(value).startsWith('#');
}

/// Whether [value] carries a positive numeric account for exact matching.
bool isNumericCommentAccount(Object? value) {
  return _numericAccount.hasMatch(commentAccountId(value));
}

/// The account that posted this comment or reply.
///
/// Live v2 `comment/list` and `reply/list` responses mirror the speaker's id
/// in both `base_info.user_id` and the outer `user_info.user_id`; when
/// `base_info.user_id` is absent the outer field still carries it. Legacy list
/// fields such as `user_id_str` repeat the book author's id on every row and
/// are intentionally never read here.
String commentUserId(Map base, Map user) {
  final inner = commentAccountId(base['user_id']);
  final outer = commentAccountId(user['user_id']);
  if (inner.isEmpty) return outer;
  // A masked inner id cannot be compared with numeric replies; when the outer
  // payload carries a usable numeric account prefer it. Otherwise keep the
  // mask so nickname+avatar inference can still apply.
  if (isMaskedCommentAccount(inner) && isNumericCommentAccount(outer)) {
    return outer;
  }
  return inner;
}

bool sameCommentAccount(String left, String right) {
  final id = commentAccountId(left);
  return id.isNotEmpty && id == commentAccountId(right);
}
