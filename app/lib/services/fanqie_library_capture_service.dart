import 'platform_channel.dart';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/fanqie_library_capture.dart';
import '../models/fanqie_library_import.dart';
import 'api_client.dart';
import 'backend_transport.dart';

typedef FanqieLibraryResourceLoader =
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

typedef FanqieBookMetadataLoader =
    Future<Map<String, dynamic>> Function(String bookId);

Future<Map<String, dynamic>> _loadLibraryResource({
  required String cookie,
  required String resource,
  String? deviceId,
  int offset = 0,
  int bookType = 0,
  List<String> bookIds = const [],
  String? folderId,
  int? count,
}) => ApiClient.instance.fanqieLibraryResource(
  cookie: cookie,
  resource: resource,
  deviceId: deviceId,
  offset: offset,
  bookType: bookType,
  bookIds: bookIds,
  folderId: folderId,
  count: count,
);

class FanqieLibraryCaptureService {
  FanqieLibraryCaptureService({
    FanqieLibraryResourceLoader? resourceLoader,
    FanqieBookMetadataLoader? metadataLoader,
    this.responseLimit = 2000,
    this.shelfSnapshotLimit = 20000,
  }) : _resourceLoader = resourceLoader ?? _loadLibraryResource,
       _metadataLoader =
           metadataLoader ?? ApiClient.instance.fanqieBookMetadata;

  static const _account = AppMethodChannel('fqapp/fanqie_account');
  static const _files = AppMethodChannel('fqapp/library_backup');
  final FanqieLibraryResourceLoader _resourceLoader;
  final FanqieBookMetadataLoader _metadataLoader;
  final int responseLimit;

  /// Upstream `bookshelf/list` defaults to 1000 rows and accepts a `count`
  /// bound up to 20000. A response shorter than this proves it is exhaustive;
  /// an exact match is reported as incomplete because no offset cursor exists.
  final int shelfSnapshotLimit;

  Future<FanqieLibraryCapture?> collect(
    BackendRequest request,
    void Function(String) progress, {
    bool? dark,
    bool eink = false,
  }) async {
    final cookie = await _account.invokeMethod<String>('login', {
      'dark': dark,
      'eink': eink,
    });
    if (cookie == null || cookie.isEmpty) return null;
    final run = _Collection(
      cookie,
      request,
      progress,
      _resourceLoader,
      _metadataLoader,
      responseLimit,
      shelfSnapshotLimit,
    );
    return ApiClient.instance.withCancellation(request, run.collect);
  }

  Future<bool> save(FanqieLibraryCapture capture) async =>
      await _files.invokeMethod<bool>('storeFanqieCapture', {
        'bytes': capture.encode(),
      }) ??
      false;

  Future<FanqieLibraryCapture?> latest() async {
    final bytes = await _files.invokeMethod<Uint8List>('latestFanqieCapture');
    return bytes == null ? null : FanqieLibraryCapture.decode(bytes);
  }

  Future<bool> export(FanqieLibraryCapture capture) async =>
      await _files.invokeMethod<
        bool
      >(capture.parts.isEmpty ? 'saveBackup' : 'exportFanqieCapture', {
        'name':
            'fanqie-library-${DateTime.now().millisecondsSinceEpoch}.${capture.parts.isEmpty ? 'json' : 'zip'}',
        'bytes': capture.encode(),
        'parts': capture.parts,
      }) ??
      false;

  Future<FanqieLibraryCapture> completeMetadata(
    FanqieLibraryCapture capture,
    BackendRequest request,
    void Function(String) progress,
  ) => ApiClient.instance.withCancellation(
    request,
    () => _Collection(
      '',
      request,
      progress,
      _resourceLoader,
      _metadataLoader,
      responseLimit,
      shelfSnapshotLimit,
    ).resumeMetadata(capture),
  );
}

class _CaptureLimit implements Exception {
  _CaptureLimit(this.message);
  final String message;
}

class _CaptureStorage implements Exception {}

class _IdentityChanged implements Exception {}

