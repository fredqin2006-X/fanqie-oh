import 'platform_channel.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';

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

bool _resolveChapterInVolumes(
  Map<String, dynamic> record,
  List<List<Chapter>> volumes,
) {
  final chapterId = record['chapterId'];
  if (chapterId == null) return false;
  final chapterCount = volumes.fold<int>(
    0,
    (count, volume) => count + volume.length,
  );
  if (chapterCount == 0) return false;
  var index = 0;
  for (final volume in volumes) {
    for (final chapter in volume) {
      if (chapter.itemId == chapterId) {
        record['episode'] = index;
        record['chapterCount'] = chapterCount;
        record['progress'] = index / chapterCount;
        record['ep'] = '第 ${index + 1} 章';
        return true;
      }
      index++;
    }
  }
  return false;
}

class FanqieImportPreview {
  final List<Map<String, dynamic>> records;
  final int matched;
  final int unresolved;
  final int skipped;
  final Set<String> shelfIds;
  final bool hasShelfSource;
  final bool shelfSourceFailed;
  final FanqieShelfCoverage? shelfCoverage;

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
    this.shelfCoverage,
    this.shelfFolders = const {},
  });

  bool get shelfWritable =>
      !shelfSourceFailed && shelfCoverage?.incomplete != true;

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (shelfIds.contains(record['id'])) record,
  ];

  int get shelfCount => shelfWritable ? shelfRecords.length : 0;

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
      final uniqueParts = capture.parts.toSet().toList(growable: false);
      for (var i = 0; i < uniqueParts.length; i++) {
        final name = uniqueParts[i];
        checkCancelled();
        progress('正在读取备份分卷（${i + 1}/${uniqueParts.length}）');
        final bytes = await _files.invokeMethod<Uint8List>(
          'readFanqieCapturePart',
          {'name': name},
        );
        if (bytes == null) throw const FormatException('原始分卷缺失，未导入');
        totalBytes += bytes.length;
        if (totalBytes > 128 * 1024 * 1024) {
          throw const FormatException('采集分卷总量超过 128 MB，未导入');
        }
        final part = bytes.length < 128 * 1024
            ? _decodePart(bytes)
            : await compute(_decodePart, bytes);
        checkCancelled();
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
    final withChapter = [
      for (final record in records)
        if (record['chapterId'] != null) record,
    ];
    checkCancelled();
    if (withChapter.length > 200) {
      // Stable chapter IDs are sufficient for the reader to restore progress
      // when the current directory still contains the same chapter. Avoid
      // downloading thousands of full directories before a large import can be
      // confirmed; each book resolves its saved ID when opened.
      unresolved = withChapter.length;
      progress('已保留 ${withChapter.length} 本阅读进度，打开书籍时按章节记录定位');
    } else {
      final load = directoryLoader ?? ApiClient.instance.directoryChapters;
      await ApiClient.instance.withCancellation(request, () async {
        // Small imports retain immediate chapter previews, with at most eight
        // directory requests in flight and no requests for books without progress.
        const maxConcurrent = 8;
        var next = 0;
        var completed = 0;
        var lastReported = -1;
        (Object, StackTrace)? failure;
        void reportProgress() {
          final target = completed == 1 || completed == withChapter.length
              ? completed
              : completed - (completed % 10);
          if (target <= lastReported) return;
          lastReported = target;
          progress(
            '正在匹配阅读章节（已完成 $completed/${withChapter.length} 本，已匹配 $matched 本）',
          );
        }

        if (withChapter.isNotEmpty) {
          lastReported = 0;
          progress('正在匹配阅读章节（已完成 0/${withChapter.length} 本）');
        }
        Future<void> worker() async {
          while (failure == null) {
            final index = next++;
            if (index >= withChapter.length) return;
            try {
              checkCancelled();
              final record = withChapter[index];
              final volumes = await load(record['id'] as String);
              if (_resolveChapterInVolumes(record, volumes)) {
                matched++;
              } else {
                unresolved++;
              }
              completed++;
              reportProgress();
            } on BackendRequestAborted catch (error, stack) {
              failure ??= (error, stack);
              return;
            } on Exception {
              // Keep the stable chapter ID. The normal reader resolves it again
              // against the current directory when this book is opened.
              unresolved++;
              completed++;
              reportProgress();
            }
          }
        }

        await Future.wait([for (var i = 0; i < maxConcurrent; i++) worker()]);
        if (failure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }
      });
    }
    checkCancelled();
    return FanqieImportPreview(
      records,
      matched,
      unresolved,
      parser.skipped,
      shelfIds: parser.shelfIds,
      hasShelfSource: parser.hasShelfSource,
      shelfSourceFailed: parser.shelfSourceFailed,
      shelfCoverage: parser.observedCoverage,
      shelfFolders: parser.shelfFolders,
    );
  }

  Future<({int shelf, int history, int groups, int grouped})> merge(
    FanqieImportPreview preview,
  ) async {
    final shelfRecords = preview.shelfWritable
        ? preview.shelfRecords
        : const <Map<String, dynamic>>[];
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
    // An incomplete capture must not touch the shelf, so it files nothing.
    final folders = preview.shelfWritable
        ? preview.shelfFolders
        : const <String, String>{};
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

Object? _decodePart(Uint8List data) => jsonDecode(utf8.decode(data));
