import '../services/media_history_store.dart';
import '../services/library_store.dart';
import 'shuqi_book.dart';

/// Pre-tracking history entries have no measured time; each one counts as a
/// flat estimate until the book records real reading time.
const double flatBookMinutes = 10;

/// One book in 读得最多, with its measured (or estimated) total minutes.
class ReadingRankItem {
  final Map<String, dynamic> entry;
  final double minutes;

  const ReadingRankItem({required this.entry, required this.minutes});

  String get title => entry['title']?.toString() ?? '未知';
}

/// Explicit sort choices for the existing reading-history ranking.
enum ReadingRankSort {
  duration('duration', '阅读时长'),
  recent('recent', '最近阅读'),
  title('title', '书名');

  const ReadingRankSort(this.value, this.label);

  final String value;
  final String label;

  /// Invalid or old values fall back to the existing duration ranking.
  static ReadingRankSort fromValue(String? value) => switch (value) {
    'recent' => recent,
    'title' => title,
    'duration' => duration,
    _ => duration,
  };
}

/// Applies a literal, case-insensitive text filter and an explicit sort to
/// existing rank entries. It never combines entries or changes their source,
/// identity, duration, or history map.
List<ReadingRankItem> filterAndSortReadingRank(
  Iterable<ReadingRankItem> rank, {
  String query = '',
  ReadingRankSort sort = ReadingRankSort.duration,
}) {
  final needle = query.trim().toLowerCase();
  final indexed = <({int index, ReadingRankItem item})>[];
  var index = 0;
  for (final item in rank) {
    if (needle.isEmpty || _rankSearchText(item).contains(needle)) {
      indexed.add((index: index, item: item));
    }
    index++;
  }

  indexed.sort((a, b) {
    final primary = switch (sort) {
      ReadingRankSort.duration => b.item.minutes.compareTo(a.item.minutes),
      ReadingRankSort.recent => _lastReadMillis(
        b.item,
      ).compareTo(_lastReadMillis(a.item)),
      ReadingRankSort.title => a.item.title.toLowerCase().compareTo(
        b.item.title.toLowerCase(),
      ),
    };
    if (primary != 0) return primary;

    // Keep deterministic, useful secondary order while preserving the
    // original relative order for exact ties (including same-title sources).
    final byDuration = b.item.minutes.compareTo(a.item.minutes);
    if (byDuration != 0) return byDuration;
    final byRecent = _lastReadMillis(b.item).compareTo(_lastReadMillis(a.item));
    if (byRecent != 0) return byRecent;
    final byTitle = a.item.title.toLowerCase().compareTo(
      b.item.title.toLowerCase(),
    );
    if (byTitle != 0) return byTitle;
    return a.index.compareTo(b.index);
  });

  return indexed.map((item) => item.item).toList(growable: false);
}

String _rankSearchText(ReadingRankItem item) {
  final entry = item.entry;
  final source = historySource(entry);
  final sourceLabel = switch (source) {
    'fanqie' => '番茄',
    'shuqi' => '书旗',
    _ => '',
  };
  return [
    item.title,
    entry['author']?.toString() ?? '',
    source,
    sourceLabel,
  ].join('\n').toLowerCase();
}

int _lastReadMillis(ReadingRankItem item) {
  final value = item.entry['time'];
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString().trim() ?? '') ?? 0;
}

enum ReadingActivity { reading, listening, watching }

/// Aggregates the local reading history and the measured read-time map into
/// what 我的 shows. Pure: callers pass store snapshots and a clock.
class ReadingStats {
  /// Minutes per unpadded Hive day key (`2026-1-2`).
  final Map<String, double> dayMinutes;

  /// Books sorted by total minutes, longest first.
  final List<ReadingRankItem> rank;

  final Map<String, Map<ReadingActivity, double>> _byActivity;

  const ReadingStats._(this.dayMinutes, this.rank, this._byActivity);

  static const empty = ReadingStats._({}, [], {});

  factory ReadingStats.from({
    required List<Map<String, dynamic>> history,
    required Map<String, Map<String, double>> readTime,
    Map<String, String> readTimeKinds = const {},
  }) {
    final days = <String, double>{};
    final byActivity = <String, Map<ReadingActivity, double>>{};
    void record(String day, double minutes, Object? kind) {
      days[day] = (days[day] ?? 0) + minutes;
      final activity = switch (kind) {
        'audio' => ReadingActivity.listening,
        'video' || 'manju' => ReadingActivity.watching,
        _ => ReadingActivity.reading,
      };
      final totals = byActivity.putIfAbsent(day, () => {});
      totals[activity] = (totals[activity] ?? 0) + minutes;
    }

    final rank = _aggregate(history, readTime, readTimeKinds, record);
    return ReadingStats._(days, rank, byActivity);
  }

  double activityMinutesOn(DateTime day, ReadingActivity activity) =>
      _byActivity[readingDayKey(day)]?[activity] ?? 0;

  bool get isEmpty => dayMinutes.isEmpty;