class _Collection {
  _Collection(
    this.cookie,
    this.request,
    this.progress,
    this.resourceLoader,
    this.metadataLoader,
    this.responseLimit,
    this.shelfSnapshotLimit,
  );
  final String cookie;
  final BackendRequest request;
  final void Function(String) progress;
  final FanqieLibraryResourceLoader resourceLoader;
  final FanqieBookMetadataLoader metadataLoader;
  final int responseLimit;
  final int shelfSnapshotLimit;
  bool _shelfCountUnsupported = false;
  final shelfImport = FanqieLibraryImport();
  Map<String, dynamic>? seededCoverage;
  final sources = <Map<String, dynamic>>[];
  final parts = <String>[];
  final pending = <Map<String, dynamic>>[];
  final pendingSummaries = <Map<String, dynamic>>[];
  Future<void> _writeQueue = Future<void>.value();
  final books = <int, Set<String>>{};
  final folders = <String>{};
  final started = DateTime.now().toUtc().toIso8601String();
  String? deviceId;
  int usedBytes = 0;
  int pendingBytes = 0;
  int redactedFields = 0;
  String stopReason = '';
  int _completedResponses = 0;
  int _reservedResponses = 0;
  bool _responseLimitNoted = false;

  Future<FanqieLibraryCapture> collect() async {
    try {
      for (final resource in ['shelf_list', 'shelf_info']) {
        await _collectSnapshot(resource);
      }
      for (final resource in ['topping', 'tabs', 'progress_list']) {
        await _fetch(resource);
      }
      // Exact ReadingBookType values from the official model. Keep every type
      // in the capture; only the separate legacy importer filters novels.
      for (final type in [0, 1, 2, 3, 4, 5, 6, 35]) {
        await _paged('history', type: type);
      }
      await _paged('folder_list');
      final queue = [...folders];
      final visited = <String>{};
      while (queue.isNotEmpty) {
        final folder = queue.removeAt(0);
        if (visited.contains(folder)) continue;
        if (visited.length >= 500) {
          await _noteIncomplete(
            'folder_detail',
            folder: folder,
            note: '文件夹超过 500 个上限，其余文件夹未采集',
          );
          break;
        }
        visited.add(folder);
        await _paged('folder_detail', folder: folder);
        for (final child in folders) {
          if (!visited.contains(child) && !queue.contains(child)) {
            queue.add(child);
          }
        }
      }
      // Query exact identities instead of guessing progress timestamp paging.
      // Bounded concurrency (4 in-flight batches) speeds up 5000+ book shelves
      // without flooding upstream or breaking response caps.
      final progressJobs = <({int type, List<String> ids})>[];
      for (final entry in books.entries.toList()) {
        final ids = entry.value.toList();
        for (var offset = 0; offset < ids.length; offset += 50) {
          progressJobs.add((
            type: entry.key,
            ids: ids.sublist(offset, (offset + 50).clamp(0, ids.length)),
          ));
        }
      }
      if (progressJobs.isNotEmpty) {
        const maxConcurrent = 4;
        var nextJob = 0;
        var completedJobs = 0;
        var completedBooks = 0;
        final totalBooks = progressJobs.fold<int>(
          0,
          (total, job) => total + job.ids.length,
        );
        (Object, StackTrace)? failure;
        var lastReported = 0;
        progress('正在同步阅读进度（0/$totalBooks 本）');
        Future<void> progressWorker() async {
          while (failure == null) {
            final idx = nextJob++;
            if (idx >= progressJobs.length) return;
            final job = progressJobs[idx];
            try {
              await _fetch(
                'progress_batch',
                type: job.type,
                ids: job.ids,
                notifyProgress: false,
              );
              completedJobs++;
              completedBooks += job.ids.length;
              final target =
                  completedJobs == 1 || completedJobs == progressJobs.length
                  ? completedBooks
                  : completedBooks - (completedBooks % 500);
              if (target > lastReported) {
                lastReported = target;
                progress('正在同步阅读进度（已处理 $completedBooks/$totalBooks 本）');
              }
            } on BackendRequestAborted catch (error, stack) {
              failure ??= (error, stack);
              return;
            } on _CaptureLimit catch (error, stack) {
              failure ??= (error, stack);
              return;
            } on _IdentityChanged catch (error, stack) {
              failure ??= (error, stack);
              return;
            } on _CaptureStorage catch (error, stack) {
              failure ??= (error, stack);
              return;
            }
          }
        }

        await Future.wait([
          for (var i = 0; i < maxConcurrent; i++) progressWorker(),
        ]);
        if (failure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }
      }
      // Anonymous metadata can complete missing covers/names. No chapter text
      // or recommendations are downloaded, and no account cookie is forwarded.
      // Details have their own budget and never push a core shelf page past the
      // response cap: an unfinished detail pass is recorded as incomplete.
      await _fillMetadata({...?books[0], ...?books[1]}, const {});
    } on BackendRequestAborted {
      stopReason = '用户取消；已收到的数据保留，尚未请求的部分没有采集';
    } on _CaptureLimit catch (error) {
      stopReason = error.message;
    } on _CaptureStorage {
      stopReason = '本机分卷保存失败；保留已保存的分卷，部分响应未落盘';
    } on _IdentityChanged {
      stopReason = '采集设备不一致，已停止；此文件是部分采集';
    }
    return _finish();
  }

