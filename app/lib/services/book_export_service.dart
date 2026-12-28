import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/legado_book_source.dart';
import '../models/media_item.dart';
import '../models/shuqi_book.dart';
import '../models/text_replacement_rule.dart';
import 'api_client.dart';
import 'backend_transport.dart';
import 'book_epub_export.dart';
import 'book_txt_export.dart';
import 'book_updates.dart';
import 'chapter_cache_store.dart';
import 'chapter_download_source.dart';
import 'chapter_text_formatter.dart';
import 'export_directory_preferences.dart';
import 'imported_book_store.dart';
import 'legado_book_service.dart';
import 'legado_reader_bridge.dart';
import 'legado_source_store.dart';
import 'library_store.dart';
import 'platform_channel.dart';
import 'plugin_manager.dart';
import 'poster_cache.dart';
import 'reader_chapter_order.dart';
import 'shelf_cover_store.dart';
import 'txt_text_pipeline.dart';
import 'shuqi_reader_source.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';
import 'transient_retry.dart';

enum BookExportFormat {
  txt,
  epub;

  String get label => switch (this) {
    BookExportFormat.txt => 'TXT',
    BookExportFormat.epub => 'EPUB',
  };

  String get extension => switch (this) {
    BookExportFormat.txt => 'txt',
    BookExportFormat.epub => 'epub',
  };

  String get mimeType => switch (this) {
    BookExportFormat.txt => 'text/plain',
    BookExportFormat.epub => 'application/epub+zip',
  };
}

enum BookExportRangeMode { all, cached, custom }

/// User-selected chapter slice for exporting a novel.
@immutable
class BookExportRange {
  const BookExportRange.all()
    : mode = BookExportRangeMode.all,
      startChapter = null,
      endChapter = null;

  const BookExportRange.cached()
    : mode = BookExportRangeMode.cached,
      startChapter = null,
      endChapter = null;

  const BookExportRange.custom({required int start, required int end})
    : mode = BookExportRangeMode.custom,
      startChapter = start,
      endChapter = end;

  final BookExportRangeMode mode;

  /// 1-based inclusive start chapter index when [mode] is [BookExportRangeMode.custom].
  final int? startChapter;

  /// 1-based inclusive end chapter index when [mode] is [BookExportRangeMode.custom].
  final int? endChapter;

  /// Returns an error description if this range cannot be applied to [totalChapters].
  String? validate(int totalChapters, {required int cachedCount}) {
    if (totalChapters <= 0) return '本书暂无可导出的章节';
    return switch (mode) {
      BookExportRangeMode.all => null,
      BookExportRangeMode.cached => cachedCount <= 0 ? '本书暂无已缓存章节' : null,
      BookExportRangeMode.custom => _validateCustom(totalChapters),
    };
  }

  String? _validateCustom(int totalChapters) {
    final start = startChapter;
    final end = endChapter;
    if (start == null || end == null) return '请输入有效的起止章节号';
    if (start < 1 || end < 1) return '章节号不能小于 1';
    if (start > totalChapters || end > totalChapters) {
      return '章节号不能超过总章数（$totalChapters）';
    }
    if (start > end) return '起始章节不能大于结束章节';
    return null;
  }

  /// Selects the ordered chapter subset and each chapter's 1-based catalog ordinal.
  ({List<Chapter> chapters, List<int> chapterNumbers}) selectChapters(
    List<Chapter> allChapters,
    Set<String> cachedIds, {
    bool allCached = false,
  }) {
    if (allChapters.isEmpty) {
      return (chapters: const [], chapterNumbers: const []);
    }
    switch (mode) {
      case BookExportRangeMode.all:
        return (
          chapters: List<Chapter>.unmodifiable(allChapters),
          chapterNumbers: List<int>.unmodifiable([
            for (var i = 0; i < allChapters.length; i++) i + 1,
          ]),
        );
      case BookExportRangeMode.cached:
        if (allCached) {
          return (
            chapters: List<Chapter>.unmodifiable(allChapters),
            chapterNumbers: List<int>.unmodifiable([
              for (var i = 0; i < allChapters.length; i++) i + 1,
            ]),
          );
        }
        final selected = <Chapter>[];
        final ordinals = <int>[];
        for (var i = 0; i < allChapters.length; i++) {
          final chapter = allChapters[i];
          if (cachedIds.contains(chapter.itemId)) {
            selected.add(chapter);
            ordinals.add(i + 1);
          }
        }
        return (
          chapters: List<Chapter>.unmodifiable(selected),
          chapterNumbers: List<int>.unmodifiable(ordinals),
        );
      case BookExportRangeMode.custom:
        final start = (startChapter ?? 1).clamp(1, allChapters.length);
        final end = (endChapter ?? allChapters.length).clamp(
          start,
          allChapters.length,
        );
        return (
          chapters: List<Chapter>.unmodifiable(
            allChapters.sublist(start - 1, end),
          ),
          chapterNumbers: List<int>.unmodifiable([
            for (var i = start; i <= end; i++) i,
          ]),
        );
    }
  }

