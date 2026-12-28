import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/backend_transport.dart';

class _SearchTransport extends BackendTransport {
  @override
  String get baseUrl => 'http://localhost';

  final requests = <(Uri, Duration, BackendRequest?)>[];
  late Exception failure;
  bool recover = false;
  bool cancelled = false;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    requests.add((url, timeout!, request));
    if (cancelled) request!.cancel();
    if (requests.length != 2 || !recover) throw failure;
    return BackendResponse(
      200,
      utf8.encode('{"code":0,"data":{}}'),
      'application/json',
    );
  }
}

void main() {
  const portable = bool.fromEnvironment('FQAPP_WINDOWS_PORTABLE');
  late _SearchTransport transport;
  late ApiClient api;
  setUp(() {
    transport = _SearchTransport()
      ..failure = BackendRequestAborted('deadline', timedOut: true);
    api = ApiClient(transport: transport);
  });

  test(
    'first portable keyword timeout has one additional bounded attempt',
    () async {
      final request = BackendRequest();
      transport.recover = true;
      final result = api.withCancellation(
        request,
        () => api.searchTabs('example', tabType: 3),
      );
      if (portable) {
        await result;
        expect(transport.requests, hasLength(2));
        expect(transport.requests[1].$1, transport.requests.first.$1);
        expect(
          transport.requests[1].$2,
          lessThanOrEqualTo(const Duration(seconds: 12)),
        );
        expect(transport.requests[1].$3, same(request));
      } else {
        await expectLater(result, throwsA(isA<BackendRequestAborted>()));
        expect(transport.requests, hasLength(1));
      }
      transport.recover = false;
      await expectLater(
        api.searchTabs('other'),
        throwsA(isA<BackendRequestAborted>()),
      );
      expect(transport.requests, hasLength(portable ? 3 : 2));
    },
  );
  test('a second timeout propagates', () async {
    transport.failure = TimeoutException('timeout');
    await expectLater(api.searchTabs('test'), throwsA(isA<TimeoutException>()));
    expect(transport.requests, hasLength(portable ? 2 : 1));
  });
  test('no extra request for pagination', () async {
    await expectLater(
      api.searchTabs('test', offset: 10),
      throwsA(isA<BackendRequestAborted>()),
    );
    expect(transport.requests, hasLength(1));
  });
  test('do not repeat a fatal error even if marked timed out', () async {
    transport.failure = BackendRequestAborted(
      'stop',
      fatal: true,
      timedOut: true,
    );
    await expectLater(
      api.searchTabs('test'),
      throwsA(isA<BackendRequestAborted>()),
    );
    expect(transport.requests, hasLength(1));
  });
  test('cancelling a timed out search suppresses its retry', () async {
    transport.cancelled = true;
    await expectLater(
      api.withCancellation(BackendRequest(), () => api.searchTabs('test')),
      throwsA(isA<BackendRequestAborted>()),
    );
    expect(transport.requests, hasLength(1));
  });
  test('non-timeout errors are not retried', () async {
    transport.failure = const FormatException('malformed');
    await expectLater(api.searchTabs('test'), throwsA(isA<FormatException>()));
    expect(transport.requests, hasLength(1));
  });
}
