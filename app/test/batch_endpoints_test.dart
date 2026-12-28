import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 批量列表端点：`/api/v1/books/batch`（官方 `bookapi/multi-detail`）与
/// `/api/v1/chapters/infos`（官方 `directory/all_infos`）。
///
/// 这两个端点是书架 / 历史列表页的主力：一次请求带一串 id，核心按上游上限
/// 切片后把 `data` 拼回一个数组，所以这里断言的是「一次调用 = 一条请求 +
/// 多行结果」，以及返回的扁平字段能直接被 `BookDetail.fromPayload` 解释。
void main() {
  test('批量详情用逗号 id 打一条请求，并逐行返回', () async {
    final requests = <http.Request>[];
    final transport = MockClient((request) async {
      requests.add(request);
      final ids = request.url.queryParameters['ids']!.split(',');
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'message': 'SUCCESS',
            'data': [
              for (final id in ids)
                {
                  'book_id': id,
                  'book_name': '书名$id',
                  'author': '作者',
                  'serial_count': '512',
                  'read_count': '311813',
                },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    final rows = await api.bookDetailsBatch(const [
      '7535538904091331608',
      '7535538904091331609',
    ]);

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/v1/books/batch');
    expect(
      requests.single.url.queryParameters['ids'],
      '7535538904091331608,7535538904091331609',
    );
    expect(rows, hasLength(2));

    // 扁平字段要能直接喂给详情模型（与 /detail 同一套 schema）
    final detail = BookDetail.fromPayload(rows.first);
    expect(detail.bookId, '7535538904091331608');
    expect(detail.title, '书名7535538904091331608');
    expect(detail.serialCount, 512);
  });

  test('批量详情传空列表时一条请求都不打', () async {
    var calls = 0;
    final transport = MockClient((request) async {
      calls++;
      return http.Response('{"code":0,"data":[]}', 200);
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    expect(await api.bookDetailsBatch(const []), isEmpty);
    expect(await api.bookDetailsBatch(const ['', '']), isEmpty);
    expect(calls, 0);
  });

  test('批量章节信息走 /api/v1/chapters/infos，条目是目录同款字段', () async {
    final requests = <http.Request>[];
    final transport = MockClient((request) async {
      requests.add(request);
      final ids = request.url.queryParameters['ids']!.split(',');
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'data': [
              for (final id in ids)
                {
                  'item_id': id,
                  'book_id': '7535538904091331608',
                  'title': '第1章 入室者',
                  'order': '1',
                  'volume_name': '作品正文卷',
                  'version':
                      'f9b836da08911fb1427fd8d317c86393_1_ce2c7e9293bc5aa',
                  'chapter_word_number': 2181,
                },
            ],
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    final rows = await api.chapterInfosBatch(const ['7535560160094194750']);

    expect(requests.single.url.path, '/api/v1/chapters/infos');
    expect(requests.single.url.queryParameters['ids'], '7535560160094194750');
    expect(rows.single['volume_name'], '作品正文卷');
    expect(rows.single['chapter_word_number'], 2181);
  });
}