  /// Builds a clean filename with range suffix when exporting a partial slice.
  String fileNameFor(
    String title,
    BookExportFormat format, {
    required int totalChapters,
    required int selectedCount,
  }) {
    final baseName = switch (format) {
      BookExportFormat.txt => exportFileName(title),
      BookExportFormat.epub => epubExportFileName(title),
    };
    final ext = '.${format.extension}';
    final stem = baseName.endsWith(ext)
        ? baseName.substring(0, baseName.length - ext.length)
        : baseName;
    final suffix = switch (mode) {
      BookExportRangeMode.all => '',
      BookExportRangeMode.cached => selectedCount < totalChapters ? '_已缓存' : '',
      BookExportRangeMode.custom =>
        (startChapter != null &&
                endChapter != null &&
                (startChapter != 1 || endChapter != totalChapters))
            ? (startChapter == endChapter
                  ? '_第$startChapter章'
                  : '_第$startChapter-$endChapter章')
            : '',
    };
    return '$stem$suffix$ext';
  }
}

@immutable
class BookExportCover {
  const BookExportCover({required this.bytes, required this.extension});

  final Uint8List bytes;
  final String extension;
}

/// Loads and normalizes a book's cover image bytes for EPUB embedding.
///
/// Always returns `null` on failure so a missing or unreachable cover never
/// prevents the user from exporting a book.
Future<BookExportCover?> loadBookExportCoverBytes(String? rawCover) async {
  final cover = rawCover?.trim() ?? '';
  if (cover.isEmpty) return null;
  try {
    Uint8List? bytes;
    if (cover.startsWith('http://') || cover.startsWith('https://')) {
      final file = await PosterCache.instance
          .getSingleFile(cover)
          .timeout(const Duration(seconds: 15));
      if (await file.exists() && await file.length() <= 16 * 1024 * 1024) {
        bytes = await file.readAsBytes();
      }
    } else if (cover.startsWith('/src/') || cover.startsWith('src/')) {
      final url = ApiClient.instance.absoluteUrl(cover);
      if (url.startsWith('http://') || url.startsWith('https://')) {
        final file = await PosterCache.instance
            .getSingleFile(url)
            .timeout(const Duration(seconds: 15));
        if (await file.exists() && await file.length() <= 16 * 1024 * 1024) {
          bytes = await file.readAsBytes();
        }
      }
    } else {
      final path = cover.startsWith('file://')
          ? Uri.tryParse(cover)?.toFilePath()
          : cover;
      if (path != null && path.isNotEmpty) {
        final file = File(path);
        if (await file.exists() && await file.length() <= 16 * 1024 * 1024) {
          bytes = await file.readAsBytes();
        }
      }
    }
    if (bytes == null || bytes.isEmpty) return null;
    return await _normalizeEpubCoverBytes(bytes);
  } catch (_) {
    return null;
  }
}

Future<BookExportCover?> _normalizeEpubCoverBytes(Uint8List bytes) async {
  if (bytes.isEmpty) return null;
  final directExt = _sniffUniversalEpubCoverExtension(bytes);
  if (directExt != null) {
    return BookExportCover(bytes: bytes, extension: directExt);
  }
  // WebP / other image formats: transcode to JPEG/PNG for broad EPUB reader compatibility.
  if (bytes.length <= ShelfCoverStore.maxCoverBytes) {
    try {
      final normalized = await ShelfCoverStore.normalizeCoverBytes(bytes);
      return BookExportCover(
        bytes: normalized.bytes,
        extension: normalized.extension,
      );
    } catch (_) {
      return null;
    }
  }
  return null;
}

bool _hasUsableChapterBody(String rawText, String chapterTitle) {
  if (rawText.trim().isEmpty) return false;
  try {
    if (exportChapterBody(rawText, chapterTitle: chapterTitle) != null) {
      return true;
    }
    return ChapterContent.fromCacheText(rawText).blocks.isNotEmpty;
  } on FormatException {
    return false;
  }
}

String? _sniffUniversalEpubCoverExtension(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return 'png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'jpg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'gif';
  }
  return null;
}

