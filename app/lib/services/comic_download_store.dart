import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/chapter_media.dart';
import '../models/media_item.dart';
import 'chapter_cache_store.dart';

typedef ComicSummary = ({
  MediaItem item,
  List<Chapter> chapters,
  Set<String> completed,
  int bytes,
});

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

class ComicDownloadStore {
  ComicDownloadStore({this.directoryResolver = getApplicationSupportDirectory});

  final Future<Directory> Function() directoryResolver;
  Future<void> _catalogueWrites = Future<void>.value();

  static String key(MediaItem item) =>
      _digest(jsonEncode([item.source, item.id]));

  Future<Directory> _root() async =>
      Directory(path.join((await directoryResolver()).path, 'offline-comics'));

  Future<Directory> _book(MediaItem item) async =>
      Directory(path.join((await _root()).path, key(item)));

  static Future<Map<String, dynamic>?> _read(File file) async {
    try {
      final data = jsonDecode(await file.readAsString());
      return data is Map<String, dynamic> ? data : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _write(File file, Object data) async {
    await file.parent.create(recursive: true);
    final temporary = File(
      '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temporary.writeAsString(jsonEncode(data), flush: true);
    try {
      await temporary.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await temporary.rename(file.path);
    }
  }

  Future<void> saveCatalogue(MediaItem item, List<Chapter> chapters) async {
    final previousWrite = _catalogueWrites;
    final write = previousWrite.then((_) async {
      final directory = await _book(item);
      await directory.create(recursive: true);
      final file = File(path.join(directory.path, 'catalogue.json'));
      final previous = CachedBook.fromMap(await _read(file));
      final unique = <String>{};
      final normalized = chapters
          .where((chapter) {
            return chapter.itemId.isNotEmpty && unique.add(chapter.itemId);
          })
          .toList(growable: false);
      final known = normalized.map((chapter) => chapter.itemId).toSet();
      final catalogue = CachedBook(
        id: item.id,
        title: item.title,
        cover: item.cover,
        chapters: [
          ...normalized,
          if (previous != null)
            ...previous.chapters.where(
              (chapter) => !known.contains(chapter.itemId),
            ),
        ],
      );
      await _write(file, {...catalogue.toMap(), 'source': item.source});
    });
    _catalogueWrites = write.then<void>((_) {}, onError: (Object _) {});
    await write;
  }

  Future<List<ComicSummary>> summaries() async {
    final root = await _root();
    if (!await root.exists()) return [];
    final results = <ComicSummary>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final summary = await _summary(entity);
      if (summary != null) results.add(summary);
    }
    return results;
  }

  Future<ComicSummary?> summary(MediaItem item) async =>
      _summary(await _book(item));

  Future<ComicSummary?> _summary(Directory directory) async {
    final data = await _read(File(path.join(directory.path, 'catalogue.json')));
    final book = CachedBook.fromMap(data);
    if (book == null || data?['source'] is! String) return null;
    final item = MediaItem(
      id: book.id,
      source: data!['source'] as String,
      kind: 'manga',
      title: book.title,
      cover: book.cover,
      author: '',
      badge: '',
      ep: '',
    );
    if (key(item) != path.basename(directory.path)) return null;
    final completed = <String>{};
    var bytes = 0;
    final ids = {
      for (final chapter in book.chapters)
        _digest(chapter.itemId): chapter.itemId,
    };
    await for (final child in directory.list(followLinks: false)) {
      if (child is! Directory) continue;
      final chapterId = ids[path.basename(child.path)];
      if (chapterId == null) continue;
      final pages = await ComicPageFiles.open(child);
      if (pages.complete) completed.add(chapterId);
      bytes += pages.bytes;
    }
    if (bytes == 0) return null;
    return (
      item: item,
      chapters: book.chapters,
      completed: completed,
      bytes: bytes,
    );
  }

  Future<ComicPageFiles> chapter(MediaItem item, String chapterId) async =>
      ComicPageFiles.open(
        Directory(path.join((await _book(item)).path, _digest(chapterId))),
      );

  Future<void> remove(MediaItem? item) async {
    final directory = item == null ? await _root() : await _book(item);
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

class ComicPageFiles {
  ComicPageFiles._(
    this.directory,
    this._pageCount,
    this._version,
    this._lengths,
  );

  final Directory directory;
  int _pageCount;
  String _version;
  List<int> _lengths;
  int bytes = 0;

  bool get complete =>
      _pageCount > 0 && _lengths.length == _pageCount && !_lengths.contains(0);
  bool has(int index) =>
      index >= 0 && index < _pageCount && _lengths[index] > 0;
  File get _manifest => File(path.join(directory.path, 'pages.json'));
  File _file(int index) => File(path.join(directory.path, '$index.img'));

  static Future<ComicPageFiles> open(Directory directory) async {
    final result = ComicPageFiles._(directory, 0, '', const []);
    final data = await ComicDownloadStore._read(result._manifest);
    final rawCount = data?['pageCount'];
    final rawLengths = data?['lengths'];
    if (rawCount is! int || rawLengths is! List || rawCount < 0) return result;
    result._pageCount = rawCount;
    result._version = data?['chapterVersion']?.toString() ?? '';
    result._lengths = [
      for (var index = 0; index < rawCount; index++)
        index < rawLengths.length &&
                rawLengths[index] is int &&
                rawLengths[index] > 0
            ? rawLengths[index] as int
            : 0,
    ];
    for (var index = 0; index < rawCount; index++) {
      try {
        final stat = await result._file(index).stat();
        if (stat.type == FileSystemEntityType.file) result.bytes += stat.size;
        if (stat.type != FileSystemEntityType.file ||
            stat.size != result._lengths[index]) {
          result._lengths[index] = 0;
        }
      } on FileSystemException {
        result._lengths[index] = 0;
      }
    }
    return result;
  }

  List<ComicImage> get images => complete
      ? List.generate(
          _pageCount,
          (index) => ComicImage.local(_file(index).path),
        )
      : const [];

  Future<void> prepare(int count, String chapterVersion) async {
    if (count <= 0) throw const FormatException('本章暂无可阅读图片');
    await directory.create(recursive: true);
    if (count == _pageCount &&
        _lengths.length == count &&
        chapterVersion == _version) {
      return;
    }
    for (var index = count; index < _pageCount; index++) {
      final file = _file(index);
      if (await file.exists()) await file.delete();
    }
    _pageCount = count;
    _version = chapterVersion;
    _lengths = List.filled(count, 0);
    await _save();
  }

  Future<void> put(int index, Uint8List data) async {
    if (index < 0 || index >= _pageCount || data.isEmpty) {
      throw const FormatException('漫画图片位置或数据无效');
    }
    await directory.create(recursive: true);
    final target = _file(index);
    final temporary = File(
      '${target.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temporary.writeAsBytes(data, flush: true);
    try {
      await temporary.rename(target.path);
    } on FileSystemException {
      if (await target.exists()) await target.delete();
      await temporary.rename(target.path);
    }
    _lengths[index] = data.length;
    bytes = 0;
    for (final length in _lengths) {
      bytes += length;
    }
    await _save();
  }

  Future<void> _save() => ComicDownloadStore._write(_manifest, {
    'pageCount': _pageCount,
    'chapterVersion': _version,
    'lengths': _lengths,
  });
}
