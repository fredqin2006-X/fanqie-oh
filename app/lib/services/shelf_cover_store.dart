import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'platform_channel.dart';

/// Persists user-picked custom book covers into `<appSupport>/shelf_covers/`.
///
/// Images are validated, shrunk to [_maxCoverEdge] px, and re-encoded off the
/// UI isolate (PNG if transparency exists, JPEG otherwise) so arbitrary gallery
/// photos cannot OOM the bookshelf grid.
class ShelfCoverStore {
  ShelfCoverStore({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static final ShelfCoverStore instance = ShelfCoverStore();

  static const maxCoverBytes = 10 * 1024 * 1024;
  static const _maxCoverPixels = 32 * 1000 * 1000;
  static const _maxCoverEdge = 1600;
  static const _jpegQuality = 90;
  static const _readerChannel = AppMethodChannel('fqapp/reader');

  final Future<Directory> Function() _supportDirectory;

  /// Picks an image through the native image picker and returns its normalized
  /// raw bytes + extension (`jpg` or `png`), or `null` if cancelled.
  Future<({Uint8List bytes, String extension})?> pickNormalizedCover() async {
    final selected = await _readerChannel.invokeMapMethod<String, dynamic>(
      'pickImage',
      {'maxBytes': maxCoverBytes},
    );
    if (selected == null) return null;
    final raw = selected['bytes'];
    Uint8List bytes;
    if (raw is Uint8List) {
      bytes = raw;
    } else if (raw is List<int>) {
      if (raw.length > maxCoverBytes) {
        throw const FormatException('封面图片过大，请选择 10 MB 以内的图片');
      }
      bytes = Uint8List.fromList(raw);
    } else {
      final path = selected['path'];
      if (path is! String || path.isEmpty) {
        throw const FormatException('未能读取所选图片，请重新选择');
      }
      final file = File(path);
      if (!await file.exists()) {
        throw const FormatException('所选图片不存在，请重新选择');
      }
      final length = await file.length();
      if (length <= 0 || length > maxCoverBytes) {
        throw const FormatException('封面图片过大或为空，请选择 10 MB 以内的图片');
      }
      bytes = await file.readAsBytes();
    }
    return normalizeCoverBytes(bytes);
  }

  Future<String> saveNormalizedCover({
    required String contentKey,
    required Uint8List bytes,
    required String extension,
  }) async {
    final ext = extension == 'png' ? 'png' : 'jpg';
    final root = await _coverDir();
    final safeKey = _sanitizeKey(contentKey);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final target = File(
      '${root.path}${Platform.pathSeparator}${safeKey}_$stamp.$ext',
    );
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(target.path);
    await _cleanupOldCovers(
      root,
      safeKey,
      keepName: target.uri.pathSegments.last,
    );
    return target.path;
  }

  Future<Directory> _coverDir() async {
    final support = await _supportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}shelf_covers',
    );
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _cleanupOldCovers(
    Directory dir,
    String safeKey, {
    required String keepName,
  }) async {
    try {
      final prefix = '${safeKey}_';
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.replaceAll('\\', '/').split('/').last;
        if (name != keepName && name.startsWith(prefix)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  static String _sanitizeKey(String key) {
    final cleaned = key.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return cleaned.isEmpty ? 'cover' : cleaned;
  }

  static Future<({Uint8List bytes, String extension})> normalizeCoverBytes(
    Uint8List bytes,
  ) {
    if (bytes.isEmpty || bytes.length > maxCoverBytes) {
      throw const FormatException('封面图片无效或超过 10 MB');
    }
    return Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
        throw const FormatException('不支持该图片格式，请选择 JPG、PNG 或 WebP');
      }
      if (decoded.width * decoded.height > _maxCoverPixels) {
        throw const FormatException('图片分辨率过高，请选择较小图片');
      }
      var processed = decoded;
      if (decoded.width > _maxCoverEdge || decoded.height > _maxCoverEdge) {
        processed = decoded.width >= decoded.height
            ? img.copyResize(decoded, width: _maxCoverEdge)
            : img.copyResize(decoded, height: _maxCoverEdge);
      }
      final hasAlpha = _imageHasTransparency(processed);
      if (hasAlpha) {
        return (
          bytes: Uint8List.fromList(img.encodePng(processed)),
          extension: 'png',
        );
      }
      return (
        bytes: Uint8List.fromList(
          img.encodeJpg(processed, quality: _jpegQuality),
        ),
        extension: 'jpg',
      );
    });
  }

  static bool _imageHasTransparency(img.Image image) {
    if (!image.hasAlpha) return false;
    final stepX = (image.width / 64).ceil().clamp(1, image.width);
    final stepY = (image.height / 64).ceil().clamp(1, image.height);
    for (var y = 0; y < image.height; y += stepY) {
      for (var x = 0; x < image.width; x += stepX) {
        if (image.getPixel(x, y).a < 255) return true;
      }
    }
    return false;
  }
}
