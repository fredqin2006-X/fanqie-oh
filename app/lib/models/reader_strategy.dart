//! Reader strategy flags from `GET /reading/reader/strategy/v`.
//!
//! The upstream payload only carries the switches the reader is allowed to
//! honour; today the one that matters is `book_end_strategy.enable_recommend`.
//! Core forwards it as `GET /api/v1/books/{book_id}/strategy`.
library;

/// Reader-side feature switches for one book.
class ReaderStrategy {
  const ReaderStrategy({this.enableRecommend = false});

  /// Shown after the last chapter when true: the reader may offer one
  /// recommendation card instead of only the「已是最后一章」toast.
  final bool enableRecommend;

  /// Fallback used when the strategy call fails or the payload is unexpected;
  /// a missing strategy must never block the normal end-of-book message.
  static const ReaderStrategy empty = ReaderStrategy();

  static ReaderStrategy fromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! Map) return empty;
    final strategy = data['book_end_strategy'];
    if (strategy is! Map) return empty;
    final enabled = strategy['enable_recommend'];
    return ReaderStrategy(
      enableRecommend: enabled == true || enabled == 1 || enabled == '1',
    );
  }
}
