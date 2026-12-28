import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 书评回复的命名空间（`comment_source`）按官方 7.0.9.32 抓包固定在请求里：
/// 书评 501、段评 503。传错不会报错，只会拿到空列表，所以这里把它钉住。
void main() {
  late List<Uri> requests;

  setUp(() => AppLog.instance.clear());

  ApiClient buildClient() {
    requests = <Uri>[];
    final transport = MockClient((request) async {
      requests.add(request.url);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'data': {
              'reply_list': <dynamic>[],
              'comment_list_info': {'total': 0},
            },
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    return ApiClient(client: transport, baseUrl: 'http://localhost:9000');
  }

  test('书评回复默认走 501 命名空间，一次取 20 条', () async {
    final api = buildClient();
    await api.commentReplies('book-1', 'comment-1', groupId: 'book-1');

    final url = requests.single;
    expect(url.path, '/api/v1/comments/comment-1/replies');
    expect(url.queryParameters['comment_source'], '501');
    expect(url.queryParameters['count'], '20');
    expect(url.queryParameters['book_id'], 'book-1');
    expect(url.queryParameters['group_id'], 'book-1');
    final logs = AppLog.instance.entries
        .where((entry) => entry.tag == 'comment-replies')
        .map((entry) => entry.message)
        .toList();
    expect(logs.first, contains('event=request'));
    expect(logs.first, contains('"comment_source":"501"'));
    expect(logs[1], contains('event=received comment=comment-1 http=200'));
    expect(logs.last, contains('http=200 code=0 raw=0 parsed=0 total=0'));
  });

  test(
    'reply pages retain successful namespace and opaque cursor on empty tail',
    () async {
      final seen = <Map<String, String>>[];
      final transport = MockClient((request) async {
        final q = request.url.queryParameters;
        seen.add(q);
        return http.Response(
          jsonEncode({
            'code': 0,
            'data': {
              'reply_list': [
                if (q['comment_source'] == '501' && q['cursor'] == null)
                  {
                    'reply_id': 'r1',
                    'common': {
                      'content': {'text': 'first'},
                    },
                  },
              ],
              'comment_list_info': {
                'has_more': q['comment_source'] == '501' && q['cursor'] == null,
                'cursor': 'next/+==',
                'total': 2,
              },
            },
          }),
          200,
        );
      });
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      const comment = BookComment(id: 'c');
      final first = await api.paragraphCommentReplies(
        'b',
        'ch',
        comment,
        count: 2,
      );
      expect(first.replies.single.id, 'r1');
      expect(first.hasMore, isTrue);
      seen.clear();
      final tail = await api.paragraphCommentReplies(
        'b',
        'ch',
        comment,
        count: 2,
        cursor: first.cursor,
      );
      expect(tail.hasMore, isFalse);
      expect(seen, hasLength(1));
      expect(seen.single['comment_source'], '501');
      expect(seen.single['group_id'], 'b');
      expect(seen.single['count'], '2');
      expect(seen.single['cursor'], 'next/+==');
    },
  );

  test('回复诊断区分上游条数和解析条数，不记录响应正文', () async {
    final transport = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'data': {
              'reply_list': [
                {
                  'reply_id': 'r1',
                  'Common': {
                    'content': {'text': 'private reply text'},
                  },
                },
                {'unexpected': 'private malformed reply'},
              ],
              'comment_list_info': {'total': 2},
            },
          },
        }),
        200,
      ),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    final page = await api.commentReplies('b', 'c', groupId: 'g');
    expect(page.replies.single.text, 'private reply text');
    final logs = AppLog.instance.entries
        .map((entry) => entry.message)
        .join('\n');
    expect(logs, contains('http=200 code=0 raw=2 parsed=1 total=2'));
    expect(logs, isNot(contains('private')));
  });

  test('段评回复切到 503 命名空间', () async {
    final api = buildClient();
    await api.commentReplies(
      'book-1',
      'comment-1',
      groupId: 'book-1',
      commentSource: 503,
    );

    expect(requests.single.queryParameters['comment_source'], '503');
  });

  test('段评回复优先用评论组，缺组时用章节，并透传段落上下文', () async {
    final groups = <String>[];
    final transport = MockClient((request) async {
      final query = request.url.queryParameters;
      expect(query['comment_source'], '503');
      expect(query['book_id'], 'book-1');
      expect(query['comment_type'], '1');
      expect(query['group_type'], '1');
      expect(query['server_channel'], '38');
      expect(query['item_id'], 'chapter-1');
      expect(query['para_index'], '7');
      expect(query['item_version'], 'v1');
      final group = query['group_id']!;
      groups.add(group);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'data': {
              'data_list': [
                if (group != 'book-1')
                  {
                    'reply': {
                      'reply_id': 'reply-1',
                      'common': {
                        'content': {'text': '段评回复'},
                      },
                    },
                  },
              ],
            },
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    final withGroup = await api.paragraphCommentReplies(
      'book-1',
      'chapter-1',
      const BookComment(id: 'comment-1', groupId: 'comment-group'),
      paraIndex: 7,
      itemVersion: 'v1',
    );
    expect(withGroup.replies.single.text, '段评回复');
    expect(groups, ['comment-group']);
    groups.clear();

    final fallback = await api.paragraphCommentReplies(
      'book-1',
      'chapter-1',
      const BookComment(id: 'comment-1'),
      paraIndex: 7,
      itemVersion: 'v1',
    );
    expect(fallback.replies.single.text, '段评回复');
    expect(groups, ['chapter-1']);
  });

  test('回退 501 时不发送段落参数，且成功的组合只在同一本书复用', () async {
    final seen = <String>[];
    final transport = MockClient((request) async {
      final q = request.url.queryParameters;
      final review = q['comment_source'] == '501';
      seen.add('${q['comment_source']}:${q['group_id']}');
      if (review) {
        expect(q['comment_type'], '2');
        expect(q['group_type'], '1');
        for (final key in [
          'server_channel',
          'item_id',
          'para_index',
          'item_version',
        ]) {
          expect(q, isNot(contains(key)));
        }
      }
      return http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'reply_list': [
              if (review)
                {
                  'reply_id': 'r1',
                  'common': {
                    'content': {'text': 'reply'},
                  },
                },
            ],
          },
        }),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    Future<void> load(String book) async {
      final page = await api.paragraphCommentReplies(
        book,
        'chapter',
        const BookComment(id: 'c'),
        paraIndex: 1,
      );
      expect(page.replies.single.text, 'reply');
    }

    await load('book-1');
    expect(seen, ['503:chapter', '503:book-1', '501:book-1']);
    seen.clear();
    await load('book-1');
    expect(seen, ['501:book-1']);
    seen.clear();
    await load('book-2');
    expect(seen.first, '503:chapter');
  });

  test('全空是空态；部分查询失败且无回复时仍能重试', () async {
    var failParagraph = false;
    final transport = MockClient(
      (request) async =>
          failParagraph &&
              request.url.queryParameters['comment_source'] == '503'
          ? http.Response('unavailable', 503)
          : http.Response('{"code":0,"data":{"reply_list":[]}}', 200),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    const comment = BookComment(id: 'c');
    expect(
      (await api.paragraphCommentReplies('book', 'chapter', comment)).isEmpty,
      isTrue,
    );
    failParagraph = true;
    await expectLater(
      api.paragraphCommentReplies('book', 'chapter', comment),
      throwsA(isA<ApiException>()),
    );
    expect(
      AppLog.instance.entries
          .where((entry) => entry.tag == 'comment-replies')
          .map((entry) => entry.message),
      contains(contains('event=error comment=c http=503')),
    );
  });

  test('回复串行探测共享总超时，不会每条路线各等一轮', () async {
    final attempted = <String>[];
    final transport = MockClient((request) async {
      final q = request.url.queryParameters;
      attempted.add('${q['comment_source']}:${q['group_id']}');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return http.Response.bytes(
        utf8.encode(jsonEncode({'code': 110001, 'message': '未知异常'})),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(
      client: transport,
      baseUrl: 'http://localhost:9000',
      timeout: const Duration(milliseconds: 150),
    );
    final watch = Stopwatch()..start();
    await expectLater(
      api.paragraphCommentReplies(
        'book',
        'chapter',
        const BookComment(id: 'c'),
        paraIndex: 1,
      ),
      throwsA(isA<Exception>()),
    );
    watch.stop();
    expect(attempted.length, lessThan(3));
    expect(watch.elapsedMilliseconds, lessThan(500));
  });

  test('段评回复可显式指定 (comment_type, group_type, server_channel) 与段落上下文', () async {
    final api = buildClient();
    await api.commentReplies(
      'book-1',
      'comment-1',
      groupId: 'item-1',
      commentSource: 503,
      commentType: 1,
      groupType: 1,
      serverChannel: 38,
      itemId: 'item-1',
      paraIndex: 7,
      itemVersion: 'ver-1',
    );

    final query = requests.single.queryParameters;
    expect(query['comment_source'], '503');
    // 段评回复真正有数据的组合（503/1/1/38），错一个上游就回空列表。
    expect(query['comment_type'], '1');
    expect(query['group_type'], '1');
    expect(query['server_channel'], '38');
    // 段落上下文原样透传，书评调用方不传即保持旧请求体。
    expect(query['item_id'], 'item-1');
    expect(query['para_index'], '7');
    expect(query['item_version'], 'ver-1');
  });

  test('不传新参数时请求体与旧版本保持一致', () async {
    final api = buildClient();
    await api.commentReplies('book-1', 'comment-1', groupId: 'book-1');

    final query = requests.single.queryParameters;
    expect(query.containsKey('comment_type'), isFalse);
    expect(query.containsKey('group_type'), isFalse);
    expect(query.containsKey('server_channel'), isFalse);
    expect(query.containsKey('item_id'), isFalse);
    expect(query.containsKey('para_index'), isFalse);
    expect(query.containsKey('item_version'), isFalse);
  });
}