/// Resolved book catalog and source-specific loaders ready for exporting.
class BookExportCatalog {
  const BookExportCatalog({
    required this.readerId,
    required this.title,
    required this.author,
    required this.cover,
    required this.chapters,
    required this.cachedChapterIds,
    required this.isLocal,
    required this.offlineFallback,
    required this.chapterLoader,
    this.sourceResources = const {},
    this.sourceResourcesLoader,
    this.localCoverBytes,
    this.localCoverExtension,
    this.localCoverLoader,
    this.imageLoader,
  });

  final String readerId;
  final String title;
  final String author;
  final String cover;
  final List<Chapter> chapters;
  final Set<String> cachedChapterIds;
  final bool isLocal;
  final bool offlineFallback;
  final Future<String> Function(Chapter chapter, BackendRequest request)
  chapterLoader;
  final Map<String, Uint8List> sourceResources;
  final Future<Map<String, Uint8List>> Function()? sourceResourcesLoader;
  final Uint8List? localCoverBytes;
  final String? localCoverExtension;
  final Future<BookExportCover?> Function()? localCoverLoader;
  final Future<Uint8List?> Function(String chapterId, String url)? imageLoader;

  int get cachedCount => isLocal
      ? chapters.length
      : chapters.where((c) => cachedChapterIds.contains(c.itemId)).length;
}

/// Resolves chapters, cache status, and auto-fetch loaders for any novel source
/// (local imported, Fanqie, Shuqi, WASM plugin, or Legado).
class BookExportSourceResolver {
  const BookExportSourceResolver._();

