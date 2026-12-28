import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';

const _device = '1234567890123456';

Map<String, dynamic> _response(String resource, dynamic data) => {
  'device_id': _device,
  'upstream_status': 200,
  'payload': {'code': 0, 'data': data},
};

List<Map<String, dynamic>> _books(int start, int count) => [
  for (var index = start; index < start + count; index++)
    {'book_id': '$index', 'book_type': 0},
];

typedef _Loader =
    Future<Map<String, dynamic>> Function({
      required String cookie,
      required String resource,
      String? deviceId,
      int offset,
      int bookType,
      List<String> bookIds,
      String? folderId,
      int? count,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final storedParts = <Map<String, dynamic>>[];
  var partIndex = 0;
  var activePartWrites = 0;
  var peakPartWrites = 0;
  var partWriteDelay = Duration.zero;

  setUp(() {
    storedParts.clear();
    partIndex = 0;
    activePartWrites = 0;
    peakPartWrites = 0;
    partWriteDelay = Duration.zero;
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/fanqie_account'),
      (call) async => call.method == 'login' ? 'sessionid=test-cookie' : null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/library_backup'),
      (call) async {
        if (call.method != 'storeFanqieCapturePart') return null;
        activePartWrites++;
        if (activePartWrites > peakPartWrites) {
          peakPartWrites = activePartWrites;
        }
        try {
          if (partWriteDelay > Duration.zero) {
            await Future<void>.delayed(partWriteDelay);
          }
          final bytes = (call.arguments as Map)['bytes'] as Uint8List;
          storedParts.add(
            Map<String, dynamic>.from(
              jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
            ),
          );
          return 'part-${partIndex++}-a1b2.json';
        } finally {
          activePartWrites--;
        }
      },
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/fanqie_account'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/library_backup'),
      null,
    );
  });

  FanqieLibraryCaptureService service({
    required _Loader loader,
    int responseLimit = 2000,
    int shelfSnapshotLimit = 20000,
  }) => FanqieLibraryCaptureService(
    resourceLoader: loader,
    metadataLoader: (bookId) async => {
      'code': 0,
      'data': {'book_id': bookId},
    },
    responseLimit: responseLimit,
    shelfSnapshotLimit: shelfSnapshotLimit,
  );

  test(
    'count bound fetches all 5004 shelf books and verifies coverage',
    () async {
      final requestedCounts = <int?>[];
      final capture = await service(
        responseLimit: 140,
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                requestedCounts.add(count);
                return _response(resource, {
                  'book_shelf_info_all': _books(1, 5004),
                  'is_all': true,
                  'limit': 2000,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {
                  'book_shelf_info': _books(1, 1000),
                });
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              return _response(resource, []);
            },
      ).collect(BackendRequest(), (_) {});

      expect(requestedCounts, [20000]);
      expect(capture, isNotNull);
      final coverage = capture!.shelfCoverage!;
      expect(coverage.expected, 5004);
      expect(coverage.received, 5004);
      expect(coverage.verified, isTrue);
      expect(coverage.message, contains('书架对账一致'));
      expect(
        capture.sources.where((s) => s['resource'] == 'shelf_list'),
        hasLength(1),
      );
      expect(capture.stopReason, contains('书籍详情补取达到 140 个响应上限'));
      expect(capture.incomplete, 1);
      final saved = [
        for (final part in storedParts)
          ...(part['sources'] as List).cast<Map<String, dynamic>>(),
      ];
      expect(
        saved.where(
          (s) => s['resource'] == 'shelf_list' && s['status'] == 'received',
        ),
        hasLength(1),
      );
    },
  );

  test(
    'parallel batch responses serialize part writes without losing data',
    () async {
      const bookCount = 101;
      const chunkLength = 2200 * 1024;
      final largeValue = String.fromCharCodes(
        List<int>.filled(chunkLength, 120),
      );
      partWriteDelay = const Duration(milliseconds: 10);
      final capture = await service(
        responseLimit: 18,
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                return _response(resource, {
                  'book_shelf_info_all': _books(1, bookCount),
                  'is_all': true,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {
                  'book_shelf_info': _books(1, bookCount),
                });
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              if (resource == 'progress_batch') {
                return _response(resource, {
                  'records': [
                    for (final id in bookIds)
                      {'book_id': id, 'book_type': bookType},
                  ],
                  'extra': largeValue,
                });
              }
              return _response(resource, []);
            },
      ).collect(BackendRequest(), (_) {});

      expect(peakPartWrites, 1);
      final batchSources = [
        for (final part in storedParts)
          for (final source
              in (part['sources'] as List).cast<Map<String, dynamic>>())
            if (source['resource'] == 'progress_batch') source,
      ];
      expect(batchSources, hasLength(3));
      expect(
        batchSources
            .map((source) => source['bookIds'])
            .expand((ids) => ids as List)
            .toSet(),
        {
          '1',
          ...List<String>.generate(bookCount - 1, (index) => '${index + 2}'),
        },
      );
      final batchSummaries = capture!.sources
          .where((source) => source['resource'] == 'progress_batch')
          .toList();
      expect(batchSummaries, hasLength(3));
      final sourcesByPart = {
        for (var index = 0; index < capture.parts.length; index++)
          capture.parts[index]: (storedParts[index]['sources'] as List)
              .cast<Map<String, dynamic>>(),
      };
      for (final summary in batchSummaries) {
        final partSources = sourcesByPart[summary['part']];
        expect(partSources, isNotNull);
        expect(
          partSources!.any(
            (source) =>
                source['resource'] == summary['resource'] &&
                source['receivedAt'] == summary['receivedAt'] &&
                jsonEncode(source['bookIds']) == jsonEncode(summary['bookIds']),
          ),
          isTrue,
        );
      }
    },
  );

  test('parallel batches reserve response capacity before dispatch', () async {
    const bookCount = 101;
    var progressBatchRequests = 0;
    final capture = await service(
      responseLimit: 15,
      loader:
          ({
            required cookie,
            required resource,
            deviceId,
            offset = 0,
            bookType = 0,
            bookIds = const [],
            folderId,
            count,
          }) async {
            if (resource == 'shelf_list') {
              return _response(resource, {
                'book_shelf_info_all': _books(1, bookCount),
                'is_all': true,
              });
            }
            if (resource == 'shelf_info') {
              return _response(resource, {
                'book_shelf_info': _books(1, bookCount),
              });
            }
            if (resource == 'history') {
              return _response(resource, {'data_list': [], 'has_more': false});
            }
            if (resource == 'folder_list') {
              return _response(resource, {'folders': [], 'has_more': false});
            }
            if (resource == 'progress_batch') progressBatchRequests++;
            return _response(resource, []);
          },
    ).collect(BackendRequest(), (_) {});

    expect(progressBatchRequests, 1);
    expect(
      capture!.sources.where((source) => source['status'] == 'received').length,
      15,
    );
    expect(capture.shelfCoverage!.verified, isTrue);
    expect(capture.shelfCoverage!.received, bookCount);
    expect(capture.stopReason, contains('达到 15 个响应上限'));
    expect(capture.incomplete, 1);
  });

  test(
    'parallel progress messages report completed requests in throttled steps',
    () async {
      const bookCount = 101;
      final jobs = [
        for (var i = 0; i < 3; i++) Completer<Map<String, dynamic>>(),
      ];
      var progressBatchRequests = 0;
      final allBatchesStarted = Completer<void>();
      final firstBatchCompleted = Completer<void>();
      final messages = <String>[];
      final future =
          service(
            responseLimit: 17,
            loader:
                ({
                  required cookie,
                  required resource,
                  deviceId,
                  offset = 0,
                  bookType = 0,
                  bookIds = const [],
                  folderId,
                  count,
                }) async {
                  if (resource == 'shelf_list') {
                    return _response(resource, {
                      'book_shelf_info_all': _books(1, bookCount),
                      'is_all': true,
                    });
                  }
                  if (resource == 'shelf_info') {
                    return _response(resource, {
                      'book_shelf_info': _books(1, bookCount),
                    });
                  }
                  if (resource == 'history') {
                    return _response(resource, {
                      'data_list': [],
                      'has_more': false,
                    });
                  }
                  if (resource == 'folder_list') {
                    return _response(resource, {
                      'folders': [],
                      'has_more': false,
                    });
                  }
                  if (resource == 'progress_batch') {
                    final index = progressBatchRequests++;
                    if (progressBatchRequests == jobs.length) {
                      allBatchesStarted.complete();
                    }
                    return jobs[index].future;
                  }
                  return _response(resource, []);
                },
          ).collect(BackendRequest(), (message) {
            messages.add(message);
            if (message.contains('已处理 50/101 本') &&
                !firstBatchCompleted.isCompleted) {
              firstBatchCompleted.complete();
            }
          });

      await allBatchesStarted.future;
      expect(messages, contains('正在同步阅读进度（0/101 本）'));
      jobs[0].complete(_response('progress_batch', []));
      await firstBatchCompleted.future;
      expect(
        messages.where((message) => message.contains('已处理')),
        hasLength(1),
      );
      jobs[1].complete(_response('progress_batch', []));
      jobs[2].complete(_response('progress_batch', []));
      await future;
      expect(messages.where((message) => message.contains('已处理')), [
        '正在同步阅读进度（已处理 50/101 本）',
        '正在同步阅读进度（已处理 101/101 本）',
      ]);
    },
  );

  test(
    'capture cancellation stops scheduling pending progress batches',
    () async {
      const bookCount = 151;
      final request = BackendRequest();
      var progressBatchRequests = 0;
      final fourBatchesStarted = Completer<void>();
      final future = service(
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                return _response(resource, {
                  'book_shelf_info_all': _books(1, bookCount),
                  'is_all': true,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {
                  'book_shelf_info': _books(1, bookCount),
                });
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              if (resource == 'progress_batch') {
                progressBatchRequests++;
                if (progressBatchRequests == 4) fourBatchesStarted.complete();
                return request.whenCancelled.then<Map<String, dynamic>>(
                  (_) => throw BackendRequestAborted('已取消'),
                );
              }
              return _response(resource, []);
            },
      ).collect(request, (_) {});

      await fourBatchesStarted.future;
      request.cancel();
      final capture = await future;
      expect(capture, isNotNull);
      final result = capture!;
      expect(progressBatchRequests, 4);
      expect(result.stopReason, contains('用户取消'));
      expect(result.shelfCoverage!.verified, isTrue);
    },
  );

  test(
    'cancellation discards a progress response that arrives after stop',
    () async {
      const bookCount = 50;
      final request = BackendRequest();
      final progressStarted = Completer<void>();
      final releaseProgress = Completer<void>();
      final future = service(
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                return _response(resource, {
                  'book_shelf_info_all': _books(1, bookCount),
                  'is_all': true,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {
                  'book_shelf_info': _books(1, bookCount),
                });
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              if (resource == 'progress_batch') {
                progressStarted.complete();
                await releaseProgress.future;
                return _response(resource, []);
              }
              return _response(resource, []);
            },
      ).collect(request, (_) {});

      await progressStarted.future;
      request.cancel();
      releaseProgress.complete();
      final capture = await future;
      expect(capture, isNotNull);
      expect(capture!.stopReason, contains('用户取消'));
      expect(
        capture.sources.where(
          (source) => source['resource'] == 'progress_batch',
        ),
        isEmpty,
      );
    },
  );

  test(
    'old core rejection of count falls back to an unverified snapshot',
    () async {
      var countAttempts = 0;
      final capture = await service(
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                if (count != null) {
                  countAttempts++;
                  throw const ApiException('书架采集参数无效', statusCode: 400);
                }
                return _response(resource, {
                  'book_shelf_info_all': _books(1, 1000),
                  'is_all': true,
                  'limit': 2000,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {
                  'book_shelf_info': _books(1, 1000),
                });
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              return _response(resource, []);
            },
      ).collect(BackendRequest(), (_) {});

      expect(countAttempts, 1);
      final coverage = capture!.shelfCoverage!;
      expect(coverage.expected, isNull);
      expect(coverage.received, 1000);
      expect(coverage.verified, isFalse);
      expect(coverage.incomplete, isFalse);
      expect(coverage.unverified, isTrue);
      expect(coverage.message, contains('上游未提供总数'));
      expect(capture.stopReason, isEmpty);
    },
  );

  test('is_all false without a next cursor is reported incomplete', () async {
    var shelfRequests = 0;
    final capture = await service(
      loader:
          ({
            required cookie,
            required resource,
            deviceId,
            offset = 0,
            bookType = 0,
            bookIds = const [],
            folderId,
            count,
          }) async {
            if (resource == 'shelf_list') {
              shelfRequests++;
              return _response(resource, {
                'book_shelf_info_all': _books(1, 1000),
                'is_all': false,
              });
            }
            if (resource == 'shelf_info') {
              return _response(resource, {'book_shelf_info': []});
            }
            if (resource == 'history') {
              return _response(resource, {'data_list': [], 'has_more': false});
            }
            if (resource == 'folder_list') {
              return _response(resource, {'folders': [], 'has_more': false});
            }
            return _response(resource, []);
          },
    ).collect(BackendRequest(), (_) {});

    expect(shelfRequests, 1);
    final coverage = capture!.shelfCoverage!;
    expect(coverage.incomplete, isTrue);
    expect(coverage.message, contains('书架未导入'));
    expect(
      capture.sources.any(
        (s) => s['resource'] == 'shelf_list' && s['status'] == 'incomplete',
      ),
      isTrue,
    );
  });

  test(
    'count saturation is reported incomplete instead of trusting the page',
    () async {
      final capture = await service(
        shelfSnapshotLimit: 3,
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                return _response(resource, {
                  'book_shelf_info_all': _books(1, 3),
                  'is_all': true,
                });
              }
              if (resource == 'shelf_info') {
                return _response(resource, {'book_shelf_info': _books(1, 3)});
              }
              if (resource == 'history') {
                return _response(resource, {
                  'data_list': [],
                  'has_more': false,
                });
              }
              if (resource == 'folder_list') {
                return _response(resource, {'folders': [], 'has_more': false});
              }
              return _response(resource, []);
            },
      ).collect(BackendRequest(), (_) {});

      final coverage = capture!.shelfCoverage!;
      expect(coverage.incomplete, isTrue);
      expect(coverage.message, contains('书架未导入'));
      expect(
        capture.sources.any(
          (s) =>
              s['resource'] == 'shelf_list' &&
              s['status'] == 'incomplete' &&
              '${s['note']}'.contains('请求上限'),
        ),
        isTrue,
      );
    },
  );

  test(
    'response cap is recorded as incomplete for the interrupted shelf page',
    () async {
      final capture = await service(
        responseLimit: 3,
        loader:
            ({
              required cookie,
              required resource,
              deviceId,
              offset = 0,
              bookType = 0,
              bookIds = const [],
              folderId,
              count,
            }) async {
              if (resource == 'shelf_list') {
                return _response(resource, {
                  'book_shelf_info_all': _books(offset + 1, 1000),
                  'has_more': true,
                  'next_offset': offset + 1000,
                });
              }
              return _response(resource, [
                for (final id in bookIds)
                  {'book_id': id, 'book_type': bookType},
              ]);
            },
      ).collect(BackendRequest(), (_) {});

      expect(capture!.stopReason, contains('达到 3 个响应上限'));
      expect(capture.shelfCoverage!.incomplete, isTrue);
      expect(
        capture.sources.any(
          (s) => s['resource'] == 'shelf_list' && s['status'] == 'incomplete',
        ),
        isTrue,
      );
    },
  );
}
