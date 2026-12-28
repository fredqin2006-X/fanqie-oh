import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/fanqie_library_import.dart';
import 'package:fqapp/models/media_item.dart';

Map<String, dynamic> source(String resource, dynamic data) => {
  'resource': resource,
  'status': 'received',
  'payload': {'code': 0, 'data': data},
};

void main() {
  group('official shelf reconciliation', () {
    Map<String, dynamic> page(int start, int count, {int? total}) =>
        source('shelf_list', {
          'total_count': ?total,
          'is_all': true,
          'limit': 2000,
          'book_shelf_info_all': [
            for (var index = start; index < start + count; index++)
              {'book_id': '$index', 'book_type': 0},
          ],
        });

    test('neither is_all nor limit proves a snapshot is complete', () {
      for (final count in [1000, 2000]) {
        final parser = FanqieLibraryImport()..addSource(page(1, count));
        expect(parser.shelfCoverage.expected, isNull);
        expect(parser.shelfCoverage.received, count);
        expect(parser.shelfCoverage.message, contains('上游未提供总数'));
        expect(parser.shelfCoverage.verified, isFalse);
      }
    });

    test('duplicates, history and details cannot make up missing books', () {
      final parser = FanqieLibraryImport()
        ..addSource(page(1, 1000, total: 5000))
        ..addSource(page(1, 1000, total: 5000))
        ..addSource(
          source('history', {
            'data_list': [
              {'book_id': '2001', 'book_type': 0},
            ],
          }),
        )
        ..addSource(source('book_detail', {'book_id': '3001'}));
      expect(parser.shelfCoverage.message, contains('应有 5000 本，实收 1000 本'));
      expect(parser.shelfCoverage.verified, isFalse);
      expect(parser.shelfIds, hasLength(1000));
    });

    test('compare active shelf identities before filtering novels', () {
      final parser = FanqieLibraryImport()
        ..addSource(
          source('shelf_info', {
            'total': '2',
            'book_shelf_info': [
              {'book_id': '1', 'book_type': 0},
              {'book_id': '2', 'book_type': 1},
              {'book_id': '3', 'book_type': 0, 'is_delete': 1},
            ],
          }),
        )
        ..addSource(
          source('folder_detail', {
            'total': 1,
            'book_list': [
              {'book_id': '1', 'book_type': 0},
            ],
          }),
        );
      expect(parser.shelfCoverage.verified, isTrue);
      expect(parser.shelfCoverage.received, 2);
      expect(parser.shelfIds, {'1'});
    });

    test('conflicting totals or unfinished pages never verify', () {
      for (final extra in [
        page(1, 1, total: 3),
        source('shelf_info', {'is_all': false, 'book_shelf_info': []}),
        <String, dynamic>{'resource': 'shelf_list', 'status': 'failed'},
        <String, dynamic>{'resource': 'folder_detail', 'status': 'incomplete'},
      ]) {
        final parser = FanqieLibraryImport()
          ..addSource(page(1, 2, total: 2))
          ..addSource(extra);
        expect(parser.shelfCoverage.verified, isFalse);
      }
    });

    test('paginated shelf pages reconcile against the upstream total', () {
      final parser = FanqieLibraryImport();
      for (var offset = 0; offset < 5000; offset += 1000) {
        parser.addSource({
          'resource': 'shelf_list',
          'status': 'received',
          'offset': offset,
          'payload': {
            'code': 0,
            'data': {
              'book_shelf_info_all': [
                for (var index = offset + 1; index <= offset + 1000; index++)
                  {'book_id': '$index', 'book_type': 0},
              ],
              'total_count': 5000,
              'has_more': offset + 1000 < 5000,
              'next_offset': offset + 1000,
            },
          },
        });
      }
      expect(parser.shelfCoverage.verified, isTrue);
      expect(parser.shelfCoverage.expected, 5000);
      expect(parser.shelfCoverage.received, 5000);
      expect(parser.shelfCoverage.message, contains('书架对账一致'));
      expect(parser.shelfIds, hasLength(5000));
      expect(parser.incomplete, 0);
    });

    test('a missing page or malformed entry blocks verification', () {
      final gap = FanqieLibraryImport()
        ..addSource({
          'resource': 'shelf_list',
          'status': 'received',
          'offset': 0,
          'payload': {
            'code': 0,
            'data': {
              'book_shelf_info_all': [
                {'book_id': '1', 'book_type': 0},
              ],
              'total_count': 2,
              'has_more': true,
              'next_offset': 1,
            },
          },
        })
        ..addSource({
          'resource': 'shelf_list',
          'status': 'received',
          'offset': 2,
          'payload': {
            'code': 0,
            'data': {
              'book_shelf_info_all': [
                {'book_id': '2', 'book_type': 0},
              ],
              'total_count': 2,
              'has_more': false,
              'next_offset': 0,
            },
          },
        });
      expect(gap.shelfCoverage.incomplete, isTrue);
      expect(gap.shelfCoverage.problem, '书架分页不连续');

      final malformed = FanqieLibraryImport()
        ..addSource(
          source('shelf_list', {
            'total_count': 2,
            'book_shelf_info_all': [
              {'book_id': '1'},
              {'book_id': '2', 'book_type': 0},
            ],
          }),
        );
      expect(malformed.shelfCoverage.incomplete, isTrue);
      expect(malformed.shelfIds, {'2'});
    });

    test('incomplete sources keep received entries but never verify', () {
      final parser = FanqieLibraryImport()
        ..addSource({
          ...source('folder_detail', {
            'book_list': [
              {'book_id': '1', 'book_type': 0},
            ],
          }),
          'status': 'incomplete',
        });
      expect(parser.incomplete, 1);
      expect(parser.shelfIds, {'1'});
      expect(parser.shelfCoverage.incomplete, isTrue);
    });
  });

  test(
    'only explicit novels enter the import; metadata alone adds nothing',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('history', {
          'data_list': [
            {
              'book_id': '101',
              'book_type': 0,
              'book_name': 'Novel',
              'read_timestamp_ms': 100,
            },
            {'book_id': '102', 'book_type': 1},
            {'book_id': '103', 'book_type': 6},
            {'book_id': '104', 'book_type': 0, 'is_delete': true},
          ],
        }),
      );
      parser.addSource(
        source('book_detail', {'book_id': '999', 'book_name': 'Unrelated'}),
      );
      expect(parser.records.map((r) => r['id']), ['101']);
      expect(parser.shelfIds, isEmpty);
      expect(parser.shelfRecords, isEmpty);
      expect(parser.hasShelfSource, isFalse);
      expect(parser.skipped, 3);
    },
  );

  test(
    'shelf and history share one identity while tracking shelf membership separately',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('shelf_list', {
          'book_shelf_info_all': [
            {'book_id': '101', 'book_type': 0},
            {'book_id': '102', 'book_type': 0},
          ],
        }),
      );
      parser.addSource(
        source('history', {
          'data_list': [
            {'book_id_str': '101', 'book_type': 0, 'read_timestamp_ms': 100},
            {
              'book_id_str': '103',
              'book_type': 0,
              'book_name': 'History Only',
              'read_timestamp_ms': 200,
            },
          ],
        }),
      );
      parser.addSource(
        source('book_detail', {
          'book_id': '101',
          'book_name': 'Novel',
          'author': 'Author',
          'thumb_url': 'https://example.com/cover.jpg',
        }),
      );
      expect(parser.hasShelfSource, isTrue);
      expect(parser.shelfSourceFailed, isFalse);
      expect(parser.records.map((r) => r['id']), ['101', '102', '103']);
      expect(parser.shelfIds, {'101', '102'});
      expect(parser.shelfRecords.map((r) => r['id']), ['101', '102']);
      final record = parser.records.firstWhere((r) => r['id'] == '101');
      expect(record['title'], 'Novel');
      expect(record['cover'], 'https://example.com/cover.jpg');
      expect(record['time'], 100);
      expect(record['fanqieImported'], true);
      expect(record.containsKey('episode'), false);
    },
  );

  test(
    'latest official chapter wins without interpreting paragraph sentinels',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('progress_list', [
          {
            'book_id': '101',
            'book_type': 0,
            'item_id': '202',
            'read_timestamp_ms': 200,
            'paragraph_id': 10000,
            'paragraph_offset': 7,
          },
        ]),
      );
      parser.addSource(
        source('progress_batch', [
          {
            'book_id': '101',
            'book_type': 0,
            'item_id': '201',
            'read_timestamp_ms': 100,
          },
        ]),
      );
      final record = parser.records.single;
      expect(parser.shelfIds, isEmpty);
      expect(record['chapterId'], '202');
      expect(record['officialAnchor'], {
        'paragraph_id': 10000,
        'paragraph_offset': 7,
      });
      expect(record.containsKey('textOffset'), false);
      expect(record.containsKey('position'), false);
    },
  );

  test('directory identity decides the resume index, not upstream order', () {
    final record = <String, dynamic>{
      'chapterId': '202',
      'officialAnchor': {'order': 8, 'real_chapter_order': 2},
    };
    final chapters = [
      Chapter(itemId: '201', title: 'First', volumeName: ''),
      Chapter(itemId: '202', title: 'Second', volumeName: ''),
    ];
    expect(resolveFanqieChapter(record, chapters), true);
    expect(record['episode'], 1);
    expect(record['progress'], .5);
    final unavailable = <String, dynamic>{'chapterId': '999'};
    expect(resolveFanqieChapter(unavailable, chapters), false);
    expect(unavailable, {'chapterId': '999'});
  });

  test('nested recommendations inside a book record are not shelf entries', () {
    final parser = FanqieLibraryImport();
    parser.addSource(
      source('shelf_list', {
        'book_shelf_info_all': [
          {
            'book_id': '101',
            'book_type': 0,
            'book_name': 'Shelved',
            'recommend_books': [
              {'book_id': '201', 'book_type': 0, 'book_name': 'Rec 1'},
              {'book_id': '202', 'book_type': 0, 'book_name': 'Rec 2'},
            ],
          },
        ],
      }),
    );
    expect(parser.records.map((r) => r['id']), ['101']);
    expect(parser.shelfIds, {'101'});
  });

  test('books nested in folders still import through non-book containers', () {
    final parser = FanqieLibraryImport();
    parser.addSource(
      source('folder_detail', {
        'folder_name': 'My folder',
        'book_list': [
          {'book_id': '101', 'book_type': 0},
          {'book_id': '102', 'book_type': 0},
        ],
        'sub_folders': [
          {
            'folder_name': 'Nested',
            'book_list': [
              {'book_id': '103', 'book_type': 0},
            ],
          },
        ],
      }),
    );
    expect(parser.records.map((r) => r['id']), ['101', '102', '103']);
    expect(parser.shelfIds, {'101', '102', '103'});
  });

  test('failed responses cannot import the payload they carry', () {
    final parser = FanqieLibraryImport();
    parser.addSource({
      ...source('progress_list', [
        {'book_id': '101', 'book_type': 0, 'item_id': '201'},
      ]),
      'status': 'failed',
    });
    expect(parser.records, isEmpty);
    expect(parser.failed, 1);
    expect(parser.shelfSourceFailed, isFalse);
  });

  test(
    'soft-deleted shelf entries stay out of shelf while history remains',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('shelf_list', {
          'book_shelf_info_all': [
            {'book_id': '101', 'book_type': 0, 'book_name': 'Kept'},
            {'book_id': '102', 'book_type': 0, 'is_delete': true},
          ],
        }),
      );
      parser.addSource(
        source('shelf_info', {
          'data_list': [
            {'book_id': '101', 'book_type': 0, 'is_delete': 1},
            {'book_id': '103', 'book_type': 0, 'book_name': 'Active'},
          ],
        }),
      );
      parser.addSource(
        source('history', {
          'data_list': [
            {
              'book_id': '101',
              'book_type': 0,
              'book_name': 'Kept In History',
              'read_timestamp_ms': 500,
            },
            {
              'book_id': '102',
              'book_type': 0,
              'book_name': 'History Too',
              'read_timestamp_ms': 600,
            },
          ],
        }),
      );

      expect(parser.shelfIds, {'103'});
      expect(parser.shelfRecords.map((r) => r['id']), ['103']);
      expect(parser.records.map((r) => r['id']), ['101', '103', '102']);
      expect(parser.skipped, 2);
    },
  );

  test(
    'non-novel books and recommend/delete containers in shelf are ignored',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('shelf_info', {
          'book_list': [
            {'book_id': '101', 'book_type': 0, 'book_name': 'Novel'},
            {
              'book_id': '102',
              'book_type': 1,
              'book_name': 'Audio',
              'recommend_books': [
                {'book_id': '103', 'book_type': 0, 'book_name': 'Nested Rec'},
              ],
            },
          ],
          'recommend_list': [
            {'book_id': '104', 'book_type': 0, 'book_name': 'Top Rec'},
          ],
          'deleted_book_list': [
            {'book_id': '105', 'book_type': 0, 'book_name': 'Deleted'},
          ],
        }),
      );

      expect(parser.records.map((r) => r['id']), ['101']);
      expect(parser.shelfIds, {'101'});
      expect(parser.skipped, 1);
    },
  );

  test(
    'failed shelf source marks shelfSourceFailed without dropping history',
    () {
      final parser = FanqieLibraryImport();
      parser.addSource({
        ...source('shelf_list', {
          'book_shelf_info_all': [
            {'book_id': '101', 'book_type': 0},
          ],
        }),
        'status': 'failed',
      });
      parser.addSource({
        'resource': 'shelf_info',
        'status': 'received',
        'payload': {'code': -1, 'data': null},
      });
      parser.addSource(
        source('history', {
          'data_list': [
            {
              'book_id': '201',
              'book_type': 0,
              'book_name': 'Read Book',
              'read_timestamp_ms': 300,
            },
          ],
        }),
      );

      expect(parser.shelfSourceFailed, isTrue);
      expect(parser.shelfIds, isEmpty);
      expect(parser.records.map((r) => r['id']), ['201']);
    },
  );
}