  static Future<BookExportCatalog> loadCatalog({
    required MediaItem item,
    String? authorOverride,
    String? coverOverride,
    List<Chapter>? initialChapters,
    bool refreshDirectory = false,
    Future<List<Chapter>> Function()? directoryLoader,
    Set<String>? initialCachedChapterIds,
    ChapterCacheStore? cacheStore,
  }) async {
    final title = item.title.trim().isEmpty ? '未命名书籍' : item.title.trim();
    final author = (authorOverride?.trim().isNotEmpty == true)
        ? authorOverride!.trim()
        : item.author.trim();
    final cover = (coverOverride?.trim().isNotEmpty == true)
        ? coverOverride!.trim()
        : item.cover.trim();

    if (ImportedBookStore.isLocalBookId(item.id)) {
      return _loadLocalCatalog(
        item: item,
        title: title,
        author: author,
        cover: cover,
      );
    }

    final cache = cacheStore ?? ChapterCacheStore.instance;
    final contentId = item.seriesId ?? item.id;
    final readerId = historyStorageKeyFor(
      contentId,
      'book',
      source: item.source,
    );
    final cachedIds =
        initialCachedChapterIds ?? await cache.cachedChapterIds(readerId);

    // Load Legado source metadata if needed so both directory and chapters share it.
    LegadoBookItem? legadoBook;
    LegadoBookSource? legadoSource;
    Map<String, LegadoChapterItem>? legadoChapterMap;

    List<Chapter>? chapters =
        (!refreshDirectory &&
            initialChapters != null &&
            initialChapters.isNotEmpty)
        ? List<Chapter>.from(initialChapters)
        : null;
    var offlineFallback = false;

    if (LegadoReaderBridge.isLegadoItem(item)) {
      await LegadoSourceStore.instance.init();
      legadoBook = await LegadoReaderBridge.loadRememberedBook(item.id);
      if (legadoBook != null) {
        legadoSource =
            LegadoSourceStore.instance.findByUrl(legadoBook.sourceUrl) ??
            LegadoSourceStore.instance.findByKey(item.source);
      }
      if (legadoBook != null && legadoSource != null) {
        try {
          final toc = await LegadoBookService.instance.toc(
            legadoSource,
            legadoBook,
          );
          legadoChapterMap = {for (final c in toc) c.chapterId: c};
          chapters ??= [
            for (final c in toc)
              Chapter(itemId: c.chapterId, title: c.title, volumeName: ''),
          ];
        } catch (_) {
          // Fall back to cached catalog below if offline.
        }
      }
    } else if (chapters == null) {
      try {
        if (directoryLoader != null) {
          chapters = await directoryLoader();
        } else if (item.source == shuqiSourceId ||
            shuqiBookIdFromReaderId(readerId) != null) {
          final rawId = shuqiBookIdFromReaderId(readerId) ?? contentId;
          chapters = await loadShuqiDirectory(rawId);
        } else {
          chapters = await loadBookDirectory(contentId, source: item.source);
        }
      } catch (_) {
        // Fall back to cached catalog below if offline.
      }
    }

    if ((chapters == null || chapters.isEmpty) &&
        initialChapters != null &&
        initialChapters.isNotEmpty) {
      chapters = List.of(initialChapters);
      offlineFallback = true;
    }
    if (chapters == null || chapters.isEmpty) {
      final cachedBook =
          await cache.cachedBook(readerId) ??
          await cache.savedCatalogue(readerId);
      if (cachedBook != null && cachedBook.chapters.isNotEmpty) {
        chapters = List<Chapter>.from(cachedBook.chapters);
        offlineFallback = true;
      } else {
        throw StateError('目录获取失败，请检查网络后重试');
      }
    }

    await ReaderChapterOrder.instance.load();
    final ordered = ReaderChapterOrder.instance.chapters(readerId, chapters);
    final writeToken = cache.writeToken(readerId);
    var savedBookCatalog = false;
    // Persisted CachedBook catalogues MUST remain in source order so
    // ReaderChapterOrder does not double-reverse on subsequent opens.
    final catalogBook = CachedBook(
      id: readerId,
      title: title,
      cover: cover,
      chapters: List<Chapter>.unmodifiable(chapters),
    );

    Future<String> fetchOnline(Chapter chapter, BackendRequest request) async {
      if (LegadoReaderBridge.isLegadoItem(item)) {
        final src = legadoSource;
        final book = legadoBook;
        final map = legadoChapterMap;
        if (src == null || book == null || map == null) {
          throw StateError('书源信息不可用');
        }
        final entry = map[chapter.itemId];
        if (entry == null) throw StateError('未找到章节地址');
        final content = await LegadoBookService.instance.content(
          src,
          book,
          entry,
        );
        final text = content.paragraphs.isNotEmpty
            ? content.paragraphs.join('\n')
            : content.rawText;
        if (text.trim().isEmpty) throw StateError('章节正文为空');
        return text;
      }

      final shuqiId = shuqiBookIdFromReaderId(readerId);
      if (shuqiId != null || item.source == shuqiSourceId) {
        final rawBookId = shuqiId ?? contentId;
        return ApiClient.instance.withCancellation(
          request,
          () => loadShuqiChapter(rawBookId, chapter),
        );
      }

      if (!PluginManager.instance.usesCore(item.source)) {
        final plugin = PluginManager.instance.resolvePluginForItemSource(
          item.source,
        );
        if (plugin == null) {
          throw StateError('找不到书源插件：${item.source}');
        }
        final content = await PluginManager.instance.content(
          plugin,
          contentId,
          chapter.itemId,
        );
        final text = content.paragraphs.join('\n').trim();
        if (text.isEmpty) throw StateError('章节正文为空');
        return text;
      }

      return ApiClient.instance.withCancellation(
        request,
        () => loadChapterForDownload(chapter),
      );
    }

    Future<String> loadChapter(Chapter chapter, BackendRequest request) async {
      if (request.isCancelled) {
        throw BackendRequestAborted('export_cancelled');
      }
      // 1. Read from local chapter cache first.
      final cachedText = await cache.read(
        bookId: readerId,
        chapterId: chapter.itemId,
      );
      if (cachedText != null &&
          _hasUsableChapterBody(cachedText, chapter.title)) {
        return cachedText;
      }
      if (request.isCancelled) {
        throw BackendRequestAborted('export_cancelled');
      }
      // 2. Auto-fetch uncached chapter with transient retry.
      final fetched = await retryTransient(
        () => fetchOnline(chapter, request),
        attempts: 2,
        shouldRetry: (error) =>
            !request.isCancelled && isTransientNetworkFailure(error),
      );
      if (!_hasUsableChapterBody(fetched, chapter.title)) {
        throw StateError('章节正文为空');
      }
      // 3. Best-effort non-pinned write-back into cache so retries / reading reuse it.
      try {
        if (!savedBookCatalog) {
          savedBookCatalog = true;
          await cache.saveBookIfCurrent(catalogBook, token: writeToken);
        }
        await cache.writeIfCurrent(
          bookId: readerId,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: fetched,
          token: writeToken,
          pinned: false,
        );
      } catch (_) {
        // Cache write errors must never fail the user's export.
      }
      return fetched;
    }

    return BookExportCatalog(
      readerId: readerId,
      title: title,
      author: author,
      cover: cover,
      chapters: ordered,
      cachedChapterIds: cachedIds,
      isLocal: false,
      offlineFallback: offlineFallback,
      chapterLoader: loadChapter,
      imageLoader: (chapterId, url) =>
          cache.offlineIllustration(readerId, chapterId, url),
    );
  }

