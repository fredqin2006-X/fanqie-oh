import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import '../models/media_item.dart';
import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';
import 'platform_channel.dart';
import 'reader_epub_document.dart';
import 'book_txt_export.dart'
    show
        ExportChapterFailure,
        ExportTarget,
        ExportWriteException,
        formatExportFailureReason;

const _epubMimeType = 'application/epub+zip';
const _maxEpubExportChapters = 20000;
const _maxEpubExportBytes = 128 * 1024 * 1024;
const _maxEpubExportImageBytes = 16 * 1024 * 1024;

/// A byte-oriented companion to the existing text sink. It uses the same
/// `fqapp/downloads` save path (Downloads on Android, Save As on desktop and
/// the system share sheet on iOS), without converting ZIP bytes to text.
abstract interface class EpubSink {
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  });
}

class PlatformEpubSink implements EpubSink {
  const PlatformEpubSink({this.directoryUri, this.saveToDirectory = false});

  static const _channel = AppMethodChannel('fqapp/downloads');

  /// Optional custom export directory (Android SAF tree URI or desktop path).
  final String? directoryUri;

  /// When true on desktop, saves directly into [directoryUri] or system
  /// Downloads without forcing a Save As dialog.
  final bool saveToDirectory;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) throw const ExportWriteException('EPUB 文件为空');
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>('saveBytes', {
        'fileName': fileName,
        'bytes': bytes,
        if (directoryUri != null && directoryUri!.trim().isNotEmpty)
          'directoryUri': directoryUri!.trim(),
        if (saveToDirectory) 'saveToDirectory': true,
      });
    } on PlatformException catch (error) {
      throw ExportWriteException(
        error.message ?? '写入失败',
        error.code == 'cancelled',
      );
    } on MissingPluginException {
      throw const ExportWriteException('当前平台不支持导出 EPUB');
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

@immutable
class BookEpubExportState {
  const BookEpubExportState({
    this.running = false,
    this.building = false,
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
  final bool building;
  final bool writing;
  final bool cancelled;
  final int completed;
  final int total;

  /// Chapters that were unavailable from the selected source and omitted.
  final int failed;

  /// Detailed list of chapters that failed during this export.
  final List<ExportChapterFailure> failedChapters;

  final ExportTarget? target;
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
  bool get canCancel => running && !building && !writing;
}

/// Builds one EPUB from the selected source's fresh directory and chapter
/// loader. The caller owns source routing; this class never substitutes a
/// local-book ID for an online ID or selects a different provider on failure.
/// Missing chapters are omitted and counted. Nothing reaches the save sink
/// until a complete, validated ZIP has been built in memory.
class BookEpubExport extends ValueNotifier<BookEpubExportState> {
  BookEpubExport({
    required this.sink,
    this.timeout = const Duration(seconds: 30),
  }) : super(const BookEpubExportState());

  final EpubSink sink;
  final Duration timeout;
  int _job = 0;
  bool _disposed = false;
  Completer<void>? _cancelSignal;

  Future<void> start({
    required String bookId,
    required String title,
    String author = '',
    required Future<List<Chapter>> Function(String bookId) directoryLoader,
    required Future<String> Function(Chapter chapter) chapterLoader,
    Map<String, Uint8List> sourceResources = const {},
    Uint8List? coverBytes,
    String? coverExtension,
    Future<Uint8List?> Function(String chapterId, String url)? imageLoader,
    String? fileNameOverride,
    List<int>? chapterNumbers,
  }) async {
    if (_disposed || value.running) return;
    final job = ++_job;
    final cancelSignal = Completer<void>();
    _cancelSignal = cancelSignal;
    value = const BookEpubExportState(running: true);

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
        value = const BookEpubExportState(message: '导出失败：目录获取失败，请检查来源后重试');
      }
      return;
    }
    if (!_alive(job)) return;
    if (chapters.isEmpty) {
      value = const BookEpubExportState(message: '导出失败：没有可导出的章节');
      return;
    }
    if (chapters.length > _maxEpubExportChapters) {
      value = const BookEpubExportState(message: '导出失败：章节数量超过 EPUB 支持上限');
      return;
    }

    value = BookEpubExportState(running: true, total: chapters.length);
    final exported = <EpubExportChapter>[];
    final failedChapters = <ExportChapterFailure>[];
    var completed = 0;
    var failed = 0;
    var next = 0;
    final pending = <Future<(Chapter, String?, String?)>>[];

    Future<(Chapter, String?, String?)> load(Chapter chapter) async {
      if (!_alive(job)) return (chapter, null, null);
      try {
        final body = await chapterLoader(chapter).timeout(timeout);
        if (body.trim().isEmpty) {
          return (chapter, null, '正文为空');
        }
        final parsed = ChapterContent.fromCacheText(body);
        if (parsed.blocks.isEmpty) {
          return (chapter, null, '正文为空');
        }
        return (chapter, body, null);
      } catch (error) {
        return (chapter, null, formatExportFailureReason(error));
      }
    }

    void fillWindow() {
      while (_alive(job) && next < chapters.length && pending.length < 3) {
        final f = load(chapters[next++]);
        f.ignore();
        pending.add(f);
      }
    }

    fillWindow();
    for (var index = 0; index < chapters.length; index++) {
      if (!_alive(job)) return;
      final loaded = await Future.any<(Chapter, String?, String?)?>([
        pending.removeAt(0),
        cancelSignal.future.then((_) => null),
      ]);
      if (!_alive(job) || loaded == null) return;
      final (chapter, body, reason) = loaded;
      if (body == null) {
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
            reason: reason ?? '正文不可用',
          ),
        );
      } else {
        exported.add(
          EpubExportChapter(
            id: chapter.itemId,
            title: chapter.title,
            body: body,
          ),
        );
      }
      completed++;
      value = BookEpubExportState(
        running: true,
        completed: completed,
        total: chapters.length,
        failed: failed,
        failedChapters: List.unmodifiable(failedChapters),
      );
      fillWindow();
    }
    if (!_alive(job)) return;
    if (exported.isEmpty) {
      value = BookEpubExportState(
        failed: failed,
        failedChapters: List.unmodifiable(failedChapters),
        completed: completed,
        total: chapters.length,
        message: '导出失败：没有可用章节正文，未写入文件',
      );
      return;
    }

    value = BookEpubExportState(
      running: true,
      building: true,
      completed: completed,
      total: chapters.length,
      failed: failed,
      failedChapters: List.unmodifiable(failedChapters),
    );
    final buildTimeout = timeout < const Duration(minutes: 2)
        ? const Duration(minutes: 2)
        : timeout;
    final Uint8List bytes;
    try {
      bytes = await buildEpubArchive(
        title: title,
        author: author,
        chapters: exported,
        sourceResources: sourceResources,
        coverBytes: coverBytes,
        coverExtension: coverExtension,
        imageLoader: imageLoader,
      ).timeout(buildTimeout);
    } catch (_) {
      if (_alive(job)) {
        value = BookEpubExportState(
          failed: failed,
          failedChapters: List.unmodifiable(failedChapters),
          completed: completed,
          total: chapters.length,
          message: '导出失败：EPUB 打包或校验失败，未写入文件',
        );
      }
      return;
    }
    if (!_alive(job)) return;

    value = BookEpubExportState(
      running: true,
      writing: true,
      completed: completed,
      total: chapters.length,
      failed: failed,
      failedChapters: List.unmodifiable(failedChapters),
    );
    final ExportTarget target;
    try {
      final fileName =
          (fileNameOverride != null && fileNameOverride.trim().isNotEmpty)
          ? fileNameOverride.trim()
          : epubExportFileName(title);
      target = await sink.saveEpub(fileName: fileName, bytes: bytes);
    } catch (error) {
      if (_alive(job)) {
        final isCancelled = error is ExportWriteException && error.cancelled;
        final message = error is ExportWriteException
            ? error.cancelled
                  ? '已取消保存 EPUB，未生成可见文件'
                  : '导出失败：文件写入失败：${error.message}'
            : '导出失败：文件写入失败，请重试';
        value = BookEpubExportState(
          cancelled: isCancelled,
          failed: failed,
          failedChapters: List.unmodifiable(failedChapters),
          completed: completed,
          total: chapters.length,
          message: message,
        );
      }
      return;
    }
    if (!_alive(job)) return;
    final where = target.isPublic ? target.path : '${target.path}（应用私有目录）';
    final missing = failed == 0 ? '' : '，$failed 章正文不可用，已跳过';
    value = BookEpubExportState(
      completed: completed,
      total: chapters.length,
      failed: failed,
      failedChapters: List.unmodifiable(failedChapters),
      target: target,
      message:
          '已导出《${_plainReportTitle(title)}》${exported.length} 章$missing\n$where',
    );
  }

  void cancel() {
    if (_disposed || !value.canCancel) return;
    ++_job;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    final current = value;
    value = BookEpubExportState(
      cancelled: true,
      completed: current.completed,
      total: current.total,
      failed: current.failed,
      failedChapters: current.failedChapters,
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

@immutable
class EpubExportChapter {
  const EpubExportChapter({
    required this.id,
    required this.title,
    required this.body,
  });

  final String id;
  final String title;
  final String body;
}

@immutable
class ImportedBookEpubSource {
  const ImportedBookEpubSource({
    required this.book,
    required this.chapters,
    required this.chapterBodies,
    required this.resources,
    required this.coverBytes,
    required this.coverExtension,
  });

  final ImportedBook book;
  final List<Chapter> chapters;
  final Map<String, String> chapterBodies;
  final Map<String, Uint8List> resources;
  final Uint8List? coverBytes;
  final String? coverExtension;
}

/// Creates and validates an EPUB 3 package with a stored-first mimetype,
/// EPUB2-compatible NCX, EPUB3 XHTML navigation, OPF manifest/spine, chapters,
/// optional cover and locally available chapter images.
Future<Uint8List> buildEpubArchive({
  required String title,
  required String author,
  required List<EpubExportChapter> chapters,
  Map<String, Uint8List> sourceResources = const {},
  Uint8List? coverBytes,
  String? coverExtension,
  Future<Uint8List?> Function(String chapterId, String url)? imageLoader,
}) async {
  if (chapters.isEmpty || chapters.length > _maxEpubExportChapters) {
    throw const FormatException('EPUB章节数量无效');
  }

  final files = <String, ({Uint8List bytes, String mediaType})>{};
  var totalBytes = 0;
  void addImage(String name, Uint8List bytes, String mediaType) {
    if (bytes.isEmpty || bytes.length > _maxEpubExportImageBytes) return;
    if (totalBytes + bytes.length > _maxEpubExportBytes) {
      throw const FormatException('EPUB资源超过导出容量上限');
    }
    files[name] = (bytes: bytes, mediaType: mediaType);
    totalBytes += bytes.length;
  }

  String? coverHref;
  final safeCover = coverBytes;
  if (safeCover != null && safeCover.isNotEmpty) {
    final extension = _safeImageExtension(coverExtension ?? '', safeCover);
    if (extension != null && safeCover.length <= _maxEpubExportImageBytes) {
      coverHref = 'images/cover.$extension';
      addImage('EPUB/$coverHref', safeCover, _mediaTypeForImage(extension));
    }
  }

  final renderedChapters = <String>[];
  final chapterTitles = <String>[];
  var nextImage = 0;
  final imageHrefBySource = <String, String>{};
  for (var index = 0; index < chapters.length; index++) {
    final chapter = chapters[index];
    final safeTitle = _xmlSafe(chapter.title).trim().isEmpty
        ? '第${index + 1}章'
        : chapter.title;
    chapterTitles.add(safeTitle);
    final content = ChapterContent.fromCacheText(
      chapter.body,
    ).withoutLeadingTitle(chapter.title);
    final body = StringBuffer();
    for (final block in content.blocks) {
      switch (block) {
        case ChapterParagraph(:final text):
          body.write('<p>${_xmlText(text)}</p>\n');
        case ChapterCodeBlock(:final text):
          body.write('<pre><code>${_xmlText(text)}</code></pre>\n');
        case ChapterTableBlock(:final rows, :final headerRows):
          body.write('<table><tbody>\n');
          for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) {
            body.write('<tr>');
            for (final cell in rows[rowIndex]) {
              final tag = headerRows.contains(rowIndex) ? 'th' : 'td';
              body.write('<$tag>${_xmlText(cell)}</$tag>');
            }
            body.write('</tr>\n');
          }
          body.write('</tbody></table>\n');
        case ChapterImage(:final url, :final alt):
          final sourceKey = _imageSourceKey(url);
          if (sourceKey == null) {
            if (alt.isNotEmpty) body.write('<p>${_xmlText(alt)}</p>\n');
            continue;
          }
          var href = imageHrefBySource[sourceKey];
          if (href == null) {
            Uint8List? bytes = _localImageBytes(url, sourceResources);
            if (bytes == null && imageLoader != null) {
              try {
                bytes = await imageLoader(
                  chapter.id,
                  url,
                ).timeout(const Duration(seconds: 15));
              } catch (_) {
                bytes = null;
              }
            }
            final extension = bytes == null
                ? null
                : _sniffImageExtension(bytes);
            if (bytes == null ||
                extension == null ||
                bytes.length > _maxEpubExportImageBytes) {
              if (alt.isNotEmpty) body.write('<p>${_xmlText(alt)}</p>\n');
              continue;
            }
            href =
                'images/image_${(++nextImage).toString().padLeft(5, '0')}.$extension';
            imageHrefBySource[sourceKey] = href;
            addImage('EPUB/$href', bytes, _mediaTypeForImage(extension));
          }
          body.write(
            '<figure><img src="${_xmlAttribute('../$href')}" alt="${_xmlAttribute(alt)}"/></figure>\n',
          );
      }
    }
    final xhtml =
        '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
  <head><title>${_xmlText(safeTitle)}</title><link rel="stylesheet" type="text/css" href="../styles.css"/></head>
  <body><section epub:type="chapter"><h1>${_xmlText(safeTitle)}</h1>
${body.toString()}  </section></body>
</html>
''';
    renderedChapters.add(xhtml);
  }

  if (totalBytes > _maxEpubExportBytes) {
    throw const FormatException('EPUB资源超过导出容量上限');
  }
  final identifier = _newEpubIdentifier();
  final archive = Archive();
  archive.addFile(
    ArchiveFile.noCompress(
      'mimetype',
      _epubMimeType.length,
      utf8.encode(_epubMimeType),
    ),
  );
  archive.addFile(
    ArchiveFile.string(
      'META-INF/container.xml',
      '''<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="EPUB/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
    ),
  );
  archive.addFile(ArchiveFile.string('EPUB/styles.css', _epubStyles));
  for (var index = 0; index < chapters.length; index++) {
    final stem = 'chapter_${(index + 1).toString().padLeft(5, '0')}';
    archive.addFile(
      ArchiveFile.string('EPUB/text/$stem.xhtml', renderedChapters[index]),
    );
  }
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value.bytes));
  }

  final manifest = StringBuffer()
    ..write(
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
    )
    ..write(
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    )
    ..write('<item id="styles" href="styles.css" media-type="text/css"/>');
  for (var index = 0; index < chapters.length; index++) {
    final stem = 'chapter_${(index + 1).toString().padLeft(5, '0')}';
    manifest.write(
      '<item id="$stem" href="text/$stem.xhtml" media-type="application/xhtml+xml"/>',
    );
  }
  if (coverHref != null) {
    final extension = coverHref.split('.').last;
    manifest.write(
      '<item id="cover-image" href="$coverHref" media-type="${_mediaTypeForImage(extension)}" properties="cover-image"/>',
    );
  }
  for (final entry in files.entries) {
    if (entry.key == 'EPUB/$coverHref') continue;
    final relative = entry.key.substring('EPUB/'.length);
    final id = 'asset_${files.keys.toList().indexOf(entry.key)}';
    manifest.write(
      '<item id="$id" href="${_xmlAttribute(relative)}" media-type="${entry.value.mediaType}"/>',
    );
  }
  final chapterRefs = [
    for (var index = 0; index < chapters.length; index++)
      '<itemref idref="chapter_${(index + 1).toString().padLeft(5, '0')}"/>',
  ].join();
  final titleElement = _xmlText(title.trim().isEmpty ? '未命名书籍' : title.trim());
  final authorElement = author.trim().isEmpty
      ? ''
      : '<dc:creator>${_xmlText(author.trim())}</dc:creator>';
  final coverMeta = coverHref != null
      ? '<meta name="cover" content="cover-image"/>'
      : '';
  final modified =
      '${DateTime.now().toUtc().toIso8601String().split('.').first}Z';
  archive.addFile(
    ArchiveFile.string(
      'EPUB/content.opf',
      '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0" unique-identifier="book-id" xml:lang="zh-CN">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">$identifier</dc:identifier><dc:title>$titleElement</dc:title>$authorElement<dc:language>zh-CN</dc:language><meta property="dcterms:modified">$modified</meta>$coverMeta</metadata>
  <manifest>${manifest.toString()}</manifest>
  <spine toc="ncx">$chapterRefs</spine>
</package>''',
    ),
  );
  archive.addFile(
    ArchiveFile.string(
      'EPUB/nav.xhtml',
      '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN"><head><title>目录</title></head><body><nav epub:type="toc" id="toc"><h1>目录</h1><ol>
${[for (var index = 0; index < chapters.length; index++) '<li><a href="text/chapter_${(index + 1).toString().padLeft(5, '0')}.xhtml">${_xmlText(chapterTitles[index])}</a></li>'].join('\n')}
</ol></nav></body></html>''',
    ),
  );
  archive.addFile(
    ArchiveFile.string('EPUB/toc.ncx', '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="$identifier"/><meta name="dtb:depth" content="1"/><meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head><docTitle><text>$titleElement</text></docTitle><navMap>
${[for (var index = 0; index < chapters.length; index++) '<navPoint id="navPoint-${index + 1}" playOrder="${index + 1}"><navLabel><text>${_xmlText(chapterTitles[index])}</text></navLabel><content src="text/chapter_${(index + 1).toString().padLeft(5, '0')}.xhtml"/></navPoint>'].join('\n')}
</navMap></ncx>'''),
  );

  final zipBytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
  if (zipBytes.isEmpty || zipBytes.length > _maxEpubExportBytes) {
    throw const FormatException('EPUB ZIP 大小无效');
  }
  _validateEpubArchive(zipBytes, expectedChapters: chapters.length);
  return zipBytes;
}

void _validateEpubArchive(Uint8List bytes, {required int expectedChapters}) {
  final archive = ZipDecoder().decodeBytes(bytes, verify: true);
  if (archive.isEmpty ||
      archive.first.name != 'mimetype' ||
      archive.first.compression != CompressionType.none ||
      utf8.decode(archive.first.content) != _epubMimeType) {
    throw const FormatException('EPUB mimetype ZIP 项无效');
  }
  final entries = <String, ArchiveFile>{};
  for (final entry in archive) {
    if (!entry.isFile || entries.containsKey(entry.name)) {
      throw const FormatException('EPUB ZIP 项重复或无效');
    }
    entries[entry.name] = entry;
  }
  for (final path in const [
    'META-INF/container.xml',
    'EPUB/content.opf',
    'EPUB/nav.xhtml',
    'EPUB/toc.ncx',
  ]) {
    if (entries[path] == null) throw FormatException('EPUB 缺少 $path');
  }
  XmlDocument.parse(utf8.decode(entries['META-INF/container.xml']!.content));
  XmlDocument.parse(utf8.decode(entries['EPUB/content.opf']!.content));
  XmlDocument.parse(utf8.decode(entries['EPUB/nav.xhtml']!.content));
  XmlDocument.parse(utf8.decode(entries['EPUB/toc.ncx']!.content));
  for (var index = 0; index < expectedChapters; index++) {
    final path =
        'EPUB/text/chapter_${(index + 1).toString().padLeft(5, '0')}.xhtml';
    final chapter = entries[path];
    if (chapter == null) throw FormatException('EPUB 缺少 $path');
    XmlDocument.parse(utf8.decode(chapter.content));
  }
}

Uint8List? _localImageBytes(String url, Map<String, Uint8List> resources) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'epub-resource' ||
      uri.hasAuthority ||
      uri.hasQuery ||
      uri.hasFragment ||
      !uri.path.startsWith('/')) {
    return null;
  }
  try {
    final path = Uri.decodeComponent(uri.path.substring(1));
    if (!isReaderEpubResourcePath(path)) return null;
    return resources[path];
  } on FormatException {
    return null;
  }
}

String? _imageSourceKey(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (uri.scheme == 'epub-resource' && !uri.hasAuthority) {
    final path = _localResourcePath(uri);
    return path == null ? null : 'resource:$path';
  }
  if (uri.scheme == 'http' || uri.scheme == 'https') return 'url:$raw';
  return null;
}

String? _localResourcePath(Uri uri) {
  if (!uri.path.startsWith('/') || uri.hasQuery || uri.hasFragment) return null;
  try {
    final path = Uri.decodeComponent(uri.path.substring(1));
    return isReaderEpubResourcePath(path) ? path : null;
  } on FormatException {
    return null;
  }
}

String? _sniffImageExtension(Uint8List bytes) =>
    _sniffOnlyImageExtension(bytes);

String? _safeImageExtension(String declaredExtension, Uint8List bytes) {
  final detected = _sniffOnlyImageExtension(bytes);
  if (detected == null) return null;
  final declared = declaredExtension.toLowerCase();
  if (declared.isNotEmpty &&
      declared != detected &&
      !(declared == 'jpeg' && detected == 'jpg')) {
    return null;
  }
  return detected;
}

String? _sniffOnlyImageExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47) {
    return 'png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'jpg';
  }
  if (bytes.length >= 6 &&
      (String.fromCharCodes(bytes.take(6)) == 'GIF87a' ||
          String.fromCharCodes(bytes.take(6)) == 'GIF89a')) {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'webp';
  }
  final prefix = utf8
      .decode(
        bytes.take(min(bytes.length, 256)).toList(growable: false),
        allowMalformed: true,
      )
      .trimLeft();
  if (prefix.startsWith('<svg') ||
      prefix.startsWith('<?xml') && prefix.contains('<svg')) {
    return 'svg';
  }
  return null;
}

String _mediaTypeForImage(String extension) => switch (extension) {
  'png' => 'image/png',
  'jpg' || 'jpeg' => 'image/jpeg',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  'svg' => 'image/svg+xml',
  'avif' => 'image/avif',
  _ => 'application/octet-stream',
};

String _newEpubIdentifier() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String _xmlText(String value) => _xmlSafe(
  value,
).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String _xmlAttribute(String value) =>
    _xmlText(value).replaceAll('"', '&quot;').replaceAll("'", '&apos;');

String _xmlSafe(String value) => String.fromCharCodes([
  for (final rune in value.runes)
    if (rune == 0x9 ||
        rune == 0xa ||
        rune == 0xd ||
        (rune >= 0x20 && rune <= 0xd7ff) ||
        (rune >= 0xe000 && rune <= 0xfffd && rune != 0xfffe) ||
        (rune >= 0x10000 && rune <= 0x10ffff))
      rune,
]);

String _plainReportTitle(String title) =>
    title.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim().ifEmpty('未命名书籍');

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// Keeps a safe extension and caps the suggested stem by Unicode code point.
String epubExportFileName(String title) {
  var stem = title
      .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
  if (stem.isEmpty) stem = 'book';
  final runes = stem.runes.toList();
  if (runes.length > 80) {
    stem = String.fromCharCodes(runes.take(80)).trimRight();
  }
  return '$stem.epub';
}

const _epubStyles = '''
body { font-family: serif; line-height: 1.75; margin: 5%; }
h1 { font-size: 1.35em; margin: 0 0 1.4em; }
p { text-indent: 2em; margin: 0 0 .8em; white-space: pre-wrap; }
pre { white-space: pre-wrap; font-family: monospace; }
table { border-collapse: collapse; max-width: 100%; }
th, td { border: 1px solid #888; padding: .25em .4em; }
figure { margin: 1em 0; text-align: center; }
img { height: auto; max-width: 100%; }
''';

/// Reads the real imported-book chapter files and retained EPUB publication.
/// This path is intentionally local-only: online books are exported by the
/// cache-page loader, preserving their source routing and cache semantics.
Future<ImportedBookEpubSource?> loadImportedBookEpubSource(
  ImportedBookStore store,
  String bookId,
) async {
  final book = await store.book(bookId);
  if (book == null || (book.format != 'epub' && book.format != 'txt')) {
    return null;
  }

  List<String>? sourceChapterBodies;
  List<int>? sourceSpineOrder;
  Map<String, Uint8List> sourceResources = const {};
  if (book.format == 'epub') {
    final sourcePath = '${book.directory}${Platform.pathSeparator}source.epub';
    // The imported directory already contains source.epub. Avoid preparing or
    // mutating the reader's derived publication cache during export.
    try {
      final sourceFile = File(sourcePath);
      if (await sourceFile.exists()) {
        final sourceBytes = await sourceFile.readAsBytes();
        if (book.sourceSha256 != null &&
                sha256.convert(sourceBytes).toString() != book.sourceSha256 ||
            book.sourceByteLength != null &&
                sourceBytes.length != book.sourceByteLength) {
          throw const FormatException('保留的 EPUB 原书文档与导入记录不匹配');
        }
        final sourceData = await Isolate.run<Map<String, Object?>>(() {
          final parsed = parseImportedBookBytes(
            fileName: 'source.epub',
            bytes: sourceBytes,
          );
          return {
            'chapters': [for (final chapter in parsed.chapters) chapter.text],
            'spine': [
              for (final section in parsed.epub!.sections) section.spineIndex,
            ],
            'resources': parsed.epub?.resources ?? const <String, Uint8List>{},
          };
        });
        sourceChapterBodies = (sourceData['chapters'] as List).cast<String>();
        final order = (sourceData['spine'] as List).cast<int>()..sort();
        if (order.length == book.chapters.length &&
            order.toSet().length == order.length &&
            order.every(
              (index) => index >= 0 && index < book.chapters.length,
            ) &&
            sourceChapterBodies.length == book.chapters.length) {
          sourceSpineOrder = order;
        } else {
          sourceChapterBodies = null;
        }
        sourceResources = (sourceData['resources'] as Map)
            .cast<String, Uint8List>();
      }
    } catch (_) {
      // The preserved chapter files remain an independent readable source.
    }
  }

  final result = <Chapter>[];
  final chapterBodies = <String, String>{};
  final order =
      sourceSpineOrder ??
      List<int>.generate(book.chapters.length, (index) => index);
  for (final index in order) {
    final chapter = book.chapters[index];
    try {
      chapterBodies[chapter.itemId] = await store.chapterText(
        bookId,
        chapter.itemId,
      );
      result.add(chapter);
    } catch (_) {
      if (sourceChapterBodies != null && index < sourceChapterBodies.length) {
        chapterBodies[chapter.itemId] = sourceChapterBodies[index];
        result.add(chapter);
      }
    }
  }
  if (result.isEmpty) return null;

  Uint8List? coverBytes;
  String? coverExtension;
  final coverPath = book.coverPath;
  if (coverPath != null) {
    try {
      final coverFile = File(coverPath);
      if (await coverFile.exists()) {
        coverBytes = await coverFile.readAsBytes();
        coverExtension = coverFile.path.split('.').last.toLowerCase();
      }
    } catch (_) {
      coverBytes = null;
    }
  }
  return ImportedBookEpubSource(
    book: book,
    chapters: result,
    chapterBodies: Map.unmodifiable(chapterBodies),
    resources: sourceResources,
    coverBytes: coverBytes,
    coverExtension: coverExtension,
  );
}