  Future<FanqieLibraryCapture> resumeMetadata(FanqieLibraryCapture seed) async {
    try {
      parts.addAll(seed.parts);
      usedBytes = seed.document['totalResponseBytes'] as int? ?? 0;
      if (seed.document['shelfCoverage'] case final Map coverage) {
        seededCoverage = Map<String, dynamic>.from(coverage);
      }
      for (final source in seed.sources) {
        final type = _integer(source['bookType']) ?? 0;
        if (source['resource'] != 'book_detail') {
          _identities(source['payload'], type);
        }
        for (final id in source['bookIds'] as List? ?? const []) {
          final value = _id(id);
          if (value != null) {
            books.putIfAbsent(type, () => <String>{}).add(value);
          }
        }
        if (seed.parts.isEmpty) {
          await _add(source);
        } else {
          sources.add(Map<String, dynamic>.from(source));
        }
      }
      _completedResponses = sources
          .where((source) => source['status'] != 'incomplete')
          .length;
      final completed = {
        for (final source in sources)
          if (source['resource'] == 'book_detail' &&
              source['status'] == 'received')
            source['bookId'] as String?,
      };
      await _fillMetadata({
        ...?books[0],
        ...?books[1],
      }, completed.whereType<String>().toSet());
    } on BackendRequestAborted {
      stopReason = '用户取消；已保存的分卷保留，可继续补取详情';
    } on _CaptureLimit catch (error) {
      stopReason = error.message;
    } on _CaptureStorage {
      stopReason = '本机分卷保存失败；保留已保存的分卷，部分响应未落盘';
    }
    return _finish(resumedFrom: seed.document['createdAt']);
  }

  Future<FanqieLibraryCapture> _finish({dynamic resumedFrom}) async {
    try {
      // Wait for all serialized additions before the final flush. This also
      // protects the summary-to-part mapping if a caller queued an add without
      // awaiting it.
      await _writeQueue;
      await _flush();
    } on _CaptureStorage {
      stopReason = '本机分卷保存失败；保留已保存的分卷，部分响应未落盘';
      for (final summary in pendingSummaries) {
        summary['status'] = 'failed';
        summary['note'] = '已收到但未能保存原始响应，请重新采集该来源';
        if (FanqieLibraryImport.isShelfResource(summary['resource'])) {
          shelfImport.markShelfIncomplete('采集分卷保存失败');
        }
      }
    }
    final coverage = seededCoverage ?? shelfImport.observedCoverage?.toJson();
    return FanqieLibraryCapture({
      'format': 'fqapp.fanqie-library-capture',
      'version': 2,
      'createdAt': started,
      'finishedAt': DateTime.now().toUtc().toIso8601String(),
      'stopReason': stopReason,
      'resumedFrom': ?resumedFrom,
      'shelfCoverage': ?coverage,
      'parts': parts,
      'totalResponseBytes': usedBytes,
      'credentialFieldsRemoved': redactedFields,
      'knownLimits': [
        '仅采集固定白名单读取接口，不含正文、账号凭证或上游写操作',
        '接口失败、未授权、分页上限均单独记录，不表示账号无数据',
        '书架快照逐页采集并核对上游总数；缺失总数只标记无法核对，不冒充已核对',
        '书架 server_time=0 单次快照保留 is_all，不把服务端版本当分页游标',
        'progress_list 为单次观察；按采集到的作品 ID 批量补查进度',
        '原始响应在 parts 列出的 JSON 分卷内；sources 是响应索引，不含正文载荷',
        '续取仅补充公开书籍详情，不刷新之前采集的账号快照',
        '接口版本与网页登录兼容性须以每个响应为准；不保证发现所有云端数据',
        '字段原样保留（移除凭证字段），未映射为本机章节和收藏',
      ],
      'bookCountsByType': {
        for (final e in books.entries) '${e.key}': e.value.length,
      },
      'sources': sources,
    });
  }

