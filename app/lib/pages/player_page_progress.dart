part of 'player_page.dart';

/// 播放页的进度保存：续播历史条目的构造。
///
/// Unknown catalogue ordinals are omitted; stable identity and seconds still
/// round-trip through the same history record.
extension _PlayerPageProgress on _PlayerPageState {
  Map<String, dynamic> _historyEntry(
    int index,
    NativePlayer player, {
    bool completed = false,
  }) {
    final durationMs = player.duration > Duration.zero
        ? player.duration.inMilliseconds
        : 0;
    final rawPositionMs = player.position.inMilliseconds;
    final positionMs = durationMs > 0
        ? rawPositionMs.clamp(0, durationMs)
        : rawPositionMs < 0
        ? 0
        : rawPositionMs;
    final unitProgress = completed
        ? 1.0
        : durationMs > 0
        ? positionMs / durationMs
        : 0.0;
    return {
      'id': _page.bookId,
      'kind': _historyKind,
      'title': _page.title,
      'bookId': _page.bookId,
      'seriesId': _page.bookId,
      'episodeId': _page.eps[index].itemId,
      'chapterId': _page.eps[index].itemId,
      if (_page.eps[index].hasKnownIndex) 'episode': index,
      if (hasCompleteEpisodeCatalogue(_page.eps))
        'chapterCount': _page.eps.length,
      'progress': unitProgress,
      if (completed) 'completed': true,
      'position': positionMs / 1000,
      'duration': durationMs / 1000,
      'maxScroll': durationMs / 1000,
      'cover': _page.cover,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
  }
}
