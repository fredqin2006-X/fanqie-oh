import 'platform_channel.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/media_item.dart';
import 'chapter_text_formatter.dart';
import 'txt_text_pipeline.dart';

/// Where a finished export landed, as the platform reported it.
@immutable
class ExportTarget {
  const ExportTarget({required this.path, required this.isPublic, this.uri});

  /// Path chosen in the desktop save dialog or reported by Android.
  final String path;

  /// Whether [path] is user-accessible rather than app-private storage.
  final bool isPublic;

  /// Optional platform URI (`content://` on Android or file path on desktop)
  /// used to open the exported file directly.
  final String? uri;
}

/// One chapter whose text could not be loaded during export.
@immutable
class ExportChapterFailure {
  const ExportChapterFailure({
    required this.chapterNumber,
    required this.chapterId,
    required this.title,
    this.reason = '',
  });

  /// 1-based chapter ordinal in the book catalog.
  final int chapterNumber;
  final String chapterId;
  final String title;
  final String reason;
}

/// Converts a chapter-fetch error into a short user-facing reason without
/// exposing raw URLs or stack traces.
String formatExportFailureReason(Object error) {
  if (error is TimeoutException) return '拉取超时';
  final raw = error.toString().trim();
  if (raw.isEmpty) return '拉取失败';
  final cleaned = raw
      .replaceAll(RegExp(r'https?://\S+'), '')
      .replaceFirst(RegExp(r'^(Exception|StateError|ApiException):\s*'), '')
      .trim();
  if (cleaned.isEmpty) return '拉取失败';
  return cleaned.length > 40 ? '${cleaned.substring(0, 40)}…' : cleaned;
}

/// Thrown when the platform could not store the exported text.
class ExportWriteException implements Exception {
  const ExportWriteException([this.message = '写入失败', this.cancelled = false]);

  final String message;
  final bool cancelled;

  @override
  String toString() => 'ExportWriteException: $message';
}

/// Stores a finished TXT somewhere the user can reach. Abstracted so tests can
/// capture the text without a platform channel.
abstract class TxtSink {
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  });
}

/// Byte-level extension used by sinks that can preserve an explicitly chosen
/// character encoding. Older test and log sinks keep the String contract.
abstract class ByteTxtSink {
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  });
}

enum TxtExportBody { original, reading }

@immutable
class TxtExportOptions {
  const TxtExportOptions({
    this.encoding = TxtEncoding.utf8,
    this.body = TxtExportBody.original,
  });

  final TxtEncoding encoding;
  final TxtExportBody body;
}

/// Saves through `fqapp/downloads`: Android Downloads or a desktop save dialog.
///
/// Android 10 (API 29) and newer insert into `MediaStore.Downloads`, which
/// needs no storage permission; older devices fall back to the app's external
/// directory and report `public: false` so the caller does not claim the file
/// is in Downloads. See
/// `.agents/notes/implemented/feature/2026-10-05-book-txt-export.md`.
class PlatformTxtSink implements TxtSink, ByteTxtSink {
  const PlatformTxtSink({this.directoryUri, this.saveToDirectory = false});

  static const _channel = AppMethodChannel('fqapp/downloads');

  /// Optional custom export directory (Android SAF tree URI or desktop path).
  final String? directoryUri;

  /// When true on desktop, saves directly into [directoryUri] or system
  /// Downloads without forcing a Save As dialog.
  final bool saveToDirectory;

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    return _save({'fileName': fileName, 'text': text});
  }

  @override
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    return _save({'fileName': fileName, 'bytes': bytes});
  }

  Future<ExportTarget> _save(Map<String, Object?> arguments) async {
    final payload = <String, Object?>{
      ...arguments,
      if (directoryUri != null && directoryUri!.trim().isNotEmpty)
        'directoryUri': directoryUri!.trim(),
      if (saveToDirectory) 'saveToDirectory': true,
    };
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>(
        'saveText',
        payload,
      );
    } on PlatformException catch (error) {
      throw ExportWriteException(
        error.message ?? '写入失败',
        error.code == 'cancelled',
      );
    } on MissingPluginException {
      // Hosts without a registered adapter must never report success.
      throw const ExportWriteException('当前平台不支持导出到 Downloads');
    }
    final path = result?['path'];
    if (path is! String || path.isEmpty) {
      throw const ExportWriteException('系统未返回导出路径');
    }
    final rawUri = result?['uri'];
    return ExportTarget(
      path: path,
      isPublic: result?['public'] == true,
      uri: rawUri is String && rawUri.isNotEmpty ? rawUri : null,
    );
  }
}

