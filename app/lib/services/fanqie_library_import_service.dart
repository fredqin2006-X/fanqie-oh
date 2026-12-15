import 'platform_channel.dart';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/fanqie_library_capture.dart';
import '../models/fanqie_library_import.dart';
import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'api_client.dart';
import 'app_log.dart';
import 'backend_transport.dart';
import 'library_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';

class FanqieImportPreview {
  final List<Map<String, dynamic>> records;
  final int matched;
  final int unresolved;
  final int skipped;
  final Set<String> shelfIds;
  final bool hasShelfSource;
  final bool shelfSourceFailed;

  /// Shelf book id → Fanqie folder name (issue #3).
  final Map<String, String> shelfFolders;

  const FanqieImportPreview(
    this.records,
    this.matched,
    this.unresolved,
    this.skipped, {
    this.shelfIds = const {},
    this.hasShelfSource = false,
    this.shelfSourceFailed = false,
    this.shelfFolders = const {},
  });

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (shelfIds.contains(record['id'])) record,
  ];

  int get shelfCount => shelfRecords.length;

  List<Map<String, dynamic>> get previewRecords => [
    for (final record in records)
      if (shelfIds.contains(record['id'])) record,
    for (final record in records)
      if (!shelfIds.contains(record['id'])) record,
  ];
}

class FanqieLibraryImportService {
  static const _files = AppMethodChannel('fqapp/library_backup');

  Future<FanqieImportPreview> prepare(
    FanqieLibraryCapture capture,
    BackendRequest request,
    void Function(String) progress, {
    // 仅测试注入；生产缺省走 ApiClient.directoryChapters。
    Future<List<List<Chapter>>> Function(String bookId)? directoryLoader,
  }) async {
    final parser = FanqieLibraryImport();
    void checkCancelled() {
      if (request.isCancelled) throw BackendRequestAborted('请求已取消');
    }

    if (capture.parts.isEmpty) {
      for (final source in capture.sources) {
        parser.addSource(source);
      }
    } else {
      var totalBytes = 0;
      for (final name in capture.parts.toSet()) {
        checkCancelled();
        final bytes = await _files.invokeMethod<Uint8List>(
          'readFanqieCapturePart',
          {'name': name},
        );
        if (bytes == null) throw const FormatException('原始分卷缺失，未导入');
        totalBytes += bytes.length;
        if (totalBytes > 128 * 1024 * 1024) {
          throw const FormatException('采集分卷总量超过 128 MB，未导入');
        }
        final part = jsonDecode(utf8.decode(bytes));
        if (part is! Map ||
            part['format'] != 'fqapp.fanqie-library-part' ||
            part['version'] != 1 ||
            part['sources'] is! List) {
          throw const FormatException('原始分卷格式不兼容，未导入');
        }
        for (final source in part['sources'] as List) {
          if (source is! Map<String, dynamic>) {
            throw const FormatException('原始响应格式不兼容，未导入');
          }
          parser.addSource(source);
        }
      }
    }
    final records = parser.records;
    if (records.length > 10000) throw const FormatException('小说超过 10000 本，未导入');
    var matched = 0;
    var unresolved = 0;
    var done = 0;
    final load = directoryLoader ?? ApiClient.instance.directoryChapters;
    await ApiClient.instance.withCancellation(request, () async {
      // 有界并发：最多 4 个目录请求同时在途，避免对一万本书一次性发起请求
      // 风暴，同时比原来的串行快一个数量级。第一个请求失败（取消或超时）后
      // 不再领取新书，等在途请求收尾再把错误抛给调用方。
      const maxConcurrent = 4;
      var next = 0;
      (Object, StackTrace)? failure;
      Future<void> worker() async {
        while (failure == null) {
          final index = next++;
          if (index >= records.length) return;
          try {
            checkCancelled();
            final record = records[index];
            progress('解析小说 ${++done}/${records.length}，已匹配 $matched 个章节');
            final chapterId = record['chapterId'];
            if (chapterId == null) continue;
            final chapters = (await load(
              record['id'] as String,
            )).expand((volume) => volume).toList();
            if (resolveFanqieChapter(record, chapters)) {
              matched++;
            } else {
              unresolved++;
            }
          } on BackendRequestAborted catch (error, stack) {
            failure ??= (error, stack);
            return;
          } on Exception {
            // Keep the stable chapter ID. The normal reader resolves it again
            // against the current directory when this book is opened.
            unresolved++;
          }
        }
      }

      await Future.wait([for (var i = 0; i < maxConcurrent; i++) worker()]);
      if (failure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
    checkCancelled();
    return FanqieImportPreview(
      records,
      matched,
      unresolved,
      parser.skipped,
      shelfIds: parser.shelfIds,
      hasShelfSource: parser.hasShelfSource,
      shelfSourceFailed: parser.shelfSourceFailed,
      shelfFolders: parser.shelfFolders,
    );
  }

  Future<({int shelf, int history, int groups, int grouped})> merge(
    FanqieImportPreview preview,
  ) async {
    final shelfRecords = preview.shelfRecords;
    if (shelfRecords.isNotEmpty && !ShelfStore.instance.isReady) {
      throw StateError('书架尚未初始化');
    }
    final history = await LibraryStore.instance.mergeFanqie(preview.records);
    final shelf = shelfRecords.isEmpty
        ? 0
        : await ShelfStore.instance.mergeFanqie([
            for (final record in shelfRecords)
              ShelfRecord(
                item: MediaItem(
                  id: record['id'] as String,
                  title: (record['title'] as String).isEmpty
                      ? '未知作品'
                      : record['title'] as String,
                  cover: record['cover'] as String,
                  author: record['author'] as String,
                  ep: record['ep'] as String? ?? '',
                  kind: 'book',
                  badge: '',
                ),
                addedAt: DateTime.fromMillisecondsSinceEpoch(
                  record['time'] as int,
                ),
              ),
          ]);
    var groups = 0;
    var grouped = 0;
    final folders = preview.shelfFolders;
    if (folders.isNotEmpty && ShelfGroupStore.instance.isReady) {
      try {
        final filed = await ShelfGroupStore.instance.fileIntoNamedGroups({
          for (final entry in folders.entries)
            ShelfIdentity.contentKeyFor('book', entry.key): entry.value,
        });
        groups = filed.groups;
        grouped = filed.assignments;
      } catch (error, stack) {
        // Groups are an extra; the shelf and history merge already succeeded.
        AppLog.w('fanqie_import', '按番茄书架文件夹建立分组失败', error: error, stack: stack);
      }
    }
    return (shelf: shelf, history: history, groups: groups, grouped: grouped);
  }
}