  static Future<BookExportCatalog> _loadLocalCatalog({
    required MediaItem item,
    required String title,
    required String author,
    required String cover,
  }) async {
    final store = ImportedBookStore.instance;
    final book = await store.book(item.id);
    if (book == null) {
      throw StateError('找不到该本地书籍的数据');
    }
    if (book.format.toLowerCase() == 'pdf') {
      throw StateError('PDF 本地书籍暂不支持导出为 TXT 或 EPUB');
    }
    final chapters = [
      for (final chapter in book.chapters)
        Chapter(
          itemId: chapter.itemId,
          title: chapter.title,
          volumeName: chapter.volumeName,
        ),
    ];
    if (chapters.isEmpty) {
      throw StateError('本地书籍没有可导出的章节');
    }
    final resolvedTitle = book.title.trim().isNotEmpty
        ? book.title.trim()
        : title;
    final resolvedAuthor = author.isNotEmpty ? author : book.author.trim();
    final resolvedCover = cover.isNotEmpty ? cover : (book.coverPath ?? '');
    final isEpubSource = book.format.toLowerCase() == 'epub';
    Future<ImportedBookEpubSource?>? epubSourceFuture;
    Future<ImportedBookEpubSource?> loadEpubSource() {
      return epubSourceFuture ??= loadImportedBookEpubSource(store, item.id);
    }

    return BookExportCatalog(
      readerId: book.id,
      title: resolvedTitle,
      author: resolvedAuthor,
      cover: resolvedCover,
      chapters: chapters,
      cachedChapterIds: {for (final c in chapters) c.itemId},
      isLocal: true,
      offlineFallback: false,
      sourceResourcesLoader: isEpubSource
          ? () async => (await loadEpubSource())?.resources ?? const {}
          : null,
      localCoverLoader: isEpubSource
          ? () async {
              final raw = (await loadEpubSource())?.coverBytes;
              if (raw == null || raw.isEmpty) return null;
              return _normalizeEpubCoverBytes(raw);
            }
          : null,
      chapterLoader: (chapter, request) async {
        if (request.isCancelled) {
          throw BackendRequestAborted('export_cancelled');
        }
        final text = await store.chapterText(book.id, chapter.itemId);
        if (text.trim().isEmpty) {
          throw StateError('本地章节正文不可用');
        }
        return text;
      },
    );
  }
}

/// Wraps a [TxtSink] / [ByteTxtSink] so we can retain saved bytes (up to 32 MiB)
/// for optional in-app opening right after export completes.
class CapturingTxtSink implements TxtSink {
  CapturingTxtSink._(this.inner);

  factory CapturingTxtSink(TxtSink inner) {
    if (inner is ByteTxtSink) {
      return _CapturingByteTxtSink(inner, inner as ByteTxtSink);
    }
    return CapturingTxtSink._(inner);
  }

  static const _maxCapturedBytes = 32 * 1024 * 1024;
  final TxtSink inner;
  Uint8List? lastBytes;
  String? lastFileName;

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    lastFileName = fileName;
    final encoded = Uint8List.fromList(utf8.encode(text));
    if (encoded.length <= _maxCapturedBytes) {
      lastBytes = encoded;
    }
    return inner.saveText(fileName: fileName, text: text);
  }
}

class _CapturingByteTxtSink extends CapturingTxtSink implements ByteTxtSink {
  _CapturingByteTxtSink(super.inner, this._byteInner) : super._();

  final ByteTxtSink _byteInner;

  @override
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    lastFileName = fileName;
    if (bytes.length <= CapturingTxtSink._maxCapturedBytes) {
      lastBytes = bytes;
    }
    return _byteInner.saveBytes(fileName: fileName, bytes: bytes);
  }
}

/// Wraps an [EpubSink] so we retain the saved EPUB bytes (up to 32 MiB) for
/// optional in-app opening right after export completes.
class CapturingEpubSink implements EpubSink {
  CapturingEpubSink(this.inner);

  static const _maxCapturedBytes = 32 * 1024 * 1024;
  final EpubSink inner;
  Uint8List? lastBytes;
  String? lastFileName;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    lastFileName = fileName;
    if (bytes.length <= _maxCapturedBytes) {
      lastBytes = bytes;
    }
    return inner.saveEpub(fileName: fileName, bytes: bytes);
  }
}

enum OpenExportedFileStatus { opened, noApp, failed }

@immutable
class OpenExportedFileResult {
  const OpenExportedFileResult({required this.status, this.message});

  final OpenExportedFileStatus status;
  final String? message;
}

/// Opens an exported file via the platform's native handler (`fqapp/downloads`).
class PlatformExportFiles {
  const PlatformExportFiles._();

  static const _channel = AppMethodChannel('fqapp/downloads');