/// Progress of one whole-book export, in the shape the cache page renders.
@immutable
class BookTxtExportState {
  const BookTxtExportState({
    this.running = false,
    this.writing = false,
    this.cancelled = false,
    this.completed = 0,
    this.total = 0,
    this.failed = 0,
    this.failedChapters = const [],
    this.target,
    this.message,
  });

  final bool running;

  /// The platform write has been submitted and cannot be cancelled.
  final bool writing;
  final bool cancelled;
  final int completed;
  final int total;

  /// Chapters whose body could not be fetched. They keep their `# 标题` line so
  /// the file still shows the book's shape, and the final message says how many
  /// they were instead of quietly shipping a shorter book.
  final int failed;

  /// Detailed list of chapters that failed during this export.
  final List<ExportChapterFailure> failedChapters;

  /// Set only after a successful write.
  final ExportTarget? target;

  /// Final report, or the stop notice. Null while the export runs.
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
  bool get canCancel => running && !writing;
}

/// Whole-book TXT export: a fresh directory plus cached or fetched chapter
/// bodies, assembled as a `# 标题` line, body and one blank line per chapter.
///
/// Nothing is written until the last chapter is in hand. Cancellation is only
/// available during fetching; once saving begins, the platform result wins.
///
/// Missing bodies are fetched through [chapterLoader], which production keeps
/// behind ApiClient's request funnel. At most three chapters are prefetched;
/// assembly and progress stay in directory order.
class BookTxtExport extends ValueNotifier<BookTxtExportState> {
  BookTxtExport({
    required this.directoryLoader,
    required this.chapterLoader,
    required this.sink,
    this.readingBodyTransformer,
    this.timeout = const Duration(seconds: 30),
  }) : super(const BookTxtExportState());

  /// Fresh directory per export: chapters added since the book was cached must
  /// make it into the file.
  final Future<List<Chapter>> Function(String bookId) directoryLoader;

  final Future<String> Function(Chapter chapter) chapterLoader;
  final TxtSink sink;
  final Future<ChapterContent> Function(Chapter chapter, String rawText)?
  readingBodyTransformer;
  final Duration timeout;

  int _job = 0;
  bool _disposed = false;
  Completer<void>? _cancelSignal;

