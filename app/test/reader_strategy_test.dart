import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reader_strategy.dart';

void main() {
  test('reads book_end_strategy.enable_recommend', () {
    final strategy = ReaderStrategy.fromPayload({
      'data': {
        'book_end_strategy': {'enable_recommend': true},
      },
    });
    expect(strategy.enableRecommend, isTrue);
  });

  test('numeric and string truthy flags count as enabled', () {
    for (final raw in [1, '1', true]) {
      final strategy = ReaderStrategy.fromPayload({
        'data': {
          'book_end_strategy': {'enable_recommend': raw},
        },
      });
      expect(strategy.enableRecommend, isTrue, reason: 'raw=$raw');
    }
  });

  test('missing or malformed payloads default to off', () {
    for (final payload in <Map<String, dynamic>>[
      {},
      {'data': null},
      {'data': 'oops'},
      {
        'data': {'book_end_strategy': 'oops'},
      },
      {
        'data': {'book_end_strategy': {}},
      },
      {
        'data': {
          'book_end_strategy': {'enable_recommend': false},
        },
      },
    ]) {
      expect(ReaderStrategy.fromPayload(payload).enableRecommend, isFalse);
    }
  });
}