  static Future<OpenExportedFileResult> openExportedFile(
    ExportTarget target, {
    required BookExportFormat format,
  }) async {
    try {
      await _channel.invokeMethod<dynamic>('openFile', {
        'path': target.path,
        if (target.uri != null && target.uri!.isNotEmpty) 'uri': target.uri,
        'mimeType': format.mimeType,
      });
      return const OpenExportedFileResult(
        status: OpenExportedFileStatus.opened,
      );
    } on PlatformException catch (error) {
      if (error.code == 'no_app' || error.code == 'no_uri') {
        return OpenExportedFileResult(
          status: OpenExportedFileStatus.noApp,
          message: error.message ?? '系统未安装可打开此类型文件的应用',
        );
      }
      return OpenExportedFileResult(
        status: OpenExportedFileStatus.failed,
        message: error.message ?? '无法打开文件',
      );
    } on MissingPluginException {
      return const OpenExportedFileResult(
        status: OpenExportedFileStatus.noApp,
        message: '当前平台不支持直接调用外部应用打开',
      );
    } catch (error) {
      return OpenExportedFileResult(
        status: OpenExportedFileStatus.failed,
        message: '无法打开文件：${formatExportFailureReason(error)}',
      );
    }
  }
}

@immutable
class BookExportProgress {
  const BookExportProgress({
    this.running = false,
    this.preparingCover = false,
    this.building = false,
    this.writing = false,
    this.completed = 0,
    this.total = 0,
    this.failed = 0,
    this.failedChapters = const [],
    this.target,
    this.message,
  });

  final bool running;
  final bool preparingCover;
  final bool building;
  final bool writing;
  final int completed;
  final int total;
  final int failed;
  final List<ExportChapterFailure> failedChapters;
  final ExportTarget? target;
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
  bool get canCancel => running && !building && !writing;
}

@immutable
class BookExportResult {
  const BookExportResult({
    required this.succeeded,
    required this.cancelled,
    required this.format,
    required this.title,
    required this.exportedCount,
    required this.totalSelected,
    required this.failedChapters,
    required this.message,
    this.target,
    this.exportedBytes,
    this.fileName,
    this.txtEncoding,
  });

  final bool succeeded;
  final bool cancelled;
  final BookExportFormat format;
  final String title;
  final int exportedCount;
  final int totalSelected;
  final List<ExportChapterFailure> failedChapters;
  final String message;
  final ExportTarget? target;
  final Uint8List? exportedBytes;
  final String? fileName;
  final TxtEncoding? txtEncoding;
}

/// Unified controller that runs either [BookTxtExport] or [BookEpubExport] for
/// a resolved [BookExportCatalog] + [BookExportRange] + remembered directory.
class BookExportRunner extends ValueNotifier<BookExportProgress> {
  BookExportRunner({
    this.txtSinkFactory,
    this.epubSinkFactory,
    this.coverLoader,
    this.readingBodyTransformer,
    this.timeout = const Duration(seconds: 30),
  }) : super(const BookExportProgress());

  final TxtSink Function(ExportDirectorySelection directory)? txtSinkFactory;
  final EpubSink Function(ExportDirectorySelection directory)? epubSinkFactory;
  final Future<BookExportCover?> Function(String? rawCover)? coverLoader;
  final Future<ChapterContent> Function(Chapter chapter, String rawText)?
  readingBodyTransformer;
  final Duration timeout;

  BackendRequest? _request;
  BookTxtExport? _txtExport;
  BookEpubExport? _epubExport;
  Completer<void>? _cancelSignal;
  bool _cancelled = false;
  bool _disposed = false;

  Future<BookExportResult> run({
    required BookExportCatalog catalog,
    required BookExportFormat format,
    required BookExportRange range,
    required ExportDirectorySelection directory,
    TxtExportOptions txtOptions = const TxtExportOptions(),
    String Function(String)? reserveFileName,
  }) async {
    final selection = range.selectChapters(
      catalog.chapters,
      catalog.cachedChapterIds,
      allCached: catalog.isLocal,
    );
    if (selection.chapters.isEmpty) {
      const msg = '导出失败：所选范围内没有可导出的章节';
      _emit(const BookExportProgress(message: msg));
      return BookExportResult(
        succeeded: false,
        cancelled: false,
        format: format,
        title: catalog.title,
        exportedCount: 0,
        totalSelected: 0,
        failedChapters: const [],
        message: msg,
        txtEncoding: format == BookExportFormat.txt
            ? txtOptions.encoding
            : null,
      );
    }

    _cancelled = false;
    final cancelSignal = Completer<void>();
    _cancelSignal = cancelSignal;
    final request = BackendRequest();
    _request = request;
    final suggestedName = range.fileNameFor(
      catalog.title,
      format,
      totalChapters: catalog.chapters.length,
      selectedCount: selection.chapters.length,
    );
    final fileName = reserveFileName?.call(suggestedName) ?? suggestedName;

    if (format == BookExportFormat.txt) {
      return _runTxt(
        catalog: catalog,
        chapters: selection.chapters,
        chapterNumbers: selection.chapterNumbers,
        fileName: fileName,
        directory: directory,
        txtOptions: txtOptions,
        request: request,
      );
    }
    return _runEpub(
      catalog: catalog,
      chapters: selection.chapters,
      chapterNumbers: selection.chapterNumbers,
      fileName: fileName,
      directory: directory,
      request: request,
      cancelSignal: cancelSignal,
    );
  }

