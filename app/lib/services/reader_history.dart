import 'package:flutter/foundation.dart' show mapEquals;

import '../models/media_item.dart';
import 'library_store.dart';
import 'reader_chapter_order.dart';

/// Keeps resume reads behind pending saves from earlier reader page instances.
class ReaderHistory {
  static final _writes = Expando<Future<void>>('reader history writes');
  final ReaderStore store;
  Map<String, dynamic>? _lastSavedProgress;

  ReaderHistory(this.store);

  Future<Map<String, dynamic>?> load(String bookId) async {
    await _writes[store];
    return store.historyEntry(bookId);
  }

  /// A missing stable chapter ID must not silently select the chapter that
  /// happens to occupy the old position in a refreshed source catalogue.
  Future<({int index, Map<String, dynamic> history})?> bookResume(
    String bookId,
    List<Chapter> chapters,
  ) async {
    if (chapters.isEmpty) return null;
    final saved = await load(bookId);
    if (saved == null || (saved['kind'] != null && saved['kind'] != 'book')) {
      return null;
    }
    final normalized = {
      ...saved,
      if (saved['chapterId'] != null)
        'episodeId': saved['chapterId'].toString(),
      'episode': saved['episode'] ?? saved['chapterIndex'],
    };
    final order = ReaderChapterOrder.instance;
    if (order.needsOrderForResume(normalized)) await order.load();
    final index = order.resolveResumeSourceIndex(bookId, chapters, normalized);
    return index == null ? null : (index: index, history: saved);
  }

  Future<void> save(
    Map<String, dynamic> entry, {
    bool createHistory = false,
    bool skipUnchanged = false,
  }) {
    final guard = ReadingDataWriteGuard(store);
    final snapshot = Map<String, dynamic>.from(entry);
    final previous = _writes[store] ?? Future<void>.value();
    final write = previous.then((_) async {
      if (!guard.canWriteHistory) return;
      // A download may have replaced the stored chapter while this page
      // stayed idle. Do not turn a lifecycle flush into a fresh read.
      // Compare inside the queue, and retry if the previous write failed.
      if (skipUnchanged &&
          !createHistory &&
          _lastSavedProgress != null &&
          mapEquals({
            ..._lastSavedProgress!,
            'time': snapshot['time'],
          }, snapshot)) {
        return;
      }
      try {
        // Every caller already supplies the full snapshot. Retrying it also
        // retries a failed first insert; a partial update could otherwise
        // overwrite a legacy record belonging to another media kind.
        await store.addHistory(snapshot);
        _lastSavedProgress = snapshot;
      } catch (_) {
        // Storage errors must not interrupt reading or poison later saves.
      }
    });
    _writes[store] = write;
    return write.whenComplete(() {
      if (identical(_writes[store], write)) _writes[store] = null;
    });
  }
}
