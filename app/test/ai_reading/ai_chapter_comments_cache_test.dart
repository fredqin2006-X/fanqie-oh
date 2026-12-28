import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/ai_reading/ai_comment_hints.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/models/chapter_ideas.dart';

/// 假后端：章节段评清单与段落评论正文各一个真接口形状。
class _FakeBackend {
  int ideaRequests = 0;
  int commentRequests = 0;
  int activeCommentRequests = 0;
  int peakCommentRequests = 0;
  bool failIdeas = false;
  Duration commentDelay = Duration.zero;
  final requestVersions = <String?>[];

  late final http.Client client = MockClient((request) async {
    final path = request.url.path;
    if (path.startsWith('/api/v1/chapters/')) {
      ideaRequests++;
      if (failIdeas) return http.Response('unavailable', 503);
      return _json({
        'code': 0,
        'data': {
          'item_version': 'v1',
          'data': {
            for (var paragraph = 0; paragraph < 6; paragraph++)
              '$paragraph': {'count': 6 - paragraph},
          },
        },
      });
    }
    commentRequests++;
    activeCommentRequests++;
    if (activeCommentRequests > peakCommentRequests) {
      peakCommentRequests = activeCommentRequests;
    }
    requestVersions.add(request.url.queryParameters['item_version']);
    try {
      if (commentDelay > Duration.zero) {
        await Future<void>.delayed(commentDelay);
      }
      return _json({
        'code': 0,
        'data': {
          'common_list_info': {'total': 1},
          'data_list': [
            {
              'comment': {
                'comment_id': 'c1',
                'common': {
                  'content': {'text': '这里的“他”是不是写错了？'},
                },
              },
            },
          ],
        },
      });
    } finally {
      activeCommentRequests--;
    }
  });

  ApiClient get api =>
      ApiClient(client: client, baseUrl: 'http://localhost:9000');

  static http.Response _json(Map<String, dynamic> payload) =>
      http.Response.bytes(utf8.encode(jsonEncode(payload)), 200);
}

void main() {
  test('面板 4 段复用校对的 8 段结果，不重复发请求', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final model = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentFetchMaxParagraphs,
    );
    final ideas = backend.ideaRequests;
    final comments = backend.commentRequests;
    expect(model, hasLength(6));
    expect(ideas, 1);
    expect(comments, 6);

    final panel = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentHintMaxParagraphs,
    );
    expect(panel, same(model));
    expect(backend.ideaRequests, ideas);
    expect(backend.commentRequests, comments);
  });

  test('面板先取 4 段时，校对要取 8 段只补拉新增段落', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final panel = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentHintMaxParagraphs,
    );
    expect(panel, hasLength(4));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 4);

    final model = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentFetchMaxParagraphs,
    );
    expect(model, hasLength(6));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);
  });

  test('章节版本变化后不复用旧评论', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    final firstBatch = backend.commentRequests;
    expect(firstBatch, 6);

    await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v2',
    );
    expect(backend.commentRequests, firstBatch * 2);
    expect(backend.requestVersions.skip(firstBatch), everyElement('v2'));
  });

  test('拉取失败后不缓存空结果，同会话内可以重试成功', () async {
    final backend = _FakeBackend()..failIdeas = true;
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final failed = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(failed, isEmpty);
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 0);

    backend.failIdeas = false;
    final retried = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(retried, hasLength(6));
    expect(backend.ideaRequests, 2);
    expect(backend.commentRequests, 6);
  });

  test('itemVersion 为空串时按接口解析出的版本缓存并复用', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final first = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: '',
    );
    expect(first, hasLength(6));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);
    expect(backend.requestVersions, everyElement('v1'));

    final reused = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(reused, same(first));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);
  });

  test('version 为空串但传入已解析 ideas 时按 ideas.itemVersion 命中缓存', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    final ideas = backend.ideaRequests;
    final comments = backend.commentRequests;
    final chapterIdeas = ChapterIdeas(
      itemVersion: 'v1',
      paragraphs: [
        for (var i = 0; i < 6; i++) ParagraphIdeas(paraIndex: i, count: 1),
      ],
    );
    final reused = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: '',
      ideas: chapterIdeas,
    );
    expect(reused, hasLength(6));
    expect(backend.ideaRequests, ideas);
    expect(backend.commentRequests, comments);
  });

  test('覆盖同 itemId 后刷新最近使用顺序，先淘汰最久未用的条目', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache(maxEntries: 2);
    Future<void> loadItem(String itemId, String version) => cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: itemId,
      version: version,
    );

    await loadItem('a', 'v1');
    await loadItem('b', 'v1');
    expect(backend.commentRequests, 12);
    await loadItem('a', 'v2'); // 覆盖 a，顺序变为 [b, a]
    expect(backend.commentRequests, 18);
    await loadItem('c', 'v1'); // 淘汰 b
    expect(backend.commentRequests, 24);
    await loadItem('a', 'v2'); // 命中
    expect(backend.commentRequests, 24);
    await loadItem('b', 'v1'); // 已被淘汰，重新请求
    expect(backend.commentRequests, 30);
  });

  test('不同 bookId 的同名 itemId 不共用缓存', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final first = await cache.load(
      api: backend.api,
      bookId: 'book-a',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(first, hasLength(6));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);

    final second = await cache.load(
      api: backend.api,
      bookId: 'book-b',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(second, hasLength(6));
    expect(second, isNot(same(first)));
    expect(backend.ideaRequests, 2);
    expect(backend.commentRequests, 12);

    final reused = await cache.load(
      api: backend.api,
      bookId: 'book-b',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(reused, same(second));
    expect(backend.ideaRequests, 2);
    expect(backend.commentRequests, 12);
  });

  test('同章并发加载合并成一次请求', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final first = cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentFetchMaxParagraphs,
    );
    final second = cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentHintMaxParagraphs,
    );
    final results = await Future.wait([first, second]);
    expect(results[0], hasLength(6));
    expect(results[1], same(results[0]));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);
  });

  test('面板 4 段与校对 8 段并发时先等待已有请求，只补拉新增段落', () async {
    final backend = _FakeBackend()
      ..commentDelay = const Duration(milliseconds: 20);
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final panelFuture = cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentHintMaxParagraphs,
    );
    final modelFuture = cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
      maxParagraphs: kAiCommentFetchMaxParagraphs,
    );
    final results = await Future.wait([panelFuture, modelFuture]);
    expect(results[0], hasLength(4));
    expect(results[1], hasLength(6));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);
    expect(
      backend.peakCommentRequests,
      lessThanOrEqualTo(kAiCommentFetchConcurrency),
    );
    expect(backend.activeCommentRequests, 0);
  });

  test('clear 后清空缓存与进行中记录，重新拉取', () async {
    final backend = _FakeBackend();
    addTearDown(backend.client.close);
    final cache = AiChapterCommentsCache();

    final first = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(first, hasLength(6));
    expect(backend.ideaRequests, 1);
    expect(backend.commentRequests, 6);

    cache.clear();
    final second = await cache.load(
      api: backend.api,
      bookId: 'book',
      itemId: 'chapter',
      version: 'v1',
    );
    expect(second, hasLength(6));
    expect(second, isNot(same(first)));
    expect(backend.ideaRequests, 2);
    expect(backend.commentRequests, 12);
  });
}
