import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'app_hive.dart';

/// The downloaded bytes live outside the evictable poster cache. A lazy box
/// keeps them on disk until their chapter illustration actually needs them.
class ChapterOfflineImages {
  ChapterOfflineImages(this._hive);

  static const _name = 'chapter_offline_images_v1';
  static const maxImageBytes = 16 * 1024 * 1024;
  static const defaultMaxTotalBytes = 512 * 1024 * 1024;
  // Keep sizes for the current open box. Old entries are measured on demand
  // without rewriting their bytes or retaining a second copy in memory.
  static final _byteLengths = Expando<Map<String, int>>();
  final HiveInterface _hive;
  Future<LazyBox<Uint8List>>? _opening;

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static String _key(String bookId, String chapterId, String url) {
    var identity = url;
    try {
      final uri = Uri.parse(url);
      // A refreshed chapter may have a new signed URL for the same image.
      // Keep other query parameters because they can name a different image.
      final params = Map<String, List<String>>.of(uri.queryParametersAll)
        ..remove('x-expires')
        ..remove('x-signature');
      identity = uri
          .removeFragment()
          .replace(queryParameters: params)
          .toString();
    } on FormatException {
      // Exact matching still works for a legacy URL that cannot be normalized.
    }
    return '${_digest(bookId)}:${_digest(jsonEncode([chapterId, identity]))}';
  }

  Future<LazyBox<Uint8List>?> _box({bool create = false}) async {
    if (!create && _opening == null && !await AppHive.boxExists(_hive, _name)) {
      return null;
    }
    try {
      final box = await (_opening ??= AppHive.openLazyBox<Uint8List>(
        _hive,
        _name,
      ));
      if (box.isOpen) return box;
      _opening = null;
      return await _box(create: create);
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  /// Waits for an in-flight open and closes the box, so a test tearDown does
  /// not leave a box (and its `.lock` handle) opened after `Hive.close()`.
  @visibleForTesting
  Future<void> closeForTesting() async {
    final opening = _opening;
    _opening = null;
    if (opening == null) return;
    try {
      final box = await opening.timeout(const Duration(seconds: 10));
      if (box.isOpen) await box.close();
    } catch (_) {}
  }

  Future<Uint8List?> read(String bookId, String chapterId, String url) async {
    final box = await _box();
    return box?.get(_key(bookId, chapterId, url));
  }

  Future<bool> containsAll(
    String bookId,
    String chapterId,
    Iterable<String> urls,
  ) async {
    final box = await _box();
    return box != null &&
        urls.every((url) => box.containsKey(_key(bookId, chapterId, url)));
  }

  Future<Map<String, int>> byteCountsByBook(Iterable<String> bookIds) async {
    final booksByPrefix = {for (final id in bookIds) _digest(id): id};
    if (booksByPrefix.isEmpty) return {};
    final box = await _box();
    if (box == null) return {};
    final lengths = _byteLengths[box] ??= {};
    final totals = <String, int>{};
    for (final key in box.keys.whereType<String>().toList()) {
      final separator = key.indexOf(':');
      if (separator < 0) continue;
      final bookId = booksByPrefix[key.substring(0, separator)];
      if (bookId == null) continue;
      final bytes = lengths[key] ??= (await box.get(key))?.lengthInBytes ?? 0;
      totals[bookId] = (totals[bookId] ?? 0) + bytes;
    }
    return totals;
  }

  /// Stores [bytes] and returns the net byte-size delta against any replaced
  /// entry for the same normalized key.
  Future<int> write(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty || bytes.length > maxImageBytes) {
      throw const FormatException('图片大小不适合离线保存');
    }
    final box = (await _box(create: true))!;
    final key = _key(bookId, chapterId, url);
    final lengths = _byteLengths[box] ??= {};
    final previous = box.containsKey(key)
        ? lengths[key] ?? (await box.get(key))?.lengthInBytes ?? 0
        : 0;
    await box.put(key, bytes);
    lengths[key] = bytes.lengthInBytes;
    return bytes.lengthInBytes - previous;
  }

  /// Removes one stored offline illustration and returns the removed byte size
  /// (0 when absent).
  Future<int> remove(String bookId, String chapterId, String url) async {
    final box = await _box();
    if (box == null) return 0;
    final key = _key(bookId, chapterId, url);
    if (!box.containsKey(key)) return 0;
    final lengths = _byteLengths[box];
    final removed = lengths?[key] ?? (await box.get(key))?.lengthInBytes ?? 0;
    await box.delete(key);
    lengths?.remove(key);
    return removed;
  }

  /// Sums stored offline illustration bytes for [bookId]. Used only by
  /// aggregate reconciliation scans, not hot list queries.
  Future<int> byteCountForBook(String bookId) async {
    final box = await _box();
    if (box == null) return 0;
    final prefix = '${_digest(bookId)}:';
    final lengths = _byteLengths[box] ??= {};
    var total = 0;
    for (final key in box.keys.whereType<String>().toList()) {
      if (!key.startsWith(prefix)) continue;
      total += lengths[key] ??= (await box.get(key))?.lengthInBytes ?? 0;
    }
    return total;
  }

  Future<void> clear({String? bookId}) async {
    final box = await _box();
    if (box == null) return;
    if (bookId == null) {
      await box.clear();
      _byteLengths[box]?.clear();
    } else {
      final prefix = '${_digest(bookId)}:';
      await box.deleteAll(
        box.keys
            .whereType<String>()
            .where((key) => key.startsWith(prefix))
            .toList(),
      );
      _byteLengths[box]?.removeWhere((key, _) => key.startsWith(prefix));
    }
    await box.compact();
  }
}
