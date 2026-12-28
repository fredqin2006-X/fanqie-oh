import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/http.dart' as http;

import 'app_log.dart';
import 'desktop_platform.dart';
import 'platform_channel.dart';
import 'poster_cache.dart';
import 'wic_heif_decoder.dart';

/// Sniffed binary image format used for file extension and MediaStore MIME.
@immutable
class DetectedImageFormat {
  const DetectedImageFormat({
    required this.extension,
    required this.mimeType,
    this.animated = false,
  });

  final String extension;
  final String mimeType;
  final bool animated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DetectedImageFormat &&
          extension == other.extension &&
          mimeType == other.mimeType &&
          animated == other.animated;

  @override
  int get hashCode => Object.hash(extension, mimeType, animated);
}

/// Result returned after persisting a comment image to the system gallery or
/// user-selected file location.
@immutable
class SavedImageResult {
  const SavedImageResult({
    required this.path,
    required this.isPublic,
    required this.format,
    this.uri,
  });

  final String path;
  final bool isPublic;
  final DetectedImageFormat format;
  final String? uri;
}

/// Thrown when fetching or writing a comment image cannot finish.
class ImageSaveException implements Exception {
  const ImageSaveException(this.message, {this.cancelled = false});

  final String message;
  final bool cancelled;

  @override
  String toString() => 'ImageSaveException: $message';
}

/// Platform write sink for saving encoded image bytes.
abstract class ImageGallerySink {
  Future<SavedImageResult> saveImage({
    required String fileName,
    required Uint8List bytes,
    required DetectedImageFormat format,
  });
}

/// Saves image bytes through `fqapp/downloads` (`saveImage`):
/// - Android 10+: `MediaStore.Images` (`Pictures/什锦铺`), visible directly in
///   the system photo gallery without storage permissions.
/// - Android <= 9: public `Pictures/什锦铺` + `MediaScannerConnection` when
///   write permission is granted, otherwise app-private external Pictures dir.
/// - Windows / macOS / Linux: native Save As dialog via `file_selector`.
/// - iOS: system share/save sheet via `fqapp/ios_files`.
class PlatformImageGallerySink implements ImageGallerySink {
  const PlatformImageGallerySink();

  static const _channel = AppMethodChannel('fqapp/downloads');

  @override
  Future<SavedImageResult> saveImage({
    required String fileName,
    required Uint8List bytes,
    required DetectedImageFormat format,
  }) async {
    final Map<String, Object?>? result;
    try {
      result = await _channel.invokeMapMethod<String, Object?>('saveImage', {
        'fileName': fileName,
        'bytes': bytes,
        'mimeType': format.mimeType,
      });
    } on PlatformException catch (error) {
      throw ImageSaveException(
        error.message?.isNotEmpty == true ? error.message! : '保存图片失败',
        cancelled: error.code == 'cancelled',
      );
    } on MissingPluginException {
      throw const ImageSaveException('当前平台暂不支持保存图片');
    }
    final path = result?['path'];
    if (path is! String || path.isEmpty) {
      throw const ImageSaveException('系统未返回保存路径');
    }
    final uri = result?['uri'];
    return SavedImageResult(
      path: path,
      isPublic: result?['public'] == true,
      format: format,
      uri: uri is String && uri.isNotEmpty ? uri : null,
    );
  }
}