  double get totalMinutes => dayMinutes.values.fold(0, (a, b) => a + b);

  double minutesOn(DateTime day) => dayMinutes[readingDayKey(day)] ?? 0;

  /// Monday through [today] of the current calendar week.
  double weekMinutes(DateTime today) {
    var sum = 0.0;
    for (var back = 0; back < today.weekday; back++) {
      sum += minutesOn(DateTime(today.year, today.month, today.day - back));
    }
    return sum;
  }

  /// Consecutive days with reading, ending today. A day not yet read keeps
  /// yesterday's streak alive, so the count does not drop to 0 at midnight.
  int streakDays(DateTime today) {
    var day = DateTime(today.year, today.month, today.day);
    if (minutesOn(day) <= 0) day = DateTime(day.year, day.month, day.day - 1);
    var streak = 0;
    while (minutesOn(day) > 0) {
      streak++;
      day = DateTime(day.year, day.month, day.day - 1);
    }
    return streak;
  }
}

String readingDayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

/// Sixteen calendar weeks, with Monday in the first row of every column.
List<DateTime> readingHeatmapDates(DateTime selected) {
  final start = DateTime(
    selected.year,
    selected.month,
    selected.day - (selected.weekday - DateTime.monday) - 15 * 7,
  );
  return [
    for (var index = 0; index < 112; index++)
      DateTime(start.year, start.month, start.day + index),
  ];
}

/// Heatmap intensity 0–4 for a day's minutes.
int readingHeatLevel(double minutes) {
  if (minutes <= 0) return 0;
  if (minutes < 10) return 1;
  if (minutes < 30) return 2;
  if (minutes < 60) return 3;
  return 4;
}

String formatReadingDuration(double minutes) {
  final totalMin = minutes.round();
  if (totalMin <= 0) return '0分钟';
  final days = totalMin ~/ (24 * 60);
  final hours = (totalMin % (24 * 60)) ~/ 60;
  final mins = totalMin % 60;
  return [
    if (days > 0) '$days天',
    if (hours > 0) '$hours小时',
    if (mins > 0) '$mins分钟',
  ].join();
}

// Attribute each interval once so the weekly chart, the heatmap and the
// ranking share the same media identities and legacy time estimates.
List<ReadingRankItem> _aggregate(
  List<Map<String, dynamic>> history,
  Map<String, Map<String, double>> readTime,
  Map<String, String> readTimeKinds,
  void Function(String day, double minutes, Object? kind) record,
) {
  final byBook = <String, ReadingRankItem>{};
  // One index instead of scanning the whole history for every read-time row.
  // putIfAbsent keeps the first matching entry, like the old firstWhere.
  final historyById = <String, Map<String, dynamic>>{};
  for (final entry in history) {
    historyById.putIfAbsent(historyStatisticsId(entry), () => entry);
  }
  readTime.forEach((bookId, days) {
    final minutes = days.values.fold<double>(0, (a, b) => a + b) / 60;
    final entry =
        historyById[bookId] ??
        _historyForStatisticsId(bookId, readTimeKinds[bookId]);
    days.forEach(
      (day, seconds) =>
          record(day, seconds / 60, entry['kind'] ?? readTimeKinds[bookId]),
    );
    if (minutes <= 0) return;
    byBook[bookId] = ReadingRankItem(entry: entry, minutes: minutes);
  });
  for (final entry in history) {
    if (historySource(entry) == shuqiSourceId) continue;
    final id = historyStatisticsId(entry);
    // Feed swipes have a known short duration. Don't apply the legacy
    // ten-minute estimate. Measured time was already counted above.
    if (readTime.containsKey(id) || entry['quickPreview'] == true) continue;
    final time = (entry['time'] as num?)?.toInt() ?? 0;
    record(
      readingDayKey(DateTime.fromMillisecondsSinceEpoch(time)),
      flatBookMinutes,
      entry['kind'],
    );
    final existing = byBook[id];
    byBook[id] = ReadingRankItem(
      entry: existing?.entry ?? entry,
      minutes: (existing?.minutes ?? 0) + flatBookMinutes,
    );
  }
  return byBook.values.toList()..sort((a, b) => b.minutes.compareTo(a.minutes));
}

/// A history-shaped entry for read time whose history row was cleared, so
/// 读得最多 can still reopen the original content and kind.
Map<String, dynamic> _historyForStatisticsId(String id, [String? storedKind]) {
  for (final kind in const {'audio': '听书', 'manga': '漫画'}.entries) {
    final prefix = '${kind.key}:';
    if (!id.startsWith(prefix) || id.length == prefix.length) continue;
    final contentId = id.substring(prefix.length);
    return {
      'id': id,
      'bookId': contentId,
      'contentId': contentId,
      'kind': kind.key,
      'title': '${kind.value} $contentId',
    };
  }
  final kind = storedKind?.trim();
  return {
    'id': id,
    'bookId': id,
    'title': id,
    if (kind != null && kind.isNotEmpty) 'kind': kind,
  };
}
