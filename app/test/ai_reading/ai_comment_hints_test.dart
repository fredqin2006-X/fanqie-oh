import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/ai_reading/ai_comment_hints.dart';

AiCommentQuote _quote(
  String text, {
  int paragraphIndex = 0,
  String userId = '',
}) =>
    AiCommentQuote(paragraphIndex: paragraphIndex, text: text, userId: userId);

void main() {
  group('读者反馈候选', () {
    test('评论里引用的原文能定位到段落与偏移', () {
      final paragraphs = ['他推开门，屋里静得可怕。', '灯还亮着，没有人。'];
      final hints = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('屋里静得可怕，这里是不是写错了？')],
      );
      expect(hints, hasLength(1));
      final hint = hints.single;
      expect(hint.paragraphIndex, 0);
      expect(hint.quoted, '屋里静得可怕');
      expect(
        paragraphs[hint.paragraphIndex].substring(hint.start, hint.end),
        hint.quoted,
      );
      expect(hint.comment, '屋里静得可怕，这里是不是写错了？');
      expect(hint.searchText, '屋里静得可怕');
    });

    test('引用落在第二段时段落号正确', () {
      final paragraphs = ['他推开门，屋里静得可怕。', '灯还亮着，没有人。'];
      final hints = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('灯还亮着', paragraphIndex: 1)],
      );
      expect(hints, hasLength(1));
      expect(hints.single.paragraphIndex, 1);
      expect(hints.single.quoted, '灯还亮着');
    });

    test('正文里出现多次的片段无法定位，丢掉', () {
      final hints = extractAiCommentHints(
        paragraphs: ['灯还亮着，没有人。', '灯还亮着，没有人。'],
        comments: [_quote('灯还亮着')],
      );
      expect(hints, isEmpty);
    });

    test('正文里根本没有的片段丢掉', () {
      final hints = extractAiCommentHints(
        paragraphs: ['他推开门，屋里静得可怕。'],
        comments: [_quote('这里的天气很好，适合出去走走')],
      );
      expect(hints, isEmpty);
    });

    test('太短的片段丢掉', () {
      final hints = extractAiCommentHints(
        paragraphs: ['他推开门，屋里静得可怕。'],
        comments: [_quote('静得可怕')],
        minLength: 5,
      );
      expect(hints, isEmpty);
    });

    test('一条评论引用两处时给出两条候选', () {
      final hints = extractAiCommentHints(
        paragraphs: ['他推开门，屋里静得可怕。', '灯还亮着，没有人。'],
        comments: [_quote('屋里静得可怕，灯还亮着，两处都有问题')],
      );
      expect(hints, hasLength(2));
      expect(hints.map((hint) => hint.paragraphIndex).toSet(), {0, 1});
    });

    test('多条评论指向同一处时只保留一条', () {
      final hints = extractAiCommentHints(
        paragraphs: ['他推开门，屋里静得可怕。'],
        comments: [_quote('屋里静得可怕'), _quote('屋里静得可怕，这里不对')],
      );
      expect(hints, hasLength(1));
    });

    test('作者标记按本书作者账号判定', () {
      final paragraphs = ['他推开门，屋里静得可怕。'];
      final hints = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('屋里静得可怕', userId: '123')],
        bookAuthorId: '2_123',
      );
      expect(hints.single.isAuthor, isTrue);

      // 别的书的作者：上游会打作者标志，但不是本书作者。
      final other = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('屋里静得可怕', userId: '456')],
        bookAuthorId: '2_123',
      );
      expect(other.single.isAuthor, isFalse);

      // 拿不到本书作者账号时就不标注。
      final unknown = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('屋里静得可怕', userId: '123')],
      );
      expect(unknown.single.isAuthor, isFalse);
    });

    test('含 emoji 的引文按 UTF-16 偏移切出完整原文', () {
      final paragraphs = ['他推开门😀屋里静得可怕。'];
      final hints = extractAiCommentHints(
        paragraphs: paragraphs,
        comments: [_quote('推开门😀屋里这里是不是写错了？')],
      );
      expect(hints, hasLength(1));
      expect(hints.single.quoted, '推开门😀屋里');
      expect(
        paragraphs[0].substring(hints.single.start, hints.single.end),
        '推开门😀屋里',
      );
    });

    test('正文为空时没有候选', () {
      expect(
        extractAiCommentHints(
          paragraphs: const [],
          comments: [_quote('屋里静得可怕')],
        ),
        isEmpty,
      );
    });
  });

  group('书源判断', () {
    test('只有番茄书源才请求番茄段评', () {
      expect(aiChapterHasFanqieComments('7123456789'), isTrue);
      expect(aiChapterHasFanqieComments(''), isFalse);
      expect(aiChapterHasFanqieComments('local_1700000000000_ab12cd'), isFalse);
      expect(
        aiChapterHasFanqieComments('com.example.plugin:book:book-1'),
        isFalse,
      );
      expect(aiChapterHasFanqieComments('shuqi:12345'), isFalse);
      expect(aiChapterHasFanqieComments('legado:abc:12345'), isFalse);
      expect(aiChapterHasFanqieComments('legado_source:book:12345'), isFalse);
      expect(aiChapterHasFanqieComments('rss_article_1'), isFalse);
      expect(aiChapterHasFanqieComments('audio:123456'), isFalse);
      expect(aiChapterHasFanqieComments('manga:123456'), isFalse);
    });
  });
}