/// Detects the actual image format from magic bytes first (CDN URLs often omit
/// extensions or use generic `.image` / `.awebp` suffixes), falling back to
/// [urlHint] only when the payload does not look like an HTML/JSON error body.
DetectedImageFormat? detectImageFormat(Uint8List bytes, {String? urlHint}) {
  if (bytes.length < 4) return null;

  bool startsWith(List<int> sig, [int offset = 0]) {
    if (bytes.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (startsWith('GIF87a'.codeUnits) || startsWith('GIF89a'.codeUnits)) {
    return const DetectedImageFormat(
      extension: 'gif',
      mimeType: 'image/gif',
      animated: true,
    );
  }
  if (startsWith('RIFF'.codeUnits) && startsWith('WEBP'.codeUnits, 8)) {
    final animated = _looksLikeAnimatedWebp(bytes);
    return DetectedImageFormat(
      extension: 'webp',
      mimeType: 'image/webp',
      animated: animated,
    );
  }
  if (startsWith(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return const DetectedImageFormat(extension: 'png', mimeType: 'image/png');
  }
  if (startsWith(const [0xFF, 0xD8, 0xFF])) {
    return const DetectedImageFormat(extension: 'jpg', mimeType: 'image/jpeg');
  }
  if (_looksLikeAvif(bytes)) {
    return const DetectedImageFormat(extension: 'avif', mimeType: 'image/avif');
  }
  if (looksLikeHeif(bytes)) {
    return const DetectedImageFormat(extension: 'heic', mimeType: 'image/heic');
  }
  if (startsWith(const [0x42, 0x4D])) {
    return const DetectedImageFormat(extension: 'bmp', mimeType: 'image/bmp');
  }

  if (_looksLikeTextErrorPayload(bytes)) return null;

  final suffix = _urlExtensionHint(urlHint);
  return switch (suffix) {
    'jpg' || 'jpeg' => const DetectedImageFormat(
      extension: 'jpg',
      mimeType: 'image/jpeg',
    ),
    'png' => const DetectedImageFormat(extension: 'png', mimeType: 'image/png'),
    'gif' => const DetectedImageFormat(
      extension: 'gif',
      mimeType: 'image/gif',
      animated: true,
    ),
    'webp' || 'awebp' => DetectedImageFormat(
      extension: 'webp',
      mimeType: 'image/webp',
      animated: suffix == 'awebp',
    ),
    'heic' || 'heif' => const DetectedImageFormat(
      extension: 'heic',
      mimeType: 'image/heic',
    ),
    'avif' => const DetectedImageFormat(
      extension: 'avif',
      mimeType: 'image/avif',
    ),
    'bmp' => const DetectedImageFormat(extension: 'bmp', mimeType: 'image/bmp'),
    _ => null,
  };
}

bool _looksLikeAnimatedWebp(Uint8List bytes) {
  // Extended WebP (`VP8X`) puts feature flags at byte 20; bit 1 (0x02) marks
  // animation.
  if (bytes.length >= 21 &&
      bytes[12] == 0x56 && // V
      bytes[13] == 0x50 && // P
      bytes[14] == 0x38 && // 8
      bytes[15] == 0x58) {
    return (bytes[20] & 0x02) != 0;
  }
  return false;
}

bool _looksLikeAvif(Uint8List bytes) {
  if (bytes.length < 12) return false;
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return false;
  }
  bool brandAt(int offset) {
    if (bytes.length < offset + 4) return false;
    return bytes[offset] == 0x61 && // a
        bytes[offset + 1] == 0x76 && // v
        bytes[offset + 2] == 0x69 && // i
        (bytes[offset + 3] == 0x66 || bytes[offset + 3] == 0x73); // f | s
  }

  if (brandAt(8)) return true;
  final boxSize =
      (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  final limit = boxSize >= 16 && boxSize <= bytes.length
      ? boxSize
      : (bytes.length < 64 ? bytes.length : 64);
  for (var offset = 16; offset + 4 <= limit; offset += 4) {
    if (brandAt(offset)) return true;
  }
  return false;
}

bool _looksLikeTextErrorPayload(Uint8List bytes) {
  var i = 0;
  while (i < bytes.length &&
      i < 32 &&
      (bytes[i] == 0x20 ||
          bytes[i] == 0x09 ||
          bytes[i] == 0x0A ||
          bytes[i] == 0x0D)) {
    i++;
  }
  if (i >= bytes.length) return true;
  final first = bytes[i];
  return first == 0x3C /* < */ ||
      first == 0x7B /* { */ ||
      first == 0x5B /* [ */;
}

String? _urlExtensionHint(String? url) {
  if (url == null || url.isEmpty) return null;
  final path = Uri.tryParse(url)?.path ?? url.split('?').first;
  final dot = path.lastIndexOf('.');
  final slash = path.lastIndexOf('/');
  if (dot <= slash || dot + 1 >= path.length) return null;
  return path.substring(dot + 1).toLowerCase();
}

/// Builds a safe, collision-resistant filename for saved comment images.
String buildCommentImageFileName({
  required String url,
  required DetectedImageFormat format,
  DateTime? now,
}) {
  final ts = now ?? DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  final stamp =
      '${ts.year}${two(ts.month)}${two(ts.day)}_${two(ts.hour)}${two(ts.minute)}${two(ts.second)}';
  final digest = sha1.convert(utf8.encode(url)).toString().substring(0, 6);
  return 'fqapp_comment_${stamp}_$digest.${format.extension}';
}

/// Fetches original full-resolution comment image bytes (preserving animated
/// GIF / animated WebP frames) and writes them through [ImageGallerySink].
class CommentImageSaver {
  CommentImageSaver({
    this.cacheManager,
    this.bytesLoader,
    this.httpClient,
    ImageGallerySink? sink,
    DateTime Function()? clock,
    this.fetchTimeout = const Duration(seconds: 30),
  }) : _sink = sink ?? const PlatformImageGallerySink(),
       _clock = clock ?? DateTime.now;

  static final instance = CommentImageSaver();
  static const maxImageBytes = 50 * 1024 * 1024;

  final BaseCacheManager? cacheManager;

  /// Optional test seam for loading raw image bytes without disk cache/network.
  final Future<Uint8List> Function(String url)? bytesLoader;

  /// Optional HTTP client for direct fallback when the disk cache fails.
  final http.Client? httpClient;
  final ImageGallerySink _sink;
  final DateTime Function() _clock;
  final Duration fetchTimeout;

  BaseCacheManager get _cache => cacheManager ?? PosterCache.instance;

  Future<Uint8List?> _tryReadCacheKey(String key) async {
    try {
      final cached = await _cache.getFileFromCache(key);
      if (cached == null || !await cached.file.exists()) return null;
      final bytes = await cached.file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } on Object catch (error, stack) {
      AppLog.w(
        'comment-image-save',
        '读取图片缓存失败，改走下载回退',
        error: error,
        stack: stack,
      );
      return null;
    }
  }

  Future<Uint8List> _fetchRawBytes(Uri uri, String url) async {
    if (bytesLoader != null) {
      return bytesLoader!(url).timeout(fetchTimeout);
    }

    // 1. Prefer cached original full-resolution bytes (preserves GIF/WebP animation).
    final cachedOriginal = await _tryReadCacheKey(url);
    if (cachedOriginal != null) return cachedOriginal;

    // 2. Fetch through PosterCache so the original stays cached for reuse.
    Object? lastError;
    StackTrace? lastStack;
    try {
      final file = await _cache.getSingleFile(url).timeout(fetchTimeout);
      final bytes = await file.readAsBytes();
      if (bytes.isNotEmpty) return bytes;
    } on TimeoutException {
      rethrow;
    } on Object catch (error, stack) {
      lastError = error;
      lastStack = stack;
      AppLog.w(
        'comment-image-save',
        'PosterCache 获取原图失败，改用直连 HTTP 下载',
        error: error,
        stack: stack,
      );
    }

    // 3. Direct HTTP fallback when PosterCache's sqlite/filesystem store is
    //    unavailable or errored.
    final ownedClient = httpClient == null;
    final client = httpClient ?? http.Client();
    try {
      final response = await client.get(uri).timeout(fetchTimeout);
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          response.bodyBytes.isNotEmpty) {
        return response.bodyBytes;
      }
      lastError = StateError('HTTP ${response.statusCode}');
      AppLog.w(
        'comment-image-save',
        '直连 HTTP 下载原图返回状态码 ${response.statusCode}',
      );
    } on TimeoutException {
      rethrow;
    } on Object catch (error, stack) {
      lastError = error;
      lastStack = stack;
      AppLog.w(
        'comment-image-save',
        '直连 HTTP 下载原图失败',
        error: error,
        stack: stack,
      );
    } finally {
      if (ownedClient) client.close();
    }

    // 4. Offline last-resort fallback: if the CDN signature expired after the
    //    image was already decoded into PosterCache's resized slots, salvage it.
    for (final fallbackKey in [
      'resized_w2048_h4096_$url',
      'resized_w480_h600_$url',
    ]) {
      final fallbackBytes = await _tryReadCacheKey(fallbackKey);
      if (fallbackBytes != null) return fallbackBytes;
    }

    Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
  }

  Future<SavedImageResult> saveUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const ImageSaveException('图片地址无效，无法保存');
    }

    final Uint8List bytes;
    try {
      bytes = await _fetchRawBytes(uri, url);
    } on TimeoutException {
      throw const ImageSaveException('下载图片超时，请稍后重试');
    } on Object catch (error, stack) {
      AppLog.w('comment-image-save', '获取评论图片字节失败', error: error, stack: stack);
      throw const ImageSaveException('下载原图失败，请检查网络后重试');
    }

    if (bytes.isEmpty) {
      throw const ImageSaveException('图片内容为空，无法保存');
    }
    if (bytes.length > maxImageBytes) {
      throw const ImageSaveException('图片体积过大，暂不支持保存');
    }

    final format = detectImageFormat(bytes, urlHint: url);
    if (format == null) {
      throw const ImageSaveException('无法识别图片格式，保存失败');
    }

    final fileName = buildCommentImageFileName(
      url: url,
      format: format,
      now: _clock(),
    );
    return _sink.saveImage(fileName: fileName, bytes: bytes, format: format);
  }

  /// User-facing feedback message tailored to platform & storage destination.
  static String feedbackMessage(SavedImageResult result) {
    if (isAndroidPlatform) {
      if (result.isPublic) {
        return result.format.animated ? '已保存动图到系统相册' : '已保存到系统相册';
      }
      return '已保存到应用目录：${result.path}';
    }
    if (isIOSPlatform) {
      return '已打开系统保存面板';
    }
    return result.isPublic ? '已保存到 ${result.path}' : '已保存到应用目录：${result.path}';
  }
}
