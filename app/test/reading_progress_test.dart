import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/reading_progress.dart';

void main() {
  group('parseTotalUnitCount', () {
    test('parses explicit total counts across drama/novel/comic formats', () {
      expect(parseTotalUnitCount('93'), 93);
      expect(parseTotalUnitCount('全66集'), 66);
      expect(parseTotalUnitCount('共 93 集'), 93);
      expect(parseTotalUnitCount('完结 共134集'), 134);
      expect(parseTotalUnitCount('连载中 共20章'), 20);
      expect(parseTotalUnitCount('更新至45集'), 45);
      expect(parseTotalUnitCount('93集'), 93);
      expect(parseTotalUnitCount('50话'), 50);
    });

    test('rejects current-chapter labels, empty, zero, and unrelated text', () {
      expect(parseTotalUnitCount(''), isNull);
      expect(parseTotalUnitCount(null), isNull);
      expect(parseTotalUnitCount('0'), isNull);
      expect(parseTotalUnitCount('第 12 章'), isNull);
      expect(parseTotalUnitCount('第93集'), isNull);
      expect(parseTotalUnitCount('2026-11-26'), isNull);
      expect(parseTotalUnitCount('34.9万人在读'), isNull);
    });
  });

  group('unit and verb helpers', () {
    test('maps units and verbs per channel', () {
      expect(progressUnitFor('book'), '章');
      expect(progressUnitFor('book', isPdf: true), '页');
      expect(progressUnitFor('audio'), '章');
      expect(progressUnitFor('manga'), '话');
      expect(progressUnitFor('video'), '集');
      expect(progressUnitFor('manju'), '集');

      expect(progressVerbFor('book'), '已读');
      expect(progressVerbFor('manga'), '已读');
      expect(progressVerbFor('audio'), '已听');
      expect(progressVerbFor('video'), '已看');
      expect(progressVerbFor('manju'), '已看');

      expect(finishedLabelFor('book'), '已读完');
      expect(finishedLabelFor('manga'), '已读完');
      expect(finishedLabelFor('audio'), '已听完');
      expect(finishedLabelFor('video'), '已看完');
      expect(finishedLabelFor('manju'), '已看完');

      expect(currentRowLabelFor('book'), '读到这里');
      expect(currentRowLabelFor('manga'), '读到这里');
      expect(currentRowLabelFor('audio'), '听到这里');
      expect(currentRowLabelFor('video'), '看到这里');
      expect(currentRowLabelFor('manju'), '看到这里');
    });
  });

  group('computeReadingProgress — short drama & manju', () {
    test('last episode at 10% shows 99% (never 10% and never 100%)', () {
      final snap = computeReadingProgress(
        kind: 'manju',
        history: {
          'episode': 133,
          'chapterCount': 134,
          'progress': 0.10,
          'position': 10.0,
          'duration': 100.0,
        },
      );
      expect(snap.total, 134);
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
      expect(snap.wholeFraction, closeTo(0.99, 1e-6));
      expect(snap.unit, '集');
      expect(snap.verb, '已看');
    });

    test('last episode at 94.9% stays unfinished at 99%', () {
      final snap = computeReadingProgress(
        kind: 'video',
        history: {'episode': 92, 'chapterCount': 93, 'progress': 0.949},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });

    test('last episode at 95% counts as finished and 100%', () {
      final snap = computeReadingProgress(
        kind: 'manju',
        history: {'episode': 92, 'chapterCount': 93, 'progress': 0.95},
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
      expect(snap.wholeFraction, 1.0);
    });

    test('last episode at 97% (screenshot case A) is finished and 100%', () {
      final snap = computeReadingProgress(
        kind: 'manju',
        history: {'episode': 92, 'chapterCount': 93, 'progress': 0.97},
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
      expect(snap.wholeFraction, 1.0);
    });

    test(
      'last episode with completed:true is finished even if progress < 0.95',
      () {
        final snap = computeReadingProgress(
          kind: 'video',
          history: {
            'episode': 92,
            'chapterCount': 93,
            'progress': 0.0,
            'completed': true,
          },
        );
        expect(snap.finished, isTrue);
        expect(snap.percent, 100);
      },
    );

    test(
      'non-last episode at 100% is NOT finished and computes whole-series %',
      () {
        final snap = computeReadingProgress(
          kind: 'video',
          history: {'episode': 66, 'chapterCount': 100, 'progress': 1.0},
        );
        expect(snap.finished, isFalse);
        expect(snap.percent, 67);
        expect(snap.wholeFraction, closeTo(0.67, 1e-6));
      },
    );

    test('legacy record without chapterCount self-heals from MediaItem.ep', () {
      final snap = computeReadingProgress(
        kind: 'manju',
        history: {'episode': 133, 'progress': 0.10},
        fallbackEpTotal: parseTotalUnitCount('全134集'),
      );
      expect(snap.total, 134);
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });

    test(
      'legacy record without chapterCount or ep suppresses within-episode %',
      () {
        final snap = computeReadingProgress(
          kind: 'manju',
          history: {'episode': 133, 'progress': 0.10},
        );
        expect(snap.total, isNull);
        expect(snap.finished, isFalse);
        expect(snap.percent, isNull);
        expect(snap.wholeFraction, isNull);
      },
    );

    test('single-episode drama at 0s is NOT falsely finished', () {
      final snap = computeReadingProgress(
        kind: 'video',
        history: {'episode': 0, 'chapterCount': 1, 'progress': 0.0},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 0);
    });
  });

  group('computeReadingProgress — audiobook', () {
    test(
      'chapter 1/100 at 80% converts within-chapter progress to 1% whole-book',
      () {
        final snap = computeReadingProgress(
          kind: 'audio',
          history: {'episode': 0, 'chapterCount': 100, 'progress': 0.80},
        );
        expect(snap.finished, isFalse);
        expect(snap.percent, 1);
        expect(snap.wholeFraction, closeTo(0.008, 1e-6));
        expect(snap.verb, '已听');
        expect(snap.finishedLabel, '已听完');
      },
    );

    test('last chapter at 0s is NOT falsely finished (shows 99%)', () {
      final snap = computeReadingProgress(
        kind: 'audio',
        history: {'episode': 99, 'chapterCount': 100, 'progress': 0.0},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });

    test('last chapter at 95% marks finished (100%)', () {
      final snap = computeReadingProgress(
        kind: 'audio',
        history: {'episode': 99, 'chapterCount': 100, 'progress': 0.95},
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
    });
  });

  group('computeReadingProgress — comic (manga)', () {
    test('last chapter at page 0 (0.90) is unfinished and shows 90%', () {
      final snap = computeReadingProgress(
        kind: 'manga',
        history: {'episode': 9, 'chapterCount': 10, 'progress': 0.90},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 90);
      expect(snap.unit, '话');
    });

    test('last chapter of 100-chapter manga at page 0 (0.99) shows 99%', () {
      final snap = computeReadingProgress(
        kind: 'manga',
        history: {'episode': 99, 'chapterCount': 100, 'progress': 0.99},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });

    test('last chapter at >=95% intra-chapter marks finished (100%)', () {
      final snap = computeReadingProgress(
        kind: 'manga',
        history: {'episode': 9, 'chapterCount': 10, 'progress': 0.995},
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
    });

    test('legacy comic record without chapterCount caps unfinished at 99%', () {
      final snap = computeReadingProgress(
        kind: 'manga',
        history: {'episode': 99, 'progress': 0.996},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });
  });

  group('computeReadingProgress — novel (book)', () {
    test('mid-book chapter matches whole-book continuous percentage', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {'episode': 22, 'chapterCount': 146, 'progress': 22.5 / 146},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 15);
      expect(snap.unit, '章');
      expect(snap.verb, '已读');
    });

    test('single-chapter novel at offset 0 is NOT falsely finished', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {'episode': 0, 'chapterCount': 1, 'progress': 0.0},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 0);
    });

    test('last chapter at 50% (380 chapters) caps at 99%, not 100%', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {'episode': 379, 'chapterCount': 380, 'progress': 379.5 / 380},
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 99);
    });

    test('last chapter at 95% within-chapter marks finished (100%)', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {
          'episode': 379,
          'chapterCount': 380,
          'progress': 379.95 / 380,
        },
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
    });

    test('last chapter with completed:true (paged mode last page) is 100%', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {
          'episode': 379,
          'chapterCount': 380,
          'progress': 379.2 / 380,
          'completed': true,
        },
      );
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
    });

    test('directory growth invalidates old last-chapter finished state', () {
      // Previously finished at 100/100; catalogue grew to 105 chapters.
      final snap = computeReadingProgress(
        kind: 'book',
        history: {
          'episode': 99,
          'chapterCount': 100,
          'progress': 1.0,
          'completed': true,
        },
        totalUnits: 105,
      );
      expect(snap.finished, isFalse);
      expect(snap.percent, 95);
    });

    test(
      'detail page with chapterId-only history (no progress) shows 99% on last chapter',
      () {
        final snap = computeReadingProgress(
          kind: 'book',
          history: {'chapterId': 'ch-100', 'episode': 99},
          episodeOverride: 99,
          totalUnits: 100,
        );
        expect(snap.finished, isFalse);
        expect(snap.percent, 99);
      },
    );

    test('local PDF uses 页 unit and finishes on last page', () {
      final snap = computeReadingProgress(
        kind: 'book',
        history: {
          'chapterId': 'local_pdf:page:9',
          'episode': 9,
          'chapterCount': 10,
          'progress': 1.0,
        },
      );
      expect(snap.isPdf, isTrue);
      expect(snap.unit, '页');
      expect(snap.finished, isTrue);
      expect(snap.percent, 100);
    });
  });

  group('bookshelf & detail parity across all 5 channels', () {
    for (final kind in ['book', 'audio', 'manga', 'video', 'manju']) {
      test('channel $kind produces identical percent on shelf and detail', () {
        final unitScoped = isUnitScopedProgressKind(kind);
        final history = <String, dynamic>{
          'kind': kind,
          'episode': 99,
          'chapterCount': 100,
          'progress': unitScoped ? 0.50 : 99.50 / 100,
        };
        final shelf = computeReadingProgress(kind: kind, history: history);
        final detail = computeReadingProgress(
          kind: kind,
          history: history,
          episodeOverride: 99,
          totalUnits: 100,
        );
        expect(shelf.percent, detail.percent);
        expect(shelf.percent, 99);
        expect(shelf.finished, detail.finished);
        expect(shelf.finished, isFalse);
      });
    }
  });
}
