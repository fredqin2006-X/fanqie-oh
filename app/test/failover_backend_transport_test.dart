import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/failover_backend_transport.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/vps_backend_transport.dart';
import 'package:fqapp/services/vps_fallback_preferences.dart';
import 'package:fqapp/services/vps_hmac_signer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _LocalHandler =
    Future<BackendResponse> Function(
      String method,
      Uri url,
      Uint8List? body,
      Duration? timeout,
      BackendRequest? request,
    );

class _FakeLocalTransport implements BackendTransport {
  _FakeLocalTransport(this.handler);

  _LocalHandler handler;
  final List<({String method, Uri url, Uint8List? body})> calls = [];

  @override
  String get baseUrl => 'http://127.0.0.1:18921';

  @override
  String get capability => 'local-cap';

  @override
  int get routeEpoch => 0;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) {
    calls.add((method: method, url: url, body: body));
    return handler(method, url, body, timeout, request);
  }

  @override
  Future<void> close() async {}
}

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

BackendResponse _jsonResponse(
  Object payload, {
  int statusCode = 200,
  String? resourceBase,
}) => BackendResponse(
  statusCode,
  Uint8List.fromList(utf8.encode(jsonEncode(payload))),
  'application/json',
  resourceBase: resourceBase,
);

void main() {
  const vpsUrl = 'https://vps.example.com';
  const vpsSecret = 'failover-test-hmac-secret-123456';

  late InMemorySecureKeyStorage secureStorage;
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secureStorage = InMemorySecureKeyStorage();
    now = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000);
    VpsFallbackPreferences.instance.resetForTest(secretStorage: secureStorage);
    await VpsFallbackPreferences.instance.save(
      const VpsFallbackConfig(
        mode: BackendRouteMode.auto,
        serverUrl: vpsUrl,
        failureThreshold: 3,
        recoveryIntervalSeconds: 60,
      ),
      customSecret: vpsSecret,
    );
  });

  tearDown(() {
    VpsFallbackPreferences.instance.resetForTest();
  });

  FailoverBackendTransport buildFailover({
    required _FakeLocalTransport local,
    required Future<http.Response> Function(http.Request request) vpsHandler,
  }) {
    final vpsClient = MockClient(vpsHandler);
    final vpsTransport = VpsBackendTransport(
      preferences: VpsFallbackPreferences.instance,
      client: vpsClient,
      clock: () => now,
    );
    final failover = FailoverBackendTransport(
      localTransport: local,
      vpsTransport: vpsTransport,
      preferences: VpsFallbackPreferences.instance,
      clock: () => now,
    );
    addTearDown(() async {
      await failover.close();
      vpsClient.close();
    });
    return failover;
  }

  group('Auto mode failover & recovery', () {
    test('更新远程密钥保留自动回切计时，清除配置后停止使用远程', () async {
      final prefs = VpsFallbackPreferences.instance;
      final local = _FakeLocalTransport(
        (_, _, _, _, _) async => _jsonResponse({'ok': true}),
      );
      final transport = buildFailover(
        local: local,
        vpsHandler: (_) async => http.Response('remote', 200),
      );
      final target = Uri.parse('${local.baseUrl}/api/v1/books/1');
      transport.markLocalUnavailable('本地启动失败');
      final switched = now;
      final previousEpoch = transport.routeEpoch;
      now = now.add(const Duration(seconds: 50));
      await prefs.save(prefs.config.value, customSecret: 'updated-test-key');
      expect(transport.routeEpoch, greaterThan(previousEpoch));
      expect(transport.state.value.activeRoute, ActiveBackendRoute.vps);
      expect(transport.state.value.lastSwitchAt, switched);
      expect(transport.state.value.lastFailureReason, '本地启动失败');
      expect(transport.state.value.localAvailable, isFalse);
      await transport.send('GET', target);
      expect(local.calls, isEmpty);
      now = now.add(const Duration(seconds: 10));
      await transport.send('GET', target);
      expect(local.calls.map((call) => call.url.path), [
        '/health',
        target.path,
      ]);
      expect(transport.state.value.activeRoute, ActiveBackendRoute.local);

      transport.markLocalUnavailable('本地启动失败');
      await prefs.save(prefs.config.value, customSecret: '');
      expect(transport.state.value.vpsConfigured, isFalse);
      expect(transport.state.value.activeRoute, ActiveBackendRoute.local);
    });

    test(
      'keeps local for first 2 failures, auto-trips on 3rd and seamlessly returns VPS response',
      () async {
        final vpsRequests = <http.Request>[];
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          return _jsonResponse({'error': 'upstream error'}, statusCode: 503);
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsRequests.add(request);
            return http.Response(
              jsonEncode({'code': 0, 'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        final target = Uri.parse('http://127.0.0.1:18921/api/v1/search?q=test');
        final initialEpoch = failover.routeEpoch;

        // Failure 1 -> still local, VPS untouched.
        final r1 = await failover.send('GET', target);
        expect(r1.statusCode, 503);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
        expect(failover.state.value.consecutiveLocalFailures, 1);
        expect(vpsRequests, isEmpty);

        // Failure 2 -> still local, VPS untouched.
        final r2 = await failover.send('GET', target);
        expect(r2.statusCode, 503);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
        expect(failover.state.value.consecutiveLocalFailures, 2);
        expect(vpsRequests, isEmpty);

        // Failure 3 -> trips circuit AND transparently serves VPS response!
        final r3 = await failover.send('GET', target);
        expect(r3.statusCode, 200);
        expect(jsonDecode(utf8.decode(r3.body)), {'code': 0, 'source': 'vps'});
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        expect(failover.state.value.localAvailable, isFalse);
        expect(failover.state.value.lastSwitchAt, now);
        expect(failover.routeEpoch, initialEpoch + 1);
        expect(vpsRequests, hasLength(1));

        // Subsequent request within 60s cooldown goes straight to VPS.
        final localCountBefore = local.calls.length;
        now = now.add(const Duration(seconds: 30));
        final r4 = await failover.send('GET', target);
        expect(r4.statusCode, 200);
        expect(local.calls.length, localCountBefore);
        expect(vpsRequests, hasLength(2));
      },
    );

    test(
      'half-open probe after 60s recovers back to local when /health and trial GET succeed',
      () async {
        var localHealthy = false;
        final vpsPaths = <String>[];
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/health') {
            return _jsonResponse({
              'ok': localHealthy,
            }, statusCode: localHealthy ? 200 : 503);
          }
          if (!localHealthy) {
            throw const SocketException('local down');
          }
          return _jsonResponse({'code': 0, 'source': 'local'});
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsPaths.add(request.url.path);
            return http.Response(
              jsonEncode({'code': 0, 'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        final target = Uri.parse(
          'http://127.0.0.1:18921/api/v1/books/1/detail',
        );
        await expectLater(
          failover.send('GET', target),
          throwsA(isA<SocketException>()),
        );
        await expectLater(
          failover.send('GET', target),
          throwsA(isA<SocketException>()),
        );
        final tripped = await failover.send('GET', target);
        expect(jsonDecode(utf8.decode(tripped.body))['source'], 'vps');
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        final epochOnVps = failover.routeEpoch;

        // Advance past 60s cooldown with local now healthy.
        now = now.add(const Duration(seconds: 60));
        localHealthy = true;
        local.calls.clear();
        vpsPaths.clear();

        final recovered = await failover.send('GET', target);
        expect(recovered.statusCode, 200);
        expect(jsonDecode(utf8.decode(recovered.body))['source'], 'local');
        expect(local.calls.map((c) => c.url.path).toList(), [
          '/health',
          '/api/v1/books/1/detail',
        ]);
        expect(vpsPaths, isEmpty);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
        expect(failover.state.value.consecutiveLocalFailures, 0);
        expect(failover.state.value.localAvailable, isTrue);
        expect(failover.state.value.lastFailureReason, isNull);
        expect(failover.routeEpoch, epochOnVps + 1);
      },
    );

    test(
      'half-open probe stays on VPS and serves via VPS with zero error when trial GET fails',
      () async {
        final vpsPaths = <String>[];
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/health') {
            return _jsonResponse({'ok': true}, statusCode: 200);
          }
          // Local /health succeeded, but business trial returns 502.
          return _jsonResponse({'error': 'trial failed'}, statusCode: 502);
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsPaths.add(request.url.path);
            return http.Response(
              jsonEncode({'code': 0, 'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        final target = Uri.parse(
          'http://127.0.0.1:18921/api/v1/books/2/detail',
        );
        await failover.send('GET', target);
        await failover.send('GET', target);
        await failover.send('GET', target);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);

        now = now.add(const Duration(seconds: 61));
        local.calls.clear();
        vpsPaths.clear();

        final response = await failover.send('GET', target);
        expect(response.statusCode, 200);
        expect(jsonDecode(utf8.decode(response.body))['source'], 'vps');
        expect(local.calls.map((c) => c.url.path).toList(), [
          '/health',
          '/api/v1/books/2/detail',
        ]);
        expect(vpsPaths, ['/api/v1/books/2/detail']);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        expect(failover.state.value.lastRecoveryProbeAt, now);
        expect(failover.state.value.halfOpenProbing, isFalse);
      },
    );

    test(
      'single-flight half-open guard triggers only one local probe for concurrent GETs',
      () async {
        final healthGate = Completer<BackendResponse>();
        var localHealthCalls = 0;
        var localBusinessCalls = 0;
        var vpsCalls = 0;

        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/health') {
            localHealthCalls++;
            return healthGate.future;
          }
          localBusinessCalls++;
          return _jsonResponse({'code': 0, 'source': 'local'});
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsCalls++;
            return http.Response(
              jsonEncode({'code': 0, 'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        // Trip to VPS via markLocalUnavailable and advance past cooldown.
        failover.markLocalUnavailable('startup failed');
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        now = now.add(const Duration(seconds: 65));

        final f1 = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/1/detail'),
        );
        final f2 = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/2/detail'),
        );
        final f3 = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/3/detail'),
        );

        // Concurrent GETs 2 & 3 finish immediately via VPS while f1 awaits /health.
        final r2 = await f2;
        final r3 = await f3;
        expect(jsonDecode(utf8.decode(r2.body))['source'], 'vps');
        expect(jsonDecode(utf8.decode(r3.body))['source'], 'vps');
        expect(vpsCalls, 2);
        expect(localHealthCalls, 1);
        expect(localBusinessCalls, 0);
        expect(failover.state.value.halfOpenProbing, isTrue);

        // Complete the single local /health probe -> f1 trials local & recovers.
        healthGate.complete(_jsonResponse({'ok': true}, statusCode: 200));
        final r1 = await f1;
        expect(jsonDecode(utf8.decode(r1.body))['source'], 'local');
        expect(localHealthCalls, 1);
        expect(localBusinessCalls, 1);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
        expect(failover.state.value.halfOpenProbing, isFalse);
      },
    );
  });

  group('Manual mode switching, routeEpoch & bypass rules', () {
    test(
      'manual mode switching bumps routeEpoch and switches activeRoute immediately',
      () async {
        final local = _FakeLocalTransport(
          (_, _, _, _, _) async => _jsonResponse({'source': 'local'}),
        );
        final failover = buildFailover(
          local: local,
          vpsHandler: (_) async => http.Response('{"source":"vps"}', 200),
        );

        final epoch0 = failover.routeEpoch;
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);

        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            mode: BackendRouteMode.vpsOnly,
          ),
        );
        expect(failover.routeEpoch, epoch0 + 1);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);

        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            mode: BackendRouteMode.localOnly,
          ),
        );
        expect(failover.routeEpoch, epoch0 + 2);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);

        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            mode: BackendRouteMode.auto,
          ),
        );
        expect(failover.routeEpoch, epoch0 + 3);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
      },
    );

    test(
      '/health and Fanqie account cookie routes stay strictly local even in vpsOnly mode',
      () async {
        final vpsPaths = <String>[];
        final local = _FakeLocalTransport(
          (_, url, _, _, _) async =>
              _jsonResponse({'source': 'local', 'path': url.path}),
        );
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsPaths.add(request.url.path);
            return http.Response(
              jsonEncode({'source': 'vps', 'path': request.url.path}),
              200,
            );
          },
        );

        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            mode: BackendRouteMode.vpsOnly,
          ),
        );

        for (final path in [
          '/health',
          '/api/v1/account/fanqie/library',
          '/api/v1/account/fanqie/history',
        ]) {
          final resp = await failover.send(
            path == '/health' ? 'GET' : 'POST',
            Uri.parse('http://127.0.0.1:18921$path'),
            body: path == '/health'
                ? null
                : Uint8List.fromList(utf8.encode('{"cookie":"secret"}')),
          );
          expect(jsonDecode(utf8.decode(resp.body))['source'], 'local');
        }
        expect(vpsPaths, isEmpty);

        // Regular business route still uses VPS in vpsOnly mode.
        final business = await failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/42/detail'),
        );
        expect(jsonDecode(utf8.decode(business.body))['source'], 'vps');
        expect(vpsPaths, ['/api/v1/books/42/detail']);
      },
    );

    test(
      'device-bound writes stay local in auto mode while read-only comment replies can fail over',
      () async {
        final vpsPaths = <String>[];
        final local = _FakeLocalTransport(
          (_, url, _, _, _) async =>
              _jsonResponse({'source': 'local', 'path': url.path}),
        );
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsPaths.add(request.url.path);
            return http.Response(
              jsonEncode({'source': 'vps', 'path': request.url.path}),
              200,
            );
          },
        );

        // Force auto mode onto activeRoute == vps.
        failover.markLocalUnavailable('local core offline');
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);

        for (final writePath in [
          '/api/v1/comments/config/set',
          '/api/v1/comments/1/digg',
          '/api/v1/comments/1/reply',
          '/api/v1/series/1/comments/add',
          '/api/v1/videos/1/danmaku/add',
        ]) {
          final resp = await failover.send(
            'POST',
            Uri.parse('http://127.0.0.1:18921$writePath'),
            body: Uint8List.fromList(utf8.encode('{}')),
          );
          expect(
            jsonDecode(utf8.decode(resp.body))['source'],
            'local',
            reason: '$writePath must stay local in auto mode',
          );
        }
        expect(vpsPaths, isEmpty);

        // Read-only POST /api/v1/comments/1/replies CAN fail over to VPS.
        final repliesResp = await failover.send(
          'POST',
          Uri.parse(
            'http://127.0.0.1:18921/api/v1/comments/1/replies?count=20',
          ),
        );
        expect(jsonDecode(utf8.decode(repliesResp.body))['source'], 'vps');
        expect(vpsPaths, ['/api/v1/comments/1/replies']);
      },
    );
  });

  group('Non-failure classification & offline guard', () {
    test(
      'caller cancellation and HTTP 4xx never increment failure counter',
      () async {
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/api/v1/cancel-me') {
            request?.cancel();
            throw BackendRequestAborted('cancelled');
          }
          return _jsonResponse({'error': 'not found'}, statusCode: 404);
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (_) async => fail('VPS must not be called'),
        );

        // Cancelled request before send.
        final preCancelled = BackendRequest()..cancel();
        await expectLater(
          failover.send(
            'GET',
            Uri.parse('http://127.0.0.1:18921/api/v1/books/1/detail'),
            request: preCancelled,
          ),
          throwsA(isA<BackendRequestAborted>()),
        );
        expect(failover.state.value.consecutiveLocalFailures, 0);

        // Cancelled request during local call.
        final inFlightCancel = BackendRequest();
        await expectLater(
          failover.send(
            'GET',
            Uri.parse('http://127.0.0.1:18921/api/v1/cancel-me'),
            request: inFlightCancel,
          ),
          throwsA(isA<BackendRequestAborted>()),
        );
        expect(failover.state.value.consecutiveLocalFailures, 0);

        // Multiple HTTP 4xx responses never increment failures or trip to VPS.
        for (var i = 0; i < 5; i++) {
          final resp = await failover.send(
            'GET',
            Uri.parse('http://127.0.0.1:18921/api/v1/missing/$i'),
          );
          expect(resp.statusCode, 404);
        }
        expect(failover.state.value.consecutiveLocalFailures, 0);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
      },
    );

    test(
      'offline guard does not stick in VPS cooldown when both local and VPS fail',
      () async {
        final local = _FakeLocalTransport(
          (_, _, _, _, _) async => throw const SocketException('local offline'),
        );
        final failover = buildFailover(
          local: local,
          vpsHandler: (_) async =>
              throw const SocketException('device offline'),
        );

        final target = Uri.parse(
          'http://127.0.0.1:18921/api/v1/search?q=offline',
        );
        for (var i = 0; i < 3; i++) {
          await expectLater(
            failover.send('GET', target),
            throwsA(isA<SocketException>()),
          );
        }

        // Must NOT remain stuck on VPS cooldown; clamped to threshold - 1 on local.
        expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
        expect(failover.state.value.consecutiveLocalFailures, 2);
        expect(failover.state.value.lastSwitchAt, isNull);
      },
    );
  });

  group('Per-response signed VPS resourceBase & ApiClient integration', () {
    test(
      'ApiClient.comicImages and ApiClient.content resolve /src/... against signed VPS resourceBase',
      () async {
        final seenVpsRequests = <http.Request>[];
        final local = _FakeLocalTransport(
          (_, _, _, _, _) async =>
              fail('local transport must not be called in vpsOnly mode'),
        );
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            seenVpsRequests.add(request);
            // Verify HMAC headers match the exact wire request sent to VPS.
            final ts = int.parse(
              request.headers[VpsHmacSigner.timestampHeader]!,
            );
            final nonce = request.headers[VpsHmacSigner.nonceHeader]!;
            final instance = request.headers[VpsHmacSigner.instanceHeader]!;
            expect(instance, matches(RegExp(r'^[0-9a-f]{32}$')));
            expect(instance, VpsFallbackPreferences.instance.instanceId);
            final expectedHeaders = VpsHmacSigner.signHeaders(
              method: request.method,
              rawPath: request.url.path,
              rawQuery: request.url.query,
              body: request.bodyBytes,
              secret: vpsSecret,
              instance: instance,
              timestampSec: ts,
              nonce: nonce,
            );
            expect(
              request.headers[VpsHmacSigner.signatureHeader],
              expectedHeaders[VpsHmacSigner.signatureHeader],
            );

            if (request.url.path.startsWith('/api/v1/manga/')) {
              return http.Response(
                jsonEncode({
                  'code': 0,
                  'data': {
                    'images': [
                      '/src/manga/100/01.webp',
                      '/src/manga/100/02.jpg',
                    ],
                  },
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'code': 0,
                'data': {
                  'video_url': '/src/video/ep1.mp4',
                  'main_url': '/src/video/ep1_main.mp4',
                  'variants': [
                    {'label': '1080p', 'url': '/src/video/ep1_1080.mp4'},
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            mode: BackendRouteMode.vpsOnly,
          ),
        );

        final instanceId = VpsFallbackPreferences.instance.instanceId;
        final expectedBase = VpsHmacSigner.signedResourceBase(
          vpsUrl,
          vpsSecret,
          instance: instanceId,
          now: now,
        );
        expect(expectedBase.endsWith('/'), isTrue);
        expect(expectedBase, startsWith('$vpsUrl/_signed/'));
        expect(expectedBase, contains('/$instanceId/'));

        final api = ApiClient(transport: failover);

        // 1. ApiClient.comicImages resolves /src/... against VPS signed resourceBase.
        final images = await api.comicImages('ep100', bookId: 'b100');
        expect(images, hasLength(2));
        expect(images[0].url, '${expectedBase}src/manga/100/01.webp');
        expect(images[1].url, '${expectedBase}src/manga/100/02.jpg');
        expect(images[0].url, isNot(contains('127.0.0.1')));

        // 2. ApiClient.content strips _playback_purpose before VPS & resolves /src/...
        final content = await api.content(
          'vid42',
          tab: '短剧',
          purpose: PlaybackPurpose.foreground,
        );
        final data = content['data'] as Map<String, dynamic>;
        expect(data['video_url'], '${expectedBase}src/video/ep1.mp4');
        expect(data['main_url'], '${expectedBase}src/video/ep1_main.mp4');
        final variants = data['variants'] as List<dynamic>;
        expect(
          (variants.first as Map<String, dynamic>)['url'],
          '${expectedBase}src/video/ep1_1080.mp4',
        );
        expect(data['video_url'], isNot(contains('127.0.0.1')));

        // Verify `_playback_purpose` never leaked onto the VPS wire URL.
        final videoReq = seenVpsRequests.last;
        expect(videoReq.url.path, '/api/v1/videos/vid42');
        expect(videoReq.url.query, isNot(contains('_playback_purpose')));
      },
    );
  });

  group('Transition epoch & failover regression guards', () {
    test(
      'stale local success after local->vps trip does not clobber VPS route',
      () async {
        await VpsFallbackPreferences.instance.save(
          VpsFallbackPreferences.instance.config.value.copyWith(
            failureThreshold: 2,
          ),
        );
        final slowGate = Completer<void>();
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/api/v1/slow') {
            await slowGate.future;
            return _jsonResponse({'source': 'local'});
          }
          return _jsonResponse({'error': 'down'}, statusCode: 503);
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async => http.Response(
            jsonEncode({'source': 'vps'}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        );

        final slow = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/slow'),
        );
        await Future<void>.delayed(Duration.zero);
        final target = Uri.parse(
          'http://127.0.0.1:18921/api/v1/books/1/detail',
        );
        await failover.send('GET', target);
        final tripped = await failover.send('GET', target);
        expect(jsonDecode(utf8.decode(tripped.body))['source'], 'vps');
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        expect(failover.state.value.consecutiveLocalFailures, 2);
        expect(failover.state.value.localAvailable, isFalse);

        slowGate.complete();
        final slowResponse = await slow;
        expect(slowResponse.statusCode, 200);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
        expect(failover.state.value.consecutiveLocalFailures, 2);
        expect(failover.state.value.localAvailable, isFalse);
      },
    );

    test(
      'parked local error after route flips to VPS retries on VPS seamlessly',
      () async {
        final gate = Completer<void>();
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          await gate.future;
          throw const SocketException('stale startup failure');
        });
        var vpsCalls = 0;
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsCalls++;
            return http.Response(
              jsonEncode({'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        final pending = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/2/detail'),
        );
        await Future<void>.delayed(Duration.zero);
        failover.markLocalUnavailable('startup failed');
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);

        gate.complete();
        final response = await pending;
        expect(response.statusCode, 200);
        expect(jsonDecode(utf8.decode(response.body))['source'], 'vps');
        expect(vpsCalls, 1);
        expect(failover.state.value.activeRoute, ActiveBackendRoute.vps);
      },
    );

    for (final status in [401, 403, 503]) {
      test(
        'VPS $status on tripping retry keeps local route and clamps failures',
        () async {
          final local = _FakeLocalTransport(
            (_, _, _, _, _) async =>
                _jsonResponse({'error': 'local down'}, statusCode: 503),
          );
          var vpsCalls = 0;
          final failover = buildFailover(
            local: local,
            vpsHandler: (_) async {
              vpsCalls++;
              return http.Response(
                jsonEncode({'error': 'vps error'}),
                status,
                headers: {'content-type': 'application/json'},
              );
            },
          );

          final target = Uri.parse(
            'http://127.0.0.1:18921/api/v1/books/3/detail',
          );
          await failover.send('GET', target);
          await failover.send('GET', target);
          final tripping = await failover.send('GET', target);

          expect(tripping.statusCode, 503);
          expect(vpsCalls, 1);
          expect(failover.state.value.activeRoute, ActiveBackendRoute.local);
          expect(failover.state.value.consecutiveLocalFailures, 2);
          expect(failover.state.value.lastSwitchAt, isNull);
          expect(failover.state.value.halfOpenProbing, isFalse);
        },
      );
    }

    test(
      'non-tripping local request keeps full timeout; tripping request splits it',
      () async {
        final timeouts = <Duration?>[];
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          timeouts.add(timeout);
          return _jsonResponse({'error': 'down'}, statusCode: 503);
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (_) async => http.Response(
            jsonEncode({'source': 'vps'}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        );

        const full = Duration(seconds: 8);
        final target = Uri.parse(
          'http://127.0.0.1:18921/api/v1/books/4/detail',
        );
        await failover.send('GET', target, timeout: full);
        await failover.send('GET', target, timeout: full);
        final tripped = await failover.send('GET', target, timeout: full);

        expect(tripped.statusCode, 200);
        expect(timeouts[0], full);
        expect(timeouts[1], full);
        expect(timeouts[2], isNotNull);
        expect(timeouts[2]!, lessThan(full));
        expect(timeouts[2]!, greaterThan(Duration.zero));
      },
    );

    test(
      'half-open probe slot is released before fallback VPS await',
      () async {
        final firstVpsEntered = Completer<void>();
        final firstVpsGate = Completer<void>();
        var healthCalls = 0;
        var vpsCalls = 0;
        final local = _FakeLocalTransport((
          method,
          url,
          body,
          timeout,
          request,
        ) async {
          if (url.path == '/health') {
            healthCalls++;
            return _jsonResponse({'ok': false}, statusCode: 503);
          }
          throw const SocketException('local down');
        });
        final failover = buildFailover(
          local: local,
          vpsHandler: (request) async {
            vpsCalls++;
            if (vpsCalls == 1) {
              firstVpsEntered.complete();
              await firstVpsGate.future;
            }
            return http.Response(
              jsonEncode({'source': 'vps'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        );

        failover.markLocalUnavailable('startup failed');
        now = now.add(const Duration(seconds: 61));
        final first = failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/5/detail'),
        );
        await firstVpsEntered.future;
        expect(healthCalls, 1);

        now = now.add(const Duration(seconds: 61));
        final second = await failover.send(
          'GET',
          Uri.parse('http://127.0.0.1:18921/api/v1/books/6/detail'),
        );
        expect(jsonDecode(utf8.decode(second.body))['source'], 'vps');
        expect(healthCalls, 2);
        expect(vpsCalls, 2);

        firstVpsGate.complete();
        final firstResponse = await first;
        expect(jsonDecode(utf8.decode(firstResponse.body))['source'], 'vps');
      },
    );

    test(
      'probeHealth custom override never sends built-in secret to custom host',
      () async {
        final prefs = VpsFallbackPreferences.instance;
        await prefs.save(
          const VpsFallbackConfig(
            mode: BackendRouteMode.auto,
            serverUrl: VpsFallbackConfig.defaultServerUrl,
          ),
          customSecret: '   ',
        );
        final seen = <http.BaseRequest>[];
        final client = _RecordingClient((request) async {
          seen.add(request);
          return http.StreamedResponse(
            Stream.value(utf8.encode('{}')),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final transport = VpsBackendTransport(
          preferences: prefs,
          client: client,
          clock: () => now,
        );
        addTearDown(transport.close);

        final result = await transport.probeHealth(
          serverUrlOverride: 'https://custom.example.com',
        );

        expect(result.healthzOk, isTrue);
        expect(result.healthOk, isFalse);
        expect(result.error, 'missing_secret');
        expect(seen.map((r) => r.url.host).toSet(), {'custom.example.com'});
        expect(seen.where((r) => r.url.path == '/health'), isEmpty);
      },
    );

    test(
      'VpsBackendTransport disables redirects and normalizes leading slash',
      () async {
        final seen = <http.BaseRequest>[];
        final client = _RecordingClient((request) async {
          seen.add(request);
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"devices":1}')),
            200,
            headers: {'content-type': 'application/json'},
          );
        });
        final transport = VpsBackendTransport(
          preferences: VpsFallbackPreferences.instance,
          client: client,
          clock: () => now,
        );
        addTearDown(transport.close);

        final response = await transport.send(
          'GET',
          Uri.parse('api/v1/books?q=1'),
        );
        expect(response.statusCode, 200);
        final sent = seen.single;
        expect(sent.followRedirects, isFalse);
        expect(sent.url.toString(), '$vpsUrl/api/v1/books?q=1');
        expect(sent.url.path, '/api/v1/books');
        expect(sent.headers[VpsHmacSigner.signatureHeader], isNotEmpty);

        seen.clear();
        await transport.send('GET', Uri.parse(''));
        expect(seen.single.url.toString(), '$vpsUrl/');
        expect(seen.single.followRedirects, isFalse);

        final probe = await transport.probeHealth();
        expect(probe.healthzOk, isTrue);
        expect(seen.every((r) => r.followRedirects == false), isTrue);
        // Every VPS request (business, /healthz, signed /health) carries
        // the persistent per-install instance ID.
        final instanceId = VpsFallbackPreferences.instance.instanceId;
        expect(instanceId, matches(RegExp(r'^[0-9a-f]{32}$')));
        expect(
          seen.every(
            (r) => r.headers[VpsHmacSigner.instanceHeader] == instanceId,
          ),
          isTrue,
        );
        final healthReq = seen.lastWhere((r) => r.url.path == '/health');
        final expectedHealth = VpsHmacSigner.signHeaders(
          method: 'GET',
          rawPath: '/health',
          rawQuery: '',
          body: Uint8List(0),
          secret: vpsSecret,
          instance: instanceId,
          timestampSec: int.parse(
            healthReq.headers[VpsHmacSigner.timestampHeader]!,
          ),
          nonce: healthReq.headers[VpsHmacSigner.nonceHeader]!,
        );
        expect(
          healthReq.headers[VpsHmacSigner.signatureHeader],
          expectedHealth[VpsHmacSigner.signatureHeader],
        );
      },
    );
  });
}