  void _reserveResponse() {
    if (request.isCancelled) throw BackendRequestAborted('已取消');
    if (_completedResponses + _reservedResponses >= responseLimit) {
      throw _CaptureLimit('达到 $responseLimit 个响应上限；已保存分卷，可保留部分数据');
    }
    _reservedResponses++;
  }

  void _releaseResponse({bool completed = false}) {
    _reservedResponses--;
    if (completed) _completedResponses++;
  }

  Future<void> _noteResponseLimit(
    String resource, {
    int type = 0,
    int offset = 0,
    String? folder,
    required String note,
  }) {
    if (_responseLimitNoted) return Future<void>.value();
    _responseLimitNoted = true;
    return _noteIncomplete(
      resource,
      type: type,
      offset: offset,
      folder: folder,
      note: note,
    );
  }

  Future<void> _noteIncomplete(
    String resource, {
    int type = 0,
    int offset = 0,
    String? folder,
    required String note,
  }) => _add({
    'resource': resource,
    'bookType': type,
    'offset': offset,
    'folderId': ?folder,
    'status': 'incomplete',
    'note': note,
  });

  Future<void> _add(Map<String, dynamic> source) {
    final queued = _writeQueue.then((_) => _addNow(source));
    _writeQueue = queued.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return queued;
  }

  Future<void> _addNow(Map<String, dynamic> source) async {
    final size = utf8.encode(jsonEncode(source)).length;
    if (size > FanqieLibraryCapture.maxBytes - 128 * 1024) {
      throw _CaptureLimit('单个响应超过分卷大小上限；其他已保存的响应保留');
    }
    if (pending.isNotEmpty && pendingBytes + size > 4 * 1024 * 1024) {
      await _flush();
    }
    usedBytes += size;
    pendingBytes += size;
    pending.add(source);
    final summary = Map<String, dynamic>.from(source)..remove('payload');
    sources.add(summary);
    pendingSummaries.add(summary);
    shelfImport.addSource(source);
    if (pendingBytes >= 4 * 1024 * 1024) await _flush();
  }

