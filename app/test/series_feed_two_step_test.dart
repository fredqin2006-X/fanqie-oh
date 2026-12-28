import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/api_client.dart';

/// 官方短剧 feed 是两段接口：`bookapi/bookmall/tab` 只给出这个 tab 的 cell
/// （`cell_id_str`）和 session，卡片本体由 `bookapi/bookmall/cell/change` 返回
/// （`com/dragon/read/shortvideo/common/c.java`）。这里钉住调用形状。
///
/// 看剧(8)/漫剧(24) 走两段；推荐(16) 有意只走第一段（它的卡是服务端模板卡，
/// 第二段只会把它变成更多空卡）。
void main() {
  late List<String> calls;
  var feedWorks = true;

  /// 第二段的卡片形状照真实响应：卡片在 `data.cell_view.cell_data[]`，每张卡自带
  /// `video_data[]`。推荐频道的模板卡（`show_type=407`）用 `series_*` 字段，且数字型
  /// `series_id` 已被上游截断成 double，精确值只在 `series_id_str`。
  String feedBody(int offset) => jsonEncode({
    'code': 0,
    'data': {
      'next_offset': offset + 5,
      'session_id': 'flow-$offset',
      'cell_view': {
        'cell_name': '猜你喜欢',
        'cell_data': [
          {
            'video_data': [
              {
                'series_id': 7669730394324880000,
                'series_id_str': '7669730394324880409',
                'series_title': '悍妻替嫁，从前说',
                'series_cover': 'https://example.invalid/tpl.jpg',
                'video_detail': {'content_type': 1004},
              },
            ],
          },
          {
            'video_data': [
              {
                'series_id': '222',
                'video_detail': {'content_type': 1004},
              },
            ],
          },
        ],
      },
    },
  });

  /// 第一段的 tab 条目。`withCard` 时它自己带一张卡，用来验证退回路径。
  String tabBody({bool withCard = false}) => jsonEncode({
    'code': 0,
    'data': {
      'tab_item': [
        {
          'tab_type': 8,
          'session_id': 'tab-session',
          if (withCard) 'next_offset': 3,
          if (withCard)
            'cell_data': [
              {
                'video_data': [
                  {
                    'series_id': 333,
                    'video_detail': {'content_type': 1004},
                  },
                ],
              },
            ],
        },
      ],
      // 上游把数字型 cell_id 写成 double，只有 cell_id_str 是精确值。
      'cell_id_str': '7294257141911650341',
    },
  });

  ApiClient buildClient({bool withCard = false}) {
    calls = <String>[];
    feedWorks = true;
    return ApiClient(
      baseUrl: 'http://backend.invalid',
      client: MockClient((request) async {
        calls.add(request.url.toString());
        if (request.url.path.endsWith('/recommend/homepage')) {
          return http.Response.bytes(
            utf8.encode(tabBody(withCard: withCard)),
            200,
          );
        }
        if (!feedWorks) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'code': 101116})),
            200,
          );
        }
        final offset =
            int.tryParse(request.url.queryParameters['offset'] ?? '0') ?? 0;
        return http.Response.bytes(utf8.encode(feedBody(offset)), 200);
      }),
    );
  }

  test('推荐/看剧先取 cell 再取卡片，模板卡的标题封面与精确 id 都拿到', () async {
    final page = await buildClient().homepagePage(tabType: 16, offset: 0);

    // 模板卡（show_type=407）：标题/封面走 series_*，id 取未截断的 series_id_str。
    final first = page.items.first;
    expect(first.id, '7669730394324880409');
    expect(first.seriesId, '7669730394324880409');
    expect(first.title, '悍妻替嫁，从前说');
    expect(first.cover, 'https://example.invalid/tpl.jpg');
    expect(page.items.map((item) => item.id), ['7669730394324880409', '222']);
    expect(page.nextOffset, 5);
    expect(page.sessionId, 'flow-0');
    expect(calls, hasLength(2));
    expect(calls.first, contains('/recommend/homepage'));
    expect(calls.last, contains('/recommend/series-feed'));
    expect(calls.last, contains('cell_id=7294257141911650341'));
    expect(calls.last, contains('client_template=2'));
    // 首屏是 ChangeFilter(2)。
    expect(calls.last, contains('unlimited_selector_change_type=2'));
  });

  test('翻页只打第二段，用 GetMore 带上游标和 session', () async {
    final client = buildClient();
    await client.homepagePage(tabType: 8, offset: 0);
    calls.clear();

    await client.homepagePage(tabType: 8, offset: 5, sessionId: 'flow-0');

    expect(calls, hasLength(1));
    expect(calls.single, contains('/recommend/series-feed'));
    expect(calls.single, contains('unlimited_selector_change_type=1'));
    expect(calls.single, contains('offset=5'));
    expect(calls.single, contains('session_id=flow-0'));
    expect(calls.single, contains('cell_id=7294257141911650341'));
  });
  test('首屏第二段失败时退回第一段，不抛异常', () async {
    final client = buildClient(withCard: true);
    // 第二段开始失败，模拟老后端没有这个端点（404）或上游 101116。
    feedWorks = false;

    final page = await client.homepagePage(tabType: 8, offset: 0);

    expect(calls, hasLength(2));
    expect(calls.last, contains('/recommend/series-feed'));
    expect(page.items.map((item) => item.id), ['333']);
    expect(page.sessionId, 'tab-session');
  });

  test('翻页时第二段失败会退回第一段，而不是抛错中断', () async {
    final client = buildClient(withCard: true);
    await client.homepagePage(tabType: 8, offset: 0);

    // 第二段开始失败，模拟上游 101116。
    feedWorks = false;
    calls.clear();

    final page = await client.homepagePage(
      tabType: 8,
      offset: 5,
      sessionId: 'flow-0',
    );

    expect(calls.first, contains('/recommend/series-feed'));
    expect(calls, hasLength(2));
    expect(calls.last, contains('/recommend/homepage'));
    // 退回后仍拿到第一段那张卡，调用方不会因为异常而停止翻页。
    expect(page.items.map((item) => item.id), ['333']);
    // 第一段的游标（3）没有前进超过请求的 offset（5），客户端按既有规则丢弃它——
    // 这正是老路径的行为，不是这次改动引入的。
    expect(page.nextOffset, isNull);
  });

  test('非视频 tab 只打第一段', () async {
    await buildClient().homepagePage(tabType: 2, offset: 0);

    expect(calls, hasLength(1));
    expect(calls.single, contains('/recommend/homepage'));
  });

  /// 听书 `cell/change` 的真实形状：337 爆款网文听听看 → 338 猜你喜欢 →
  /// 339 → book_data[]，每页 12 张（这里用 2 张缩小夹具）。
  String audioFeedBody(int offset, {bool hasMore = true}) => jsonEncode({
    'code': 0,
    'data': {
      'next_offset': offset + 2,
      'has_more': hasMore,
      'session_id': 'audio-session',
      'cell_view': {
        'cell_id': 6817992611702243336,
        'cell_id_str': '6817992611702243336',
        'show_type': 337,
        'cell_name': '爆款网文听听看',
        'cell_data': [
          {
            'show_type': 338,
            'cell_name': '猜你喜欢',
            'cell_data': [
              for (var index = 0; index < 2; index++)
                {
                  'show_type': 339,
                  'cell_name': '',
                  'book_data': [
                    {
                      'book_id': 'audio-${offset + index}',
                      'book_name': '听书 ${offset + index}',
                      'author': '作者${offset + index}',
                      'thumb_url': 'https://example.invalid/audio.jpg',
                      'category': '悬疑',
                      'serial_count': '100',
                    },
                  ],
                },
            ],
          },
        ],
      },
    },
  });

  String audioTabBody() => jsonEncode({
    'code': 0,
    'data': {
      'tab_index': 1,
      'tab_item': [
        {'tab_type': 2, 'title': '推荐', 'cell_id_str': 'wrong-cell-id'},
        {
          'tab_type': 5,
          'title': '听书',
          'session_id': 'tab-session',
          'cell_id_str': '6817992611702243336',
        },
      ],
    },
  });

  ApiClient buildAudioClient({
    bool feedWorks = true,
    bool hasMore = true,
    bool withCellId = true,
  }) {
    calls = <String>[];
    return ApiClient(
      baseUrl: 'http://backend.invalid',
      client: MockClient((request) async {
        calls.add(request.url.toString());
        if (request.url.path.endsWith('/recommend/homepage')) {
          final body = withCellId
              ? audioTabBody()
              : jsonEncode({
                  'code': 0,
                  'data': {
                    'tab_index': 1,
                    'tab_item': [
                      {'tab_type': 2, 'title': '推荐'},
                      {'tab_type': 5, 'title': '听书'},
                    ],
                  },
                });
          return http.Response.bytes(utf8.encode(body), 200);
        }
        if (!feedWorks) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'code': 101116})),
            200,
          );
        }
        final offset =
            int.tryParse(request.url.queryParameters['offset'] ?? '0') ?? 0;
        return http.Response.bytes(
          utf8.encode(audioFeedBody(offset, hasMore: hasMore)),
          200,
        );
      }),
    );
  }

  test('听书首屏走 series-feed，参数与 HAR 对齐并保留 337 区块', () async {
    final client = buildAudioClient();

    final page = await client.homepagePage(tabType: 5, offset: 0);

    expect(calls, hasLength(2));
    expect(calls.first, contains('/recommend/homepage'));
    expect(calls.first, contains('tab_type=5'));
    final series = Uri.parse(calls.last);
    expect(series.path, endsWith('/recommend/series-feed'));
    final query = series.queryParameters;
    expect(query['cell_id'], '6817992611702243336');
    expect(query['tab_type'], '5');
    expect(query['client_template'], '12');
    expect(query['client_req_type'], '2');
    expect(query['offset'], '0');
    expect(query['unlimited_selector_change_type'], '1');
    expect(query['change_type'], '0');
    expect(query['algo_type'], '167');
    expect(query['session_id'], 'tab-session');

    expect(page.items.map((item) => item.id), ['audio-0', 'audio-1']);
    expect(page.items.every((item) => item.kind == 'audio'), isTrue);
    expect(page.nextOffset, 2);
    expect(page.sessionId, 'audio-session');
    expect(page.cells, hasLength(1));
    expect(page.cells.single.showType, 337);
    expect(page.cells.single.name, '爆款网文听听看');
    expect(page.cells.single.flatten().map((item) => item.id), [
      'audio-0',
      'audio-1',
    ]);
  });

  test('听书翻页只打 series-feed，带 next_offset 与 session 游标', () async {
    final client = buildAudioClient();
    await client.homepagePage(tabType: 5, offset: 0);
    calls.clear();

    final page = await client.homepagePage(
      tabType: 5,
      offset: 2,
      sessionId: 'audio-session',
    );

    expect(calls, hasLength(1));
    expect(calls.single, contains('/recommend/series-feed'));
    final query = Uri.parse(calls.single).queryParameters;
    expect(query['cell_id'], '6817992611702243336');
    expect(query['tab_type'], '5');
    expect(query['client_template'], '12');
    expect(query['offset'], '2');
    expect(query['unlimited_selector_change_type'], '1');
    expect(query['session_id'], 'audio-session');
    expect(page.items.map((item) => item.id), ['audio-2', 'audio-3']);
    expect(page.nextOffset, 4);
    expect(page.sessionId, 'audio-session');
  });

  test('听书续页第二段失败直接抛错，不退回首屏数据', () async {
    var feedWorks = true;
    calls = <String>[];
    final client = ApiClient(
      baseUrl: 'http://backend.invalid',
      client: MockClient((request) async {
        calls.add(request.url.toString());
        if (request.url.path.endsWith('/recommend/homepage')) {
          return http.Response.bytes(utf8.encode(audioTabBody()), 200);
        }
        if (!feedWorks) {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'code': 101116})),
            200,
          );
        }
        final offset =
            int.tryParse(request.url.queryParameters['offset'] ?? '0') ?? 0;
        return http.Response.bytes(utf8.encode(audioFeedBody(offset)), 200);
      }),
    );
    await client.homepagePage(tabType: 5, offset: 0);
    calls.clear();
    feedWorks = false;

    await expectLater(
      client.homepagePage(tabType: 5, offset: 2, sessionId: 'audio-session'),
      throwsA(isA<Exception>()),
    );

    expect(calls, hasLength(1));
    expect(calls.single, contains('/recommend/series-feed'));
    expect(calls.single, isNot(contains('/recommend/homepage')));
  });

  test('听书首屏第二段失败直接抛错，不退回首屏', () async {
    final client = buildAudioClient(feedWorks: false);

    await expectLater(
      client.homepagePage(tabType: 5, offset: 0),
      throwsA(isA<Exception>()),
    );

    expect(calls, hasLength(2));
    expect(calls.first, contains('/recommend/homepage'));
    expect(calls.last, contains('/recommend/series-feed'));
  });

  test('听书 has_more=false 时不返回下一页游标', () async {
    final page = await buildAudioClient(
      hasMore: false,
    ).homepagePage(tabType: 5, offset: 0);

    expect(page.items, hasLength(2));
    expect(page.nextOffset, isNull);
  });

  test('听书首屏缺少 cell_id 时直接报错', () async {
    final client = buildAudioClient(withCellId: false);

    await expectLater(
      client.homepagePage(tabType: 5, offset: 0),
      throwsA(isA<StateError>()),
    );
    expect(calls, hasLength(1));
    expect(calls.single, contains('/recommend/homepage'));
  });

  test('听书翻页缺少 cell_id 时直接报错，不退回第一段', () async {
    final client = buildAudioClient();

    await expectLater(
      client.homepagePage(tabType: 5, offset: 2, sessionId: 'audio-session'),
      throwsA(isA<StateError>()),
    );
    expect(calls, isEmpty);
  });
}
