import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/reading_stats.dart';

void main() {
  test('brief previews never create estimated minutes or rank entries', () {
    final day = DateTime(2026, 12, 23);
    final history = [
      for (final kind in ['video', 'manju'])
        {
          'id': kind,
          'kind': kind,
          'time': day.millisecondsSinceEpoch,
          'quickPreview': true,
          'position': 2.0,
        },
    ];
    final previews = ReadingStats.from(history: history, readTime: {});
    expect(previews.dayMinutes, isEmpty);
    expect(previews.rank, isEmpty);
    expect(previews.streakDays(day), 0);

    final mixed = ReadingStats.from(
      history: [
        ...history,
        {'id': 'old', 'kind': 'video', 'time': day.millisecondsSinceEpoch},
      ],
      readTime: {
        'video': {'2026-12-23': 120},
      },
    );
    expect(
      mixed.activityMinutesOn(day, ReadingActivity.watching),
      2 + flatBookMinutes,
    );
    expect(mixed.totalMinutes, 2 + flatBookMinutes);
    expect(mixed.rank.map((row) => row.entry['id']), ['old', 'video']);
  });

  test(
    'weekly categories share measured, retained and estimated time with the heatmap',
    () {
      final day = DateTime(2026, 12, 23);
      final time = day.millisecondsSinceEpoch;
      final stats = ReadingStats.from(
        history: [
          {'id': 'same', 'kind': 'book', 'time': time},
          {'id': 'same', 'kind': 'audio', 'time': time},
          {'id': 'comic', 'kind': 'manga', 'time': time},
          {'id': 'show', 'kind': 'manju', 'time': time},
        ],
        readTime: {
          'same': {'2026-12-23': 120},
          'audio:same': {'2026-12-23': 180},
          'audio:removed': {'2026-12-23': 60},
          'show': {'2026-12-23': 270},
          'retained': {'2026-12-23': 90},
        },
        readTimeKinds: {'retained': 'video'},
      );
      expect(
        stats.activityMinutesOn(day, ReadingActivity.reading),
        2 + flatBookMinutes,
      );
      expect(stats.activityMinutesOn(day, ReadingActivity.listening), 4);
      expect(stats.activityMinutesOn(day, ReadingActivity.watching), 6);
      expect(stats.minutesOn(day), 12 + flatBookMinutes);
      expect(stats.weekMinutes(day), stats.minutesOn(day));
    },
  );

  test('heatmap columns follow calendar weeks for every selected weekday', () {
    for (var day = 1; day <= 7; day++) {
      final selected = DateTime(2026, 9, day);
      final dates = readingHeatmapDates(selected);
      expect(dates, hasLength(112));
      expect(dates.first.weekday, DateTime.monday);
      expect(dates.last.weekday, DateTime.sunday);
      expect(dates, contains(selected));
      expect(dates.last.difference(selected).inDays, lessThan(7));
      for (var column = 0; column < 16; column++) {
        expect(dates[column * 7].weekday, DateTime.monday);
      }
    }
  });

  ReadingStats statsOf(Map<String, double> secondsByDay) =>
      ReadingStats.from(history: const [], readTime: {'book': secondsByDay});

  test('this week runs Monday through today across a month boundary', () {
    // 2026-10-01 is a Thursday; its week started on Monday 2026-09-28.
    final stats = statsOf({
      '2026-9-27': 6000, // Sunday of the previous week.
      '2026-9-28': 600,
      '2026-9-30': 1200,
      '2026-10-1': 60,
      '2026-10-2': 9000, // Tomorrow.
    });
    expect(stats.weekMinutes(DateTime(2026, 10, 1)), 31);
    expect(stats.minutesOn(DateTime(2026, 10, 1)), 1);
  });

  test('streak survives a day not read yet and stops at the first gap', () {
    final stats = statsOf({
      '2026-1-1': 60,
      '2026-1-3': 60,
      '2026-1-4': 60,
      '2026-1-5': 60,
    });
    expect(stats.streakDays(DateTime(2026, 1, 5)), 3);
    expect(stats.streakDays(DateTime(2026, 1, 6)), 3);
    expect(stats.streakDays(DateTime(2026, 1, 7)), 0);
    expect(stats.streakDays(DateTime(2026, 1, 2)), 1);
  });

  test('history without measured time counts as a flat estimate', () {
    final time = DateTime(2026, 3, 4, 20).millisecondsSinceEpoch;
    final stats = ReadingStats.from(
      history: [
        {'id': 'old', 'bookId': 'old', 'title': '旧书', 'time': time},
        {'id': 'new', 'bookId': 'new', 'title': '新书', 'time': time},
        {
          'id': 'shuqi:old',
          'bookId': 'shuqi:old',
          'contentId': 'old',
          'source': 'shuqi',
          'title': '书旗书',
          'time': time,
        },
      ],
      readTime: {
        'new': {'2026-3-4': 3600},
      },
    );
    expect(stats.minutesOn(DateTime(2026, 3, 4)), 60 + flatBookMinutes);
    expect(stats.rank.map((item) => item.title), ['新书', '旧书']);
    expect(stats.rank.last.minutes, flatBookMinutes);
  });

  test('rank resolves read time through one history index, first row wins', () {
    final stats = ReadingStats.from(
      history: [
        {'id': 'x', 'bookId': 'book-1', 'title': '第一次', 'time': 1},
        {'id': 'y', 'bookId': 'book-1', 'title': '第二次', 'time': 2},
        {'id': 'other', 'bookId': 'book-2', 'title': '另一本', 'time': 3},
      ],
      readTime: {
        'book-1': {'2026-3-4': 120},
        'book-2': {'2026-3-4': 60},
      },
    );
    expect(stats.rank.map((item) => item.title), ['第一次', '另一本']);
  });

  test(
    'rank filtering and sorting preserve measured values and source identity',
    () {
      final stats = ReadingStats.from(
        history: [
          {
            'id': '42',
            'bookId': '42',
            'title': '同名书',
            'author': '甲作者',
            'source': 'fanqie',
            'kind': 'book',
            'time': DateTime(2026, 1, 2).millisecondsSinceEpoch,
          },
          {
            'id': 'shuqi:42',
            'bookId': 'shuqi:42',
            'contentId': '42',
            'title': '同名书',
            'author': '乙作者',
            'source': 'shuqi',
            'kind': 'book',
            'time': DateTime(2026, 1, 3).millisecondsSinceEpoch,
          },
          {
            'id': 'other',
            'bookId': 'other',
            'title': 'Alpha',
            'author': '丙作者',
            'source': 'fanqie',
            'kind': 'book',
            'time': DateTime(2026, 1, 1).millisecondsSinceEpoch,
          },
        ],
        readTime: {
          '42': {'2026-1-2': 1200},
          'shuqi:42': {'2026-1-3': 600},
          'other': {'2026-1-1': 1800},
        },
      );

      final sameTitle = filterAndSortReadingRank(
        stats.rank,
        query: '  同名书  ',
        sort: ReadingRankSort.title,
      );
      expect(sameTitle, hasLength(2));
      expect(sameTitle.map((item) => item.minutes), [20, 10]);
      expect(sameTitle.map((item) => item.entry['source']), [
        'fanqie',
        'shuqi',
      ]);
      expect(sameTitle.map((item) => item.entry['id']), ['42', 'shuqi:42']);
      expect(
        filterAndSortReadingRank(stats.rank, query: '乙作者').single.entry['id'],
        'shuqi:42',
      );
      expect(
        filterAndSortReadingRank(
          stats.rank,
          query: '书旗',
        ).single.entry['source'],
        'shuqi',
      );

      expect(
        filterAndSortReadingRank(
          stats.rank,
          sort: ReadingRankSort.duration,
        ).map((item) => item.title),
        ['Alpha', '同名书', '同名书'],
      );
      expect(
        filterAndSortReadingRank(
          stats.rank,
          sort: ReadingRankSort.recent,
        ).map((item) => item.entry['id']),
        ['shuqi:42', '42', 'other'],
      );
      expect(
        filterAndSortReadingRank(
          stats.rank,
          sort: ReadingRankSort.title,
        ).map((item) => item.entry['id']),
        ['other', '42', 'shuqi:42'],
      );

      // Search is literal, so an invalid regular-expression fragment is safe.
      expect(filterAndSortReadingRank(stats.rank, query: '['), isEmpty);
      expect(filterAndSortReadingRank(stats.rank, query: 'missing'), isEmpty);
      expect(filterAndSortReadingRank(stats.rank, query: '   '), hasLength(3));
      expect(ReadingRankSort.fromValue('unexpected'), ReadingRankSort.duration);
    },
  );

  test('read time without history keeps its content id and kind', () {
    final stats = ReadingStats.from(
      history: const [],
      readTime: {
        'audio:42': {'2026-3-4': 120},
        'orphan': {'2026-3-4': 60},
      },
      readTimeKinds: {'orphan': 'video'},
    );
    final audio = stats.rank.first.entry;
    expect(audio['contentId'], '42');
    expect(audio['kind'], 'audio');
    expect(audio['title'], '听书 42');
    expect(stats.rank.last.entry['kind'], 'video');
  });

  test('durations read as days, hours and minutes', () {
    expect(formatReadingDuration(0), '0分钟');
    expect(formatReadingDuration(59.6), '1小时');
    expect(formatReadingDuration(24 * 60 + 61), '1天1小时1分钟');
  });
}