  /// Runs one export. Ignored while another is in flight, so a double tap
  /// cannot start two of them.
  Future<void> start({
    required String bookId,
    required String title,
    TxtExportOptions options = const TxtExportOptions(),
    String? fileNameOverride,
    List<int>? chapterNumbers,
  }) async {
    if (_disposed || value.running) return;
    final job = ++_job;
    final cancelSignal = Completer<void>();
    _cancelSignal = cancelSignal;
    value = const BookTxtExportState(running: true);

    final List<Chapter> chapters;
    try {
      final dirFuture = directoryLoader(bookId).timeout(timeout);
      dirFuture.ignore();
      final result = await Future.any<List<Chapter>?>([
        dirFuture,
        cancelSignal.future.then((_) => null),
      ]);
      if (!_alive(job) || result == null) return;
      chapters = result;
    } catch (_) {
      if (_alive(job)) {
        value = const BookTxtExportState(message: '导出失败：目录获取失败，请检查网络后重试');
      }
      return;
    }
    if (!_alive(job)) return;
    if (chapters.isEmpty) {
      value = const BookTxtExportState(message: '导出失败：这本书没有可导出的章节');
      return;
    }

    final buffer = StringBuffer();
    var completed = 0;
    var failed = 0;
    final failedChapters = <ExportChapterFailure>[];
    value = BookTxtExportState(running: true, total: chapters.length);
    var nextChapter = 0;
    final pending = <Future<({String? body, String? reason})>>[];
    Future<({String? body, String? reason})> loadBody(Chapter chapter) async {
      if (!_alive(job)) return (body: null, reason: null);
      try {
        final text = await chapterLoader(chapter).timeout(timeout);
        if (!_alive(job)) return (body: null, reason: null);
        final transformsReading =
            options.body == TxtExportBody.reading &&
            readingBodyTransformer != null;
        final exportText = transformsReading
            ? (await readingBodyTransformer!(chapter, text))
                  .withoutLeadingTitle(chapter.title)
                  .blocks
                  .where((block) => block is! ChapterImage)
                  .map((block) => block.readerText)
                  .join('\n')
            : text;
        if (!_alive(job)) return (body: null, reason: null);
        final body = exportChapterBody(
          exportText,
          chapterTitle: transformsReading ? '' : chapter.title,
        );
        return (body: body, reason: body == null ? '正文为空' : null);
      } catch (error) {
        // Prefetched failures may never be awaited after cancellation.
        return (body: null, reason: formatExportFailureReason(error));
      }
    }

    void fillWindow() {
      while (_alive(job) &&
          nextChapter < chapters.length &&
          pending.length < 3) {
        final f = loadBody(chapters[nextChapter++]);
        f.ignore();
        pending.add(f);
      }
    }

    fillWindow();
    for (var index = 0; index < chapters.length; index++) {
      final chapter = chapters[index];
      if (!_alive(job)) return;
      final loaded = await Future.any<({String? body, String? reason})?>([
        pending.removeAt(0),
        cancelSignal.future.then((_) => null),
      ]);
      if (!_alive(job) || loaded == null) return;
      final body = loaded.body;
      buffer.write('# ${chapter.title}\n');
      if (body != null) {
        buffer.write(body);
        buffer.write('\n');
      } else {
        // One dead chapter must not cost the user the other 999.
        failed++;
        final ordinal =
            (chapterNumbers != null && index < chapterNumbers.length)
            ? chapterNumbers[index]
            : index + 1;
        failedChapters.add(
          ExportChapterFailure(
            chapterNumber: ordinal,
            chapterId: chapter.itemId,
            title: chapter.title,
            reason: loaded.reason ?? '取文失败',
          ),
        );
      }
      buffer.write('\n');
      completed++;
      value = BookTxtExportState(
        running: true,
        writing: completed == chapters.length && failed < chapters.length,
        completed: completed,
        total: chapters.length,
        failed: failed,
        failedChapters: List.unmodifiable(failedChapters),
      );
      fillWindow();
    }
    if (!_alive(job)) return;
    if (failed >= chapters.length) {
      value = BookTxtExportState(
        completed: completed,
        total: chapters.length,
        failed: failed,
        failedChapters: List.unmodifiable(failedChapters),
        message: '导出失败：没有可用章节正文，未写入文件',
      );
      return;
    }

    final ExportTarget target;
    try {
      final fileName =
          (fileNameOverride != null && fileNameOverride.trim().isNotEmpty)
          ? fileNameOverride.trim()
          : exportFileName(title);
      final bytes = encodeTxtText(buffer.toString(), options.encoding);
      if (sink case final ByteTxtSink byteSink) {
        target = await byteSink.saveBytes(fileName: fileName, bytes: bytes);
      } else if (options.encoding == TxtEncoding.utf8) {
        target = await sink.saveText(
          fileName: fileName,
          text: buffer.toString(),
        );
      } else {
        throw const ExportWriteException('当前保存通道不支持所选编码，请切换 UTF-8 后重试');
      }
    } on FormatException catch (error) {
      if (_alive(job)) {
        value = BookTxtExportState(
          completed: completed,
          total: chapters.length,
          failed: failed,
          failedChapters: List.unmodifiable(failedChapters),
          message: '导出失败：${error.message}',
        );
      }
      return;
    } catch (error) {
      if (_alive(job)) {
        final isCancelled = error is ExportWriteException && error.cancelled;
        final message = error is ExportWriteException
            ? error.cancelled
                  ? '已取消保存，未写入文件'
                  : '导出失败：文件写入失败：${error.message}'
            : '导出失败：文件写入失败，请重试';
        value = BookTxtExportState(
          cancelled: isCancelled,
          completed: completed,
          total: chapters.length,
          failed: failed,
          failedChapters: List.unmodifiable(failedChapters),
          message: message,
        );
      }
      return;
    }
    if (!_alive(job)) return;
    value = BookTxtExportState(
      completed: completed,
      total: chapters.length,
      failed: failed,
      failedChapters: List.unmodifiable(failedChapters),
      target: target,
      message: _report(title, target, completed, failed),
    );
  }

