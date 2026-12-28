import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fqapp/services/webdav_client.dart';

const config = WebDavConfig(
  directory: 'https://dav.example.org/dav/books/',
  username: 'reader',
  password: 'private-password',
  enabled: true,
);

void main() {
  WebDavClient client(Future<http.Response> Function(http.Request) handle) {
    final dav = WebDavClient(config, client: MockClient(handle));
    addTearDown(dav.close);
    return dav;
  }

  Matcher failure(String reason) => throwsA(
    isA<WebDavException>().having(
      (e) => e.message,
      'message',
      allOf(contains(reason), isNot(contains(config.password))),
    ),
  );

  for (final compatible in [false, true]) {
    test(
      'weak ETag on readback, compatible=$compatible, always cleans up',
      () async {
        final calls = <http.Request>[];
        Uint8List? data;
        final dav = client((request) async {
          calls.add(request);
          expect(request.followRedirects, isFalse);
          expect(
            request.url.path,
            matches(r'^/dav/books/fqapp-probe-[0-9a-f]{32}\.json$'),
          );
          switch (request.method) {
            case 'PUT':
              expect(
                request.headers['if-none-match'],
                compatible ? isNull : '*',
              );
              expect(request.body, isNot(contains(config.password)));
              data = request.bodyBytes;
              return http.Response('', 201);
            case 'DELETE':
              data = null;
              return http.Response('', 204);
            default:
              return data == null
                  ? http.Response('', 404)
                  : http.Response.bytes(
                      data!,
                      200,
                      headers: {'etag': 'W/"weak"'},
                    );
          }
        });
        final result = dav.verifyAccess(compatible: compatible);
        if (compatible) {
          await result;
        } else {
          await expectLater(result, failure('兼容模式'));
        }
        expect(calls.map((r) => r.method), [
          'GET',
          'PUT',
          'GET',
          'DELETE',
          'GET',
        ]);
        expect(calls.map((r) => r.url).toSet(), hasLength(1));
        expect(data, isNull);
      },
    );
  }

  for (final status in [200, 401, 403, 302]) {
    test('preflight $status never writes or deletes', () async {
      final calls = <String>[];
      final dav = client((request) async {
        calls.add(request.method);
        return http.Response('', status);
      });
      await expectLater(
        dav.verifyAccess(compatible: true),
        failure(switch (status) {
          200 => '已存在',
          401 => '认证失败',
          403 => '读取权限',
          _ => '重定向',
        }),
      );
      expect(calls, ['GET']);
    });
  }

  for (final mode in [
    'denied',
    'retained',
    'unreadable',
    'mismatch',
    'changed',
  ]) {
    test('failed access check $mode does not enable sync', () async {
      Uint8List? data;
      var deletes = 0;
      final dav = client((request) async {
        if (request.method == 'PUT') {
          data = request.bodyBytes;
          return http.Response('', 201, headers: {'etag': '"created"'});
        }
        if (request.method == 'DELETE') {
          deletes++;
          expect(request.headers['if-match'], '"created"');
          if (mode == 'denied') return http.Response('', 403);
          if (mode == 'changed') return http.Response('', 412);
          if (mode != 'retained') data = null;
          return http.Response('', 204);
        }
        if (data == null) return http.Response('', 404);
        if (mode == 'unreadable') return http.Response('', 403);
        if (mode == 'mismatch') return http.Response('bad', 200);
        return http.Response.bytes(data!, 200, headers: {'etag': '"created"'});
      });
      await expectLater(
        dav.verifyAccess(compatible: false),
        failure(switch (mode) {
          'denied' => '删除权限',
          'retained' => '仍保留',
          'unreadable' => '回读测试文件',
          'changed' => 'HTTP 412',
          _ => '不一致',
        }),
      );
      expect(deletes, 1);
    });
  }

  for (final lostReply in [false, true]) {
    test(
      'compat lost PUT reply=$lostReply never removes unrelated data',
      () async {
        Uint8List? stored;
        int deletes = 0;
        final dav = client((request) async {
          if (request.method == 'PUT') {
            stored = request.bodyBytes;
            if (lostReply) throw http.ClientException('connection lost');
            return http.Response('', 201);
          }
          if (request.method == 'DELETE') {
            deletes++;
            stored = null;
            return http.Response('', 204);
          }
          if (stored == null) return http.Response('', 404);
          return lostReply
              ? http.Response.bytes(stored!, 200)
              : http.Response('changed', 200);
        });
        await expectLater(
          dav.verifyAccess(compatible: true),
          failure(lostReply ? '无法连接' : '不一致'),
        );
        expect(deletes, lostReply ? 1 : 0);
      },
    );
  }

  test('readback strong ETag guards deletion if PUT had no ETag', () async {
    Uint8List? data;
    String? condition;
    final dav = client((req) async {
      if (req.method == 'PUT') {
        data = req.bodyBytes;
        return http.Response('', 201);
      }
      if (req.method == 'DELETE') {
        condition = req.headers['if-match'];
        return http.Response('', 412);
      }
      return data == null
          ? http.Response('', 404)
          : http.Response.bytes(data!, 200, headers: {'etag': '"read"'});
    });
    await expectLater(dav.verifyAccess(compatible: false), failure('412'));
    expect(condition, '"read"');
  });

  for (final problem in [
    'timeout',
    'forbidden',
    '504-stored',
    '504-replaced',
    '504-forbidden',
  ]) {
    test('uncertain probe ownership $problem', () async {
      Uint8List? data;
      var deletes = 0;
      final dav = client((req) async {
        if (req.method == 'PUT') {
          data = req.bodyBytes;
          return http.Response('', problem.startsWith('504') ? 504 : 201);
        }
        if (req.method == 'DELETE') {
          deletes++;
          data = null;
          return http.Response('', 204);
        }
        if (data == null) return http.Response('', 404);
        if (problem.endsWith('forbidden')) return http.Response('', 403);
        if (problem == 'timeout') throw TimeoutException('test');
        if (problem == '504-replaced') return http.Response('other', 200);
        return http.Response.bytes(data!, 200);
      });
      await expectLater(
        dav.verifyAccess(compatible: true),
        failure(problem == '504-stored' ? '504' : 'fqapp-probe-'),
      );
      expect(deletes, problem == '504-stored' ? 1 : 0);
    });
  }

  for (final status in [200, 401]) {
    test('failed DELETE retains first verification failure $status', () async {
      Uint8List? data;
      final dav = client((req) async {
        if (req.method == 'PUT') {
          data = req.bodyBytes;
          return http.Response('', 201, headers: {'etag': '"created"'});
        }
        if (req.method == 'DELETE') return http.Response('', 403);
        return data == null
            ? http.Response('', 404)
            : http.Response.bytes(data!, status);
      });
      await expectLater(
        dav.verifyAccess(compatible: false),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.message,
            'combined',
            allOf(
              contains(status == 200 ? '兼容模式' : '401'),
              contains('403'),
              contains('fqapp-probe-'),
            ),
          ),
        ),
      );
    });
  }

  for (final status in [401, 403, 409]) {
    test(
      'standard sync distinguishes write $status from MKCOL denial',
      () async {
        final dav = client(
          (request) async =>
              http.Response('', request.method == 'MKCOL' ? 403 : status),
        );
        await expectLater(
          dav.write(Uint8List(1), null),
          failure(switch (status) {
            401 => '认证失败',
            403 => '目录不可写',
            _ => '创建目录的权限',
          }),
        );
      },
    );
  }
}