  Future<BookExportResult> _runTxt({
    required BookExportCatalog catalog,
    required List<Chapter> chapters,
    required List<int> chapterNumbers,
    required String fileName,
    required ExportDirectorySelection directory,
    required TxtExportOptions txtOptions,
    required BackendRequest request,
  }) async {
    final rawSink =
        txtSinkFactory?.call(directory) ??
        PlatformTxtSink(directoryUri: directory.uri, saveToDirectory: true);
    final capturingSink = CapturingTxtSink(rawSink);
    final exporter = BookTxtExport(
      directoryLoader: (_) async => chapters,
      chapterLoader: (chapter) => catalog.chapterLoader(chapter, request),
      readingBodyTransformer: (chapter, rawText) async {
        final injected = readingBodyTransformer;
        if (injected != null) return injected(chapter, rawText);
        await TextReplacementStore.instance.load();
        final source = ChapterContent.fromCacheText(rawText);
        final result = await TextReplacementEngine.instance.transform(
          source: source,
          chapterTitle: chapter.title,
          snapshot: TextReplacementStore.instance.snapshot,
          context: TextReplacementContext(
            bookId: catalog.readerId,
            bookTitle: catalog.title,
          ),
        );
        if (result.error case final err?) throw StateError(err);
        return result.content;
      },
      sink: capturingSink,
      timeout: timeout,
    );
    _txtExport = exporter;
    void syncState() {
      final s = exporter.value;
      _emit(
        BookExportProgress(
          running: s.running,
          writing: s.writing,
          completed: s.completed,
          total: s.total,
          failed: s.failed,
          failedChapters: s.failedChapters,
          target: s.target,
          message: s.message,
        ),
      );
    }

    exporter.addListener(syncState);
    try {
      await exporter.start(
        bookId: catalog.readerId,
        title: catalog.title,
        options: txtOptions,
        fileNameOverride: fileName,
        chapterNumbers: chapterNumbers,
      );
      final finalState = exporter.value;
      final succeeded = finalState.target != null;
      return BookExportResult(
        succeeded: succeeded,
        cancelled: (_cancelled || finalState.cancelled) && !succeeded,
        format: BookExportFormat.txt,
        title: catalog.title,
        exportedCount: finalState.completed - finalState.failed,
        totalSelected: chapters.length,
        failedChapters: finalState.failedChapters,
        target: finalState.target,
        exportedBytes: capturingSink.lastBytes,
        fileName: capturingSink.lastFileName ?? fileName,
        txtEncoding: txtOptions.encoding,
        message: finalState.message ?? (succeeded ? '导出完成' : '导出失败'),
      );
    } finally {
      exporter.removeListener(syncState);
      if (identical(_txtExport, exporter)) {
        _txtExport = null;
        exporter.dispose();
      }
      if (identical(_request, request)) _request = null;
    }
  }