  /// Stops fetching before any file is written. A submitted platform write
  /// must finish and report its actual result.
  void cancel() {
    if (_disposed || !value.canCancel) return;
    ++_job;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    final state = value;
    value = BookTxtExportState(
      cancelled: true,
      completed: state.completed,
      total: state.total,
      failed: state.failed,
      failedChapters: state.failedChapters,
      message: '已取消导出，未写入文件',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    super.dispose();
  }

  bool _alive(int job) => !_disposed && job == _job;
}

String _report(String title, ExportTarget target, int completed, int failed) {
  final where = target.isPublic ? target.path : '${target.path}（应用私有目录）';
  final missing = failed == 0 ? '' : '，$failed 章取文失败，已保留标题';
  return '已导出《$title》$completed 章$missing\n$where';
}

/// Produces the body placed below one chapter's exported `# title` line.
///
/// Cache and network input share this path so title removal and invisible
/// separator cleanup have one owner. Invisible-only paragraphs are discarded
/// before the title lookup, allowing captions and images to stay in place while
/// a later body paragraph that repeats the title remains untouched.
String? exportChapterBody(String text, {required String chapterTitle}) {
  final source = ChapterContent.fromCacheText(text);
  final blocks = <ChapterBlock>[
    for (final block in source.blocks)
      if (block is! ChapterParagraph || _hasExportText(block.text)) block,
  ];
  final normalized = ChapterContent(
    blocks: blocks,
    legacyText: _cleanExportText(source.legacyText),
    illustrationsChecked: source.illustrationsChecked,
    paragraphIdsChecked: source.paragraphIdsChecked,
    timelineChecked: source.timelineChecked,
    blockTypesChecked: source.blockTypesChecked,
  ).withoutLeadingTitle(chapterTitle);
  final body = _cleanExportText(normalized.legacyText);
  return body.isEmpty ? null : body;
}

String _cleanExportText(String text) => splitChapterParagraphs(text)
    .map((line) => line.replaceAll(_exportInvisibleMarkers, ''))
    .where(_hasExportText)
    .join('\n');

bool _hasExportText(String text) =>
    text.replaceAll(_exportBlankMarkers, '').isNotEmpty;

final _exportBlankMarkers = RegExp(r'[\s\u200B\uFEFF]');
final _exportInvisibleMarkers = RegExp(r'[\u200B\uFEFF]');

/// `<书名>.txt`, folded into a name a Downloads entry accepts: separators and
/// other reserved characters become `_`, control characters are dropped, and
/// the stem is capped so no file manager sees a truncated extension.
String exportFileName(String title) {
  var name = title
      .replaceAll(_unsafe, '_')
      .replaceAll(_control, '')
      .replaceAll(_whitespace, ' ')
      .trim();
  name = name.replaceAll(_edgeDots, '');
  if (name.isEmpty) name = 'book';
  // Cap by runes: cutting a surrogate pair would produce an invalid name.
  final runes = name.runes.toList();
  if (runes.length > _maxStem) {
    name = String.fromCharCodes(runes.take(_maxStem)).trimRight();
  }
  return '$name.txt';
}

final _unsafe = RegExp(r'[\\/:*?"<>|]');
final _control = RegExp(r'[\x00-\x1f\x7f]');
final _whitespace = RegExp(r'\s+');
final _edgeDots = RegExp(r'^[.\s]+|[.\s]+$');
const _maxStem = 80;