  Future<void> _fillMetadata(Set<String> ids, Set<String> completed) async {
    final remaining = <String>[
      for (final id in ids)
        if (!completed.contains(id)) id,
    ];
    final budget = (responseLimit - 1 - _completedResponses).clamp(
      0,
      remaining.length,
    );
    final toFetch = remaining.sublist(0, budget);
    final deferred = remaining.length - budget;
    if (toFetch.isNotEmpty) {
      const maxConcurrent = 6;
      var next = 0;
      var completed = 0;
      (Object, StackTrace)? failure;
      progress('正在补充书籍信息（0/${toFetch.length} 本）');
      Future<void> worker() async {
        while (failure == null) {
          final index = next++;
          if (index >= toFetch.length) return;
          try {
            await _metadata(toFetch[index]);
            completed++;
            if (completed == 1 ||
                completed == toFetch.length ||
                completed % 10 == 0) {
              progress('正在补充书籍信息（已完成 $completed/${toFetch.length} 本）');
            }
          } on BackendRequestAborted catch (error, stack) {
            failure ??= (error, stack);
            return;
          } on _CaptureLimit catch (error, stack) {
            failure ??= (error, stack);
            return;
          } on _CaptureStorage catch (error, stack) {
            failure ??= (error, stack);
            return;
          }
        }
      }

      await Future.wait([for (var i = 0; i < maxConcurrent; i++) worker()]);
      if (failure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    }
    if (deferred > 0) {
      await _noteResponseLimit(
        'book_detail',
        note: '达到 $responseLimit 个响应上限，仍有 $deferred 本未补取书籍详情',
      );
      stopReason = '书籍详情补取达到 $responseLimit 个响应上限；书架与历史已保留，仍有 $deferred 本未补取详情';
    }
  }

  static Set<String> _shelfIds(dynamic node, [int depth = 0]) {
    final ids = <String>{};
    if (depth > 32) return ids;
    if (node is List) {
      for (final item in node) {
        ids.addAll(_shelfIds(item, depth + 1));
      }
    } else if (node is Map) {
      final id = _id(node['book_id_str']) ?? _id(node['book_id']);
      if (id != null) ids.add(id);
      for (final entry in node.entries) {
        final key = entry.key.toString().toLowerCase();
        if (key.contains('recommend') || key.contains('delete')) continue;
        final child = entry.value;
        if (child is Map || child is List) {
          ids.addAll(_shelfIds(child, depth + 1));
        }
      }
    }
    return ids;
  }

  static int? _listLength(dynamic data) {
    if (data is! Map) return null;
    for (final field in [
      'book_shelf_info_all',
      'book_shelf_info',
      'book_list',
      'data_list',
    ]) {
      final value = data[field];
      if (value is List) return value.length;
    }
    return null;
  }

  Future<void> _collectSnapshot(String resource) async {
    var offset = 0;
    final seen = <String>{};
    for (var page = 0; page < 200; page++) {
      final count = resource == 'shelf_list' && !_shelfCountUnsupported
          ? shelfSnapshotLimit
          : null;
      final payload = await _fetch(resource, offset: offset, count: count);
      if (payload == null) return;
      final data = payload['data'];
      if (data is! Map) {
        await _noteIncomplete(
          resource,
          offset: offset,
          note: '书架响应缺少数据，未假定已采集完毕',
        );
        return;
      }
      final rows = _listLength(data);
      if (count != null && rows != null && rows >= count) {
        await _noteIncomplete(
          resource,
          offset: offset,
          note: '书架单次返回达到请求上限 $count 本，无法确认是否完整',
        );
        return;
      }
      var fresh = 0;
      for (final id in _shelfIds(data)) {
        if (seen.add(id)) fresh++;
      }
      if (page > 0 && fresh == 0) {
        await _noteIncomplete(
          resource,
          offset: offset,
          note: '分页没有返回新的书架条目，无法确认已取全',
        );
        return;
      }
      final hasMore = data['has_more'];
      final isAll = data['is_all'];
      final more = hasMore == true || isAll == false;
      if (!more) return;
      final next = _integer(data['next_offset']);
      if (hasMore == false || next == null || next <= offset || next > 100000) {
        await _noteIncomplete(
          resource,
          offset: offset,
          note: '上游声明书架数据未完整，但缺少有效的下一页',
        );
        return;
      }
      offset = next;
    }
    await _noteIncomplete(resource, offset: offset, note: '达到 200 页上限');
  }

  Future<void> _flush() async {
    if (pending.isEmpty) return;
    try {
      final name = await const AppMethodChannel('fqapp/library_backup')
          .invokeMethod<String>('storeFanqieCapturePart', {
            'bytes': Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'format': 'fqapp.fanqie-library-part',
                  'version': 1,
                  'sources': pending,
                }),
              ),
            ),
          });
      if (name == null ||
          !RegExp(r'^part-[0-9]+-[a-fA-F0-9-]+\.json$').hasMatch(name)) {
        throw _CaptureStorage();
      }
      parts.add(name);
      for (final summary in pendingSummaries) {
        summary['part'] = name;
      }
      pending.clear();
      pendingSummaries.clear();
      pendingBytes = 0;
    } on PlatformException {
      throw _CaptureStorage();
    }
  }

  static String _resourceLabel(String resource) => switch (resource) {
    'shelf_list' => '书架列表',
    'shelf_info' => '书架详情',
    'topping' => '置顶列表',
    'tabs' => '书架分组',
    'progress_list' => '阅读进度',
    'progress_batch' => '阅读进度',
    'history' => '阅读历史',
    'folder_list' => '文件夹列表',
    'folder_detail' => '文件夹内容',
    'book_detail' => '书籍详情',
    _ => '书架数据',
  };

  Future<Map<String, dynamic>?> _fetch(
    String resource, {
    int type = 0,
    int offset = 0,
    List<String> ids = const [],
    String? folder,
    int? count,
    String? progressMessage,
    bool notifyProgress = true,
  }) async {
    if (notifyProgress) {
      progress(
        progressMessage ??
            '正在同步${_resourceLabel(resource)}（已保存 ${sources.length} 条记录）',
      );
    }
    final source = <String, dynamic>{
      'resource': resource,
      'bookType': type,
      'offset': offset,
      if (ids.isNotEmpty) 'bookIds': ids,
      'folderId': ?folder,
      'snapshotLimit': ?count,
      'receivedAt': DateTime.now().toUtc().toIso8601String(),
    };
    var reserved = false;
    try {
      _reserveResponse();
      reserved = true;
      final result = await resourceLoader(
        cookie: cookie,
        resource: resource,
        deviceId: deviceId,
        offset: offset,
        bookType: type,
        bookIds: ids,
        folderId: folder,
        count: count,
      );
      final selected = result['device_id'];
      if (selected is! String ||
          selected.isEmpty ||
          (deviceId != null && selected != deviceId)) {
        throw _IdentityChanged();
      }
      deviceId ??= selected;
      final payload = result['payload'];
      final success =
          result['upstream_status'] == 200 &&
          payload is Map &&
          (payload['code'] == 0 || payload['code'] == '0');
      if (request.isCancelled) throw BackendRequestAborted('已取消');
      await _add({
        ...source,
        'status': success ? 'received' : 'failed',
        'upstreamStatus': result['upstream_status'],
        if (result['error'] is String) 'adapterError': _clean(result['error']),
        'payload': _clean(payload),
        if (!success) 'note': '接口未成功；保留响应供后续分析，未当成空书架',
      });
      _releaseResponse(completed: true);
      reserved = false;
      if (!success) return null;
      _identities(payload, type);
      return Map<String, dynamic>.from(payload);
    } on BackendRequestAborted {
      rethrow;
    } on _CaptureLimit catch (error) {
      // Capacity was not consumed; the incomplete marker records the stop.
      if (reserved) {
        _releaseResponse();
        reserved = false;
      }
      await _noteResponseLimit(
        resource,
        type: type,
        offset: offset,
        folder: folder,
        note: error.message,
      );
      rethrow;
    } on _IdentityChanged {
      rethrow;
    } on _CaptureStorage {
      rethrow;
    } on ApiException catch (error) {
      if (count != null &&
          error.statusCode == 400 &&
          error.message.contains('书架采集')) {
        // Older bundled cores reject the optional count field. Retry without
        // it so capture stays compatible; the source is then left unverified.
        _shelfCountUnsupported = true;
        _releaseResponse();
        reserved = false;
        return _fetch(
          resource,
          type: type,
          offset: offset,
          ids: ids,
          folder: folder,
        );
      }
      await _add({
        ...source,
        'status': 'failed',
        'note': '接口拒绝采集参数，未保存异常详情和请求凭证',
      });
      if (reserved) {
        _releaseResponse(completed: true);
        reserved = false;
      }
      return null;
    } on Exception {
      await _add({
        ...source,
        'status': 'failed',
        'note': '读取失败或响应无效，未保存异常详情和请求凭证',
      });
      if (reserved) {
        _releaseResponse(completed: true);
        reserved = false;
      }
      return null;
    } finally {
      if (reserved) _releaseResponse();
    }
  }

  Future<void> _paged(String resource, {int type = 0, String? folder}) async {
    var offset = 0;
    for (var page = 0; page < 200; page++) {
      final payload = await _fetch(
        resource,
        type: type,
        offset: offset,
        folder: folder,
      );
      if (payload == null) return;
      final data = payload['data'];
      if (data is! Map || data['has_more'] is! bool) {
        await _add({
          'resource': resource,
          'bookType': type,
          'folderId': ?folder,
          'status': 'incomplete',
          'note': '缺少明确分页字段，未假定已采集完毕',
        });
        return;
      }
      if (data['has_more'] == false) return;
      final next = _integer(data['next_offset']);
      if (next == null || next <= offset || next > 100000) {
        await _add({
          'resource': resource,
          'bookType': type,
          'folderId': ?folder,
          'status': 'incomplete',
          'note': '分页未前进或超过游标范围',
        });
        return;
      }
      offset = next;
    }
    await _add({
      'resource': resource,
      'bookType': type,
      'folderId': ?folder,
      'status': 'incomplete',
      'note': '达到 200 页上限',
    });
  }

  Future<void> _metadata(String id) async {
    var reserved = false;
    try {
      _reserveResponse();
      reserved = true;
      final payload = await metadataLoader(id);
      await _add({
        'resource': 'book_detail',
        'bookId': id,
        'status': 'received',
        'payload': _clean(payload),
      });
      _releaseResponse(completed: true);
      reserved = false;
    } on BackendRequestAborted {
      rethrow;
    } on _CaptureLimit {
      if (reserved) {
        _releaseResponse(completed: true);
        reserved = false;
      }
      rethrow;
    } on _CaptureStorage {
      rethrow;
    } on Exception {
      await _add({
        'resource': 'book_detail',
        'bookId': id,
        'status': 'failed',
        'note': '详情未能获取，保留其他来源记录',
      });
      if (reserved) {
        _releaseResponse(completed: true);
        reserved = false;
      }
    } finally {
      if (reserved) _releaseResponse();
    }
  }

  static int? _integer(dynamic value) =>
      value is int ? value : int.tryParse('$value');
  static String? _id(dynamic value) {
    if (value is! String && value is! int) return null;
    final text = '$value';
    final number = int.tryParse(text);
    return RegExp(r'^[0-9]{1,19}$').hasMatch(text) &&
            number != null &&
            number > 0
        ? text
        : null;
  }

  void _identities(dynamic node, int type, [int depth = 0]) {
    if (depth > 32) return;
    if (node is List) {
      for (final child in node) {
        _identities(child, type, depth + 1);
      }
    } else if (node is Map) {
      final currentType = _integer(node['book_type']) ?? type;
      final id = _id(node['book_id_str']) ?? _id(node['book_id']);
      if (id != null && const {0, 1, 2, 3, 4, 5, 6, 35}.contains(currentType)) {
        books.putIfAbsent(currentType, () => <String>{}).add(id);
      }
      final folder = _id(node['folder_id']);
      if (folder != null && folder != '0') folders.add(folder);
      for (final child in node.values) {
        _identities(child, currentType, depth + 1);
      }
    }
  }

  static final _credentialKey = RegExp(
    r'cookie|token|^session(?:id)?(?:_ss)?$|^sid_tt$|^sid_guard$|authorization|password|secret|device.?id|install.?id|^iid$|^headers$',
    caseSensitive: false,
  );
  dynamic _clean(dynamic node, [int depth = 0]) {
    if (depth > 48) throw const FormatException('响应嵌套过深');
    if (node is Map) {
      final result = <String, dynamic>{};
      for (final entry in node.entries) {
        final key = '${entry.key}';
        if (_credentialKey.hasMatch(key)) {
          redactedFields++;
          continue;
        }
        result[key] = _clean(entry.value, depth + 1);
      }
      return result;
    }
    if (node is List) {
      return [for (final value in node) _clean(value, depth + 1)];
    }
    if (node is String) {
      var value = cookie.isEmpty ? node : node.replaceAll(cookie, '[removed]');
      value = value.replaceAll(
        RegExp(
          r'(?:sessionid(?:_ss)?|sid_tt|sid_guard|passport_csrf_token)=[^;\s&]+',
          caseSensitive: false,
        ),
        '[removed]',
      );
      final uri = Uri.tryParse(value);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          (uri.userInfo.isNotEmpty ||
              uri.queryParameters.keys.any(_credentialKey.hasMatch))) {
        redactedFields++;
        value = uri
            .replace(
              userInfo: '',
              queryParameters: {
                for (final e in uri.queryParametersAll.entries)
                  if (!_credentialKey.hasMatch(e.key)) e.key: e.value,
              },
            )
            .toString();
      }
      return value;
    }
    return node;
  }
}