  Future<BookExportResult> _runEpub({
    required BookExportCatalog catalog,
    required List<Chapter> chapters,
    required List<int> chapterNumbers,
    required String fileName,
    required ExportDirectorySelection directory,
    required BackendRequest request,
    required Completer<void> cancelSignal,
  }) async {
    BookExportResult cancelledResult() {
      const msg = '已取消导出，未写入文件';
      _emit(const BookExportProgress(message: msg));
      return BookExportResult(
        succeeded: false,
        cancelled: true,
        format: BookExportFormat.epub,
        title: catalog.title,
        exportedCount: 0,
        totalSelected: chapters.length,
        failedChapters: const [],
        message: msg,
      );
    }

    _emit(
      BookExportProgress(
        running: true,
        preparingCover: true,
        total: chapters.length,
      ),
    );
    Uint8List? coverBytes;
    String? coverExtension;
    final rawLocalCover = catalog.localCoverBytes;
    if (rawLocalCover != null && rawLocalCover.isNotEmpty) {
      final normalizeFuture = _normalizeEpubCoverBytes(rawLocalCover);
      normalizeFuture.ignore();
      final normalized = await Future.any<BookExportCover?>([
        normalizeFuture,
        cancelSignal.future.then((_) => null),
      ]);
      if (normalized != null) {
        coverBytes = normalized.bytes;
        coverExtension = normalized.extension;
      }
    } else if (catalog.cover.isNotEmpty) {
      final coverFuture = (coverLoader ?? loadBookExportCoverBytes)(
        catalog.cover,
      );
      coverFuture.ignore();
      final loadedCover = await Future.any<BookExportCover?>([
        coverFuture,
        cancelSignal.future.then((_) => null),
      ]);
      if (loadedCover != null) {
        coverBytes = loadedCover.bytes;
        coverExtension = loadedCover.extension;
      }
    }
    if ((coverBytes == null || coverBytes.isEmpty) &&
        !_cancelled &&
        !_disposed &&
        catalog.localCoverLoader != null) {
      final fallbackFuture = catalog.localCoverLoader!().catchError(
        (_) => null,
      );
      fallbackFuture.ignore();
      final fallbackCover = await Future.any<BookExportCover?>([
        fallbackFuture,
        cancelSignal.future.then((_) => null),
      ]);
      if (fallbackCover != null) {
        coverBytes = fallbackCover.bytes;
        coverExtension = fallbackCover.extension;
      }
    }
    if (_cancelled || _disposed) {
      return cancelledResult();
    }

    Map<String, Uint8List> sourceResources = catalog.sourceResources;
    if (sourceResources.isEmpty && catalog.sourceResourcesLoader != null) {
      final resourcesFuture = catalog.sourceResourcesLoader!().catchError(
        (_) => const <String, Uint8List>{},
      );
      resourcesFuture.ignore();
      final loadedResources = await Future.any<Map<String, Uint8List>?>([
        resourcesFuture,
        cancelSignal.future.then((_) => null),
      ]);
      if (_cancelled || _disposed) {
        return cancelledResult();
      }
      if (loadedResources != null) {
        sourceResources = loadedResources;
      }
    }

    final rawSink =
        epubSinkFactory?.call(directory) ??
        PlatformEpubSink(directoryUri: directory.uri, saveToDirectory: true);
    final capturingSink = CapturingEpubSink(rawSink);
    final exporter = BookEpubExport(sink: capturingSink, timeout: timeout);
    _epubExport = exporter;
    void syncState() {
      final s = exporter.value;
      _emit(
        BookExportProgress(
          running: s.running,
          building: s.building,
          writing: s.writing,
          completed: s.completed,
          total: s.total,
          failed: s.failed,
          failedChapters: s.failedChapters,
          target: s.target,
          message: s.message,
        ),
      );
    }

    exporter.addListener(syncState);
    try {
      await exporter.start(
        bookId: catalog.readerId,
        title: catalog.title,
        author: catalog.author,
        directoryLoader: (_) async => chapters,
        chapterLoader: (chapter) => catalog.chapterLoader(chapter, request),
        sourceResources: sourceResources,
        coverBytes: coverBytes,
        coverExtension: coverExtension,
        imageLoader: catalog.imageLoader,
        fileNameOverride: fileName,
        chapterNumbers: chapterNumbers,
      );
      final finalState = exporter.value;
      final succeeded = finalState.target != null;
      return BookExportResult(
        succeeded: succeeded,
        cancelled: (_cancelled || finalState.cancelled) && !succeeded,
        format: BookExportFormat.epub,
        title: catalog.title,
        exportedCount: finalState.completed - finalState.failed,
        totalSelected: chapters.length,
        failedChapters: finalState.failedChapters,
        target: finalState.target,
        exportedBytes: capturingSink.lastBytes,
        fileName: capturingSink.lastFileName ?? fileName,
        message: finalState.message ?? (succeeded ? '导出完成' : '导出失败'),
      );
    } finally {
      exporter.removeListener(syncState);
      if (identical(_epubExport, exporter)) {
        _epubExport = null;
        exporter.dispose();
      }
      if (identical(_request, request)) _request = null;
    }
  }

  void cancel() {
    if (_disposed || !value.canCancel) return;
    _cancelled = true;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    _request?.cancel();
    if (_txtExport != null) {
      _txtExport!.cancel();
    } else if (_epubExport != null) {
      _epubExport!.cancel();
    } else {
      final state = value;
      _emit(
        BookExportProgress(
          completed: state.completed,
          total: state.total,
          failed: state.failed,
          failedChapters: state.failedChapters,
          message: '已取消导出，未写入文件',
        ),
      );
    }
  }

  void _emit(BookExportProgress next) {
    if (!_disposed) value = next;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelled = true;
    final signal = _cancelSignal;
    if (signal != null && !signal.isCompleted) {
      signal.complete();
    }
    _request?.cancel();
    final txt = _txtExport;
    _txtExport = null;
    txt?.dispose();
    final epub = _epubExport;
    _epubExport = null;
    epub?.dispose();
    super.dispose();
  }
}
