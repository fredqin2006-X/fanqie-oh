import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reading_recommendation.dart';

void main() {
  Map<String, dynamic> payload(Map<String, Object?> data) => {'data': data};

  test('normalises the recommendation card fields', () {
    final recommendation = ReadingRecommendation.fromPayload(
      payload({
        'book_id': '7276384138653862966',
        'book_name': '我不是戏神',
        'author': '三九音域',
        'thumb_url': 'https://example.test/cover.heic',
        'abstract': '长夜漫漫。',
        'category_fm': '539,70',
        'tags': '都市,悬疑',
        'sub_info': '372万人在读',
        'last_chapter_title': '第401章 碎片',
        'read_count': '3720395',
        'word_number': '852869',
        'creation_status': '1',
        'score': '9.6',
      }),
    );

    expect(recommendation, isNotNull);
    final item = recommendation!.toMediaItem();
    expect(item.id, '7276384138653862966');
    expect(item.title, '我不是戏神');
    expect(item.author, '三九音域');
    expect(item.ep, '第401章 碎片');
    expect(item.kind, 'book');
    expect(item.readCount, '3720395');
    expect(item.creationStatus, 1);
    expect(item.wordNumber, 852869);
    expect(item.score, 9.6);
    expect(recommendation.subInfo, '372万人在读');
  });

  test('numeric values win over strings and bad numbers fall back', () {
    final recommendation = ReadingRecommendation.fromPayload(
      payload({
        'book_id': '1',
        'book_name': 'Book',
        'read_count': 42,
        'word_number': 'nope',
        'creation_status': 0,
        'score': 8,
      }),
    );
    expect(recommendation!.readCount, 42);
    expect(recommendation.wordNumber, 0);
    expect(recommendation.creationStatus, 0);
    expect(recommendation.score, 8);
  });

  test('missing id or title is not a usable recommendation', () {
    expect(ReadingRecommendation.fromPayload({}), isNull);
    expect(
      ReadingRecommendation.fromPayload(payload({'book_id': '1'})),
      isNull,
    );
    expect(
      ReadingRecommendation.fromPayload(payload({'book_name': 'Book'})),
      isNull,
    );
    expect(
      ReadingRecommendation.fromPayload(
        payload({'book_id': '', 'book_name': 'B'}),
      ),
      isNull,
    );
  });
}
