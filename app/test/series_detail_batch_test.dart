import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/series_detail_cache.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

SeriesDetail detail(String id, {String title = 't', int episodes = 1}) =>
    SeriesDetail(seriesId: id, title: title, episodeCount: episodes);

void main() {
  group('SeriesDetailCache', () {
    test('concurrent loads of different ids share one batch call', () async {
      final calls = <List<String>>[];
      final cache = SeriesDetailCache(
        batchFetcher: (ids) async {
          calls.add(List<String>.from(ids));
          return {for (final id in ids) id: detail(id, title: 'S$id')};
        },
        singleFetcher: (id) async => detail(id),
        coalesceWindow: Duration.zero,
      );
      addTearDown(cache.dispose);

      final results = await Future.wait([
        cache.load('a'),
        cache.load('b'),
        cache.load('c'),
      ]);

      expect(calls, hasLength(1));
      expect(calls.single, ['a', 'b', 'c']);
      expect(results.map((d) => d.title), ['Sa', 'Sb', 'Sc']);
    });

    test('a full batch is flushed without waiting for the window', () async {
      final calls = <List<String>>[];
      final cache = SeriesDetailCache(
        batchSize: 2,
        batchFetcher: (ids) async {
          calls.add(List<String>.from(ids));
          return {for (final id in ids) id: detail(id)};
        },
        singleFetcher: (id) async => detail(id),
        coalesceWindow: const Duration(seconds: 30),
      );
      addTearDown(cache.dispose);

      await Future.wait([cache.load('a'), cache.load('b')]);

      expect(calls, hasLength(1));
      expect(calls.single, ['a', 'b']);
    });

    test('cached entries answer without touching the network', () async {
      var batches = 0;
      final cache = SeriesDetailCache(
        batchFetcher: (ids) async {
          batches += 1;
          return {for (final id in ids) id: detail(id)};
        },
        singleFetcher: (id) async => detail(id),
        coalesceWindow: Duration.zero,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      await cache.load('a');

      expect(batches, 1);
      expect(cache.peek('a')?.seriesId, 'a');
    });

    test('a failed batch degrades to the single endpoint', () async {
      final singles = <String>[];
      final cache = SeriesDetailCache(
        batchFetcher: (ids) async => throw const ApiException('offline'),
        singleFetcher: (id) async {
          singles.add(id);
          return detail(id, title: 'single-$id');
        },
        coalesceWindow: Duration.zero,
      );
      addTearDown(cache.dispose);

      final results = await Future.wait([cache.load('a'), cache.load('b')]);

      expect(singles, ['a', 'b']);
      expect(results.map((d) => d.title), ['single-a', 'single-b']);
    });

    test(
      'a batch that skips an id still answers it from the single endpoint',
      () async {
        final cache = SeriesDetailCache(
          batchFetcher: (ids) async => {'a': detail('a', title: 'batch-a')},
          singleFetcher: (id) async => detail(id, title: 'single-$id'),
          coalesceWindow: Duration.zero,
        );
        addTearDown(cache.dispose);

        final results = await Future.wait([cache.load('a'), cache.load('b')]);

        expect(results[0].title, 'batch-a');
        expect(results[1].title, 'single-b');
      },
    );

    test('warm skips fresh ids and batches the rest', () async {
      final calls = <List<String>>[];
      final cache = SeriesDetailCache(
        batchSize: 2,
        batchFetcher: (ids) async {
          calls.add(List<String>.from(ids));
          return {for (final id in ids) id: detail(id)};
        },
        singleFetcher: (id) async => detail(id),
        coalesceWindow: Duration.zero,
      );
      addTearDown(cache.dispose);

      await cache.load('a');
      calls.clear();
      await cache.warm(['a', 'b', 'c']);

      expect(calls, [
        ['b', 'c'],
      ]);
    });

    test('warm 不会为冷却期内的失败 id 反复打上游', () async {
      var batches = 0;
      final cache = SeriesDetailCache(
        batchFetcher: (ids) async {
          batches += 1;
          throw const ApiException('offline');
        },
        singleFetcher: (id) async => detail(id),
        coalesceWindow: Duration.zero,
        failureCooldown: const Duration(minutes: 5),
      );
      addTearDown(cache.dispose);

      await cache.warm(['a']);
      await cache.warm(['a']);

      expect(batches, 1);
    });

    test(
      'a single-call failure yields an empty detail instead of throwing',
      () async {
        final cache = SeriesDetailCache(
          batchFetcher: (ids) async => const {},
          singleFetcher: (id) async => throw const ApiException('offline'),
          coalesceWindow: Duration.zero,
        );
        addTearDown(cache.dispose);

        expect((await cache.load('a')).isEmpty, isTrue);
      },
    );
  });

  group('ApiClient.seriesDetailBatch', () {
    test(
      'asks for every id in one request and parses video_data entries',
      () async {
        final requests = <Uri>[];
        final transport = MockClient((request) async {
          requests.add(request.url);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 0,
                'data': {
                  's1': {
                    'video_data': {
                      'series_id_str': 's1',
                      'series_title': 'One',
                      'episode_cnt': 3,
                    },
                  },
                  's2': {
                    'video_data': {
                      'series_id_str': 's2',
                      'series_title': 'Two',
                      'episode_cnt': 5,
                    },
                  },
                },
              }),
            ),
            200,
          );
        });
        addTearDown(transport.close);
        final api = ApiClient(
          client: transport,
          baseUrl: 'http://localhost:9000',
        );

        final batch = await api.seriesDetailBatch(['s1', 's2', 's1']);

        expect(requests, hasLength(1));
        expect(requests.single.path, '/api/v1/series/batch');
        expect(requests.single.queryParameters['series_ids'], 's1,s2');
        expect(batch.keys, ['s1', 's2']);
        expect(batch['s1']?.title, 'One');
        expect(batch['s2']?.episodeCount, 5);
      },
    );

    test('多屏分批：超过 batchSize 的 id 拆成多次批量请求', () async {
      final requests = <String>[];
      final transport = MockClient((request) async {
        requests.add(request.url.queryParameters['series_ids'] ?? '');
        final ids = (request.url.queryParameters['series_ids'] ?? '').split(
          ',',
        );
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': {
                for (final id in ids)
                  id: {
                    'video_data': {'series_id_str': id, 'series_title': id},
                  },
              },
            }),
          ),
          200,
        );
      });
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );

      final batch = await api.seriesDetailBatch([
        for (var i = 1; i <= 7; i++) 's$i',
      ]);

      expect(requests, ['s1,s2,s3,s4,s5', 's6,s7']);
      expect(batch.length, 7);
    });

    test('批量失败时逐条回落单条接口', () async {
      final paths = <String>[];
      final transport = MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path == '/api/v1/series/batch') {
          return http.Response('offline', 503);
        }
        final id = request.url.pathSegments.last;
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': {
                'video_data': {
                  'series_id_str': id,
                  'series_title': 'single-$id',
                },
              },
            }),
          ),
          200,
        );
      });
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );

      final batch = await api.seriesDetailBatch(['s1', 's2']);

      expect(paths.first, '/api/v1/series/batch');
      expect(batch['s1']?.title, 'single-s1');
      expect(batch['s2']?.title, 'single-s2');
    });

    test('批量里缺的 id 由单条补齐', () async {
      final transport = MockClient((request) async {
        if (request.url.path == '/api/v1/series/batch') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'code': 0,
                'data': {
                  's1': {
                    'video_data': {
                      'series_id_str': 's1',
                      'series_title': 'One',
                    },
                  },
                },
              }),
            ),
            200,
          );
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': {
                'video_data': {'series_id_str': 's2', 'series_title': 'Two'},
              },
            }),
          ),
          200,
        );
      });
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );

      final batch = await api.seriesDetailBatch(['s1', 's2']);

      expect(batch['s1']?.title, 'One');
      expect(batch['s2']?.title, 'Two');
    });
  });
}
