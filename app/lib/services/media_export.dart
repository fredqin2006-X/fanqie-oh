import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/media_item.dart';
import 'cached_library.dart';
import 'export_directory_preferences.dart';
import 'media_file_check.dart';
import 'platform_channel.dart';

enum ComicExportFormat { cbz, zip, images }

/// A download row identifies one voice. A shelf item includes all cached voices.
typedef MediaExportItem = ({MediaItem item, CachedContent? cached});

class MediaExportCheck {
  MediaExportCheck(this.unit);

  final String unit;
  int available = 0;
  int protected = 0;
  String? problem;

  bool get canExport => available > 0;
  String get summary => [
    if (available > 0) '可导出 $available $unit',
    if (protected > 0) '受保护 $protected $unit',
    ?problem,
  ].join(' · ');
}

class MediaExportResult {
  bool cancelled = false;
  final List<String> paths = [];
  final List<String> failures = [];
  bool get saved => paths.isNotEmpty;
  String get detail => cancelled
      ? '已取消分享'
      : [
          if (Platform.isIOS && saved)
            '已通过系统分享面板导出 ${paths.length} 个文件'
          else if (paths.length == 1)
            paths.first,
          if (!Platform.isIOS && paths.length > 1)
            '已保存 ${paths.length} 个文件\n${p.dirname(paths.first)}',
          if (failures.isNotEmpty)
            '未导出 ${failures.length} 项，${failures.take(3).join('；')}${failures.length > 3 ? '…' : ''}',
        ].join('\n');
}

/// Android and HarmonyOS publish files through the native host, because their
/// public folders are not writable by path.
bool get _hostSaves => Platform.isAndroid || Platform.operatingSystem == 'ohos';

class MediaExporter {
  MediaExporter(this.library, this.directory, this.comicFormat);

  final CachedLibrary library;
  final ExportDirectorySelection directory;
  final ComicExportFormat comicFormat;
  Future<CachedLibrarySnapshot>? _inventory;

  Future<List<CachedContent>> _entries(MediaExportItem source) async {
    if (source.cached case final entry?) return [entry];
    final item = source.item;
    final snapshot = await (_inventory ??= library.load());
    final id = item.seriesId?.isNotEmpty == true ? item.seriesId! : item.id;
    final matches = snapshot.entries.where((entry) {
      if (entry.item.source != item.source) return false;
      if (item.kind == 'manga') {
        return entry.item.kind == 'manga' && item.id == entry.item.id;
      }
      // The drama store has a single catalogue per series ID. Older shelves
      // used 'video' for both kinds, even when the catalogue says 'manju'.
      return entry.item.id == id &&
          (entry.item.kind == item.kind ||
              (isVideoKind(item.kind) && isVideoKind(entry.item.kind)));
    }).toList();
    final category = switch (item.kind) {
      'manga' => '漫画',
      'audio' => '听书',
      _ => '短剧/漫剧',
    };
    if (matches.isEmpty && snapshot.failedKinds.contains(category)) {
      throw Exception('$category缓存读取失败，请重试');
    }
    return matches;
  }

  /// No files are created here. Reuse one inventory per selection and
  /// repeat the validation when saving in case the cache changed meanwhile.
  Future<MediaExportCheck> inspect(
    MediaExportItem source, {
    required bool Function() stopped,
  }) async {
    final check = MediaExportCheck(switch (source.item.kind) {
      'audio' => '章',
      'manga' => '话',
      _ => '集',
    });
    try {
      final entries = await _entries(source);
      if (entries.every((e) => e.firstCachedIndex < 0)) {
        check.problem = '暂无完整缓存，请先下载';
      } else {
        await _write(
          entries,
          source.item.title,
          MediaExportResult(),
          stopped,
          (_) {},
          check: check,
        );
      }
    } catch (_) {
      check.problem = '无法读取缓存，请重试';
    }
    return check;
  }

  Future<MediaExportResult> export(
    MediaExportItem source, {
    required bool Function() stopped,
    required void Function(String) progress,
  }) async {
    final result = MediaExportResult();
    final entries = await _entries(source);
    if (entries.isEmpty || entries.every((e) => e.firstCachedIndex < 0)) {
      result.failures.add('暂无完整缓存，请先下载');
      return result;
    }
    if (!Platform.isIOS) {
      return _write(entries, source.item.title, result, stopped, progress);
    }
    // Keep the iOS share sheet independent of the cache lifetime and never
    // expose the application's Documents directory or internal cache names.
    final stage = await Directory.systemTemp.createTemp('media-export-');
    try {
      final writer = MediaExporter(
        library,
        ExportDirectorySelection(uri: stage.path),
        comicFormat,
      );
      await writer._write(
        entries,
        source.item.title,
        result,
        stopped,
        progress,
      );
      if (result.saved && !stopped()) {
        final path = await const MethodChannel('fqapp/ios_files')
            .invokeMethod<String>(
              'shareMediaFiles',
              sharePaths(
                result.paths,
                folder:
                    source.item.kind == 'manga' &&
                    comicFormat == ComicExportFormat.images,
              ),
            );
        if (path == null) {
          result.paths.clear();
          result.cancelled = true;
        }
      } else if (stopped()) {
        result.paths.clear();
      }
      return result;
    } finally {
      await stage.delete(recursive: true);
    }
  }

  static List<String> sharePaths(List<String> paths, {required bool folder}) =>
      folder ? [p.dirname(paths.first)] : paths;

  Future<MediaExportResult> _write(
    List<CachedContent> entries,
    String rawTitle,
    MediaExportResult result,
    bool Function() stopped,
    void Function(String) progress, {
    MediaExportCheck? check,
  }) async {
    final title = _safe(rawTitle, 32);
    for (final entry in entries) {
      if (stopped()) break;
      if (entry.item.kind == 'manga') {
        await _comic(entry, title, result, stopped, progress, check: check);
        continue;
      }
      final audio = entry.item.kind == 'audio';
      final tone = entry.toneId;
      final root = await (audio
          ? library.audio.directory()
          : library.videos.directory());
      for (final (index, chapter) in entry.chapters.indexed) {
        if (stopped()) break;
        if (!entry.cachedIds.contains(chapter.itemId)) continue;
        var label = chapter.hasKnownIndex
            ? '第${_number(index)}${audio ? '章' : '集'}'
            : _safe(chapter.itemId, 14);
        final prefix = audio ? '${title}_音色${_safe(tone ?? '', 12)}' : title;
        try {
          final String path;
          final int bytes;
          final bool protected;
          if (audio) {
            if (tone == null) throw const FormatException('缺少音色');
            final record = await library.audio.chapter(
              chapter.itemId,
              toneId: tone,
            );
            if (record == null ||
                record.itemId != chapter.itemId ||
                record.bookId != entry.item.id ||
                record.toneId != tone) {
              throw const FormatException('缓存已失效');
            }
            // The fallback catalogue can contain just one surviving chapter.
            // Its list offset is not the original chapter number.
            label = record.index >= 0
                ? '第${_number(record.index)}章'
                : _safe(record.itemId, 14);
            protected = record.keyHex.isNotEmpty;
            path = record.filePath;
            bytes = record.bytes;
          } else {
            final record = await library.videos.episode(chapter.itemId);
            if (record == null ||
                record.seriesId != entry.item.id ||
                record.itemId != chapter.itemId) {
              throw const FormatException('缓存已失效');
            }
            protected = record.keyHex.isNotEmpty;
            path = record.filePath;
            bytes = record.bytes;
          }
          if (protected) {
            if (check != null) {
              check.protected++;
              continue;
            }
            result.failures.add('$label 为受保护内容');
            continue;
          }
          progress('正在保存 $label');
          final file = await _ownedFile(root, path);
          if (bytes <= 0 || await file.length() != bytes) {
            throw const FormatException('文件不完整');
          }
          final ext = await checkedMediaExtension(file, audio: audio);
          if (check != null) {
            check.available++;
            continue;
          }
          if (stopped()) break;
          final suffix = chapter.title.isEmpty || chapter.title == label
              ? ''
              : '_${_safe(chapter.title, 12)}';
          result.paths.add(
            await _save(file, '${prefix}_$label$suffix.$ext', bytes),
          );
        } catch (error) {
          if (check != null) {
            check.problem ??= '$label ${_reason(error)}';
          } else {
            result.failures.add('$label ${_reason(error)}');
          }
        }
      }
    }
    return result;
  }

  Future<void> _comic(
    CachedContent entry,
    String title,
    MediaExportResult result,
    bool Function() stopped,
    void Function(String) progress, {
    MediaExportCheck? check,
  }) async {
    final store = library.comics.store;
    final root = Directory(
      p.join((await store.directoryResolver()).path, 'offline-comics'),
    );
    final images = comicFormat == ComicExportFormat.images;
    final name = '$title.${comicFormat.name}';
    final temp = images || check != null
        ? null
        : await (_hostSaves
                  ? await getTemporaryDirectory()
                  : Directory.systemTemp)
              .createTemp('comic-export-');
    final archive = temp == null ? null : File(p.join(temp.path, name));
    try {
      final encoder = archive == null
          ? null
          : (ZipFileEncoder()
              ..create(archive.path, level: ZipFileEncoder.store));
      var added = 0;
      String? imageFolder;
      try {
        for (final (index, chapter) in entry.chapters.indexed) {
          if (stopped()) return;
          if (!entry.cachedIds.contains(chapter.itemId)) continue;
          final folder = '第${_number(index)}话';
          final files = await store.chapter(entry.item, chapter.itemId);
          if (!files.complete) throw FormatException('$folder 缓存不完整');
          final pages = files.images;
          for (final (i, image) in pages.indexed) {
            if (stopped()) return;
            progress('$folder · 第 ${i + 1} / ${pages.length} 页');
            final file = await _ownedFile(root, image.localPath!);
            final ext = _imageExtension(await _header(file));
            if (check != null) continue;
            final page = '${_number(i)}.$ext';
            if (encoder != null) {
              await encoder.addFile(
                file,
                '$folder/$page',
                ZipFileEncoder.store,
              );
            } else {
              imageFolder ??= await _newImageFolder(title);
              result.paths.add(
                await _save(
                  file,
                  '${folder}_$page',
                  await file.length(),
                  folder: imageFolder,
                ),
              );
            }
            added++;
          }
          if (check != null) check.available++;
        }
      } finally {
        await encoder?.close();
      }
      if (archive != null && added > 0 && !stopped()) {
        progress('正在保存 $name');
        result.paths.add(await _save(archive, name, await archive.length()));
      }
    } catch (error) {
      if (check != null) {
        check.available = 0;
        check.problem = _reason(error);
      } else {
        result.failures.add(_reason(error));
      }
    } finally {
      await temp?.delete(recursive: true);
    }
  }

  static Future<File> _ownedFile(Directory root, String path) async {
    final file = File(path);
    if (!p.isWithin(
          await root.resolveSymbolicLinks(),
          await file.resolveSymbolicLinks(),
        ) ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException('缓存路径无效');
    }
    return file;
  }

  static String _number(int index) => (index + 1).toString().padLeft(4, '0');
  static String _safe(String text, int length) {
    final name = String.fromCharCodes(text.runes.take(length))
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .trim()
        .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    return name.isEmpty ? '未命名' : name;
  }

  static String _reason(Object error) =>
      error is FormatException ? error.message : '保存失败，请检查缓存、空间和目录权限';

  static Future<String> _header(File file) async {
    final input = await file.open();
    try {
      return String.fromCharCodes(await input.read(32));
    } finally {
      await input.close();
    }
  }

  static String _imageExtension(String h) {
    if (h.startsWith('\xff\xd8\xff')) return 'jpg';
    if (h.startsWith('\x89PNG')) return 'png';
    if (h.startsWith('GIF8')) return 'gif';
    if (h.length >= 12 && h.startsWith('RIFF') && h.startsWith('WEBP', 8)) {
      return 'webp';
    }
    if (h.contains('ftypavif')) return 'avif';
    if (h.contains('ftyphei')) return 'heic';
    throw const FormatException('无法识别漫画图片格式');
  }

  Future<Directory> _outputDirectory() async {
    if (directory.isCustom) return Directory(directory.uri!);
    if (Platform.isMacOS) throw const FormatException('请重新选择导出目录');
    final root = await getDownloadsDirectory();
    if (root == null) throw const FormatException('请选择导出目录');
    return root;
  }

  Future<String> _newImageFolder(String title) async {
    // Android scoped storage cannot reliably enumerate folders belonging to
    // other apps. Give every export its own name, shared by all of its pages.
    if (_hostSaves) {
      return '${title}_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    }
    final root = await _outputDirectory();
    for (var n = 1; ; n++) {
      final name = n == 1 ? title : '$title ($n)';
      if (await FileSystemEntity.type(
            p.join(root.path, name),
            followLinks: false,
          ) ==
          FileSystemEntityType.notFound) {
        return name;
      }
    }
  }

  Future<String> _save(
    File file,
    String name,
    int size, {
    String? folder,
  }) async {
    if (_hostSaves) {
      const channel = AppMethodChannel('fqapp/downloads');
      final response = await channel
          .invokeMapMethod<String, Object?>('saveMediaFile', {
            'sourcePath': file.path,
            'fileName': name,
            'size': size,
            'directoryUri': directory.uri,
            'folder': folder,
          });
      return response!['path']! as String;
    }
    final root = await _outputDirectory();
    final dir = folder == null ? root : Directory(p.join(root.path, folder));
    await dir.create(recursive: true);
    if (folder != null &&
        !p.isWithin(
          await root.resolveSymbolicLinks(),
          await dir.resolveSymbolicLinks(),
        )) {
      throw const FormatException('导出目录无效');
    }
    for (var n = 1; ; n++) {
      final target = File(
        p.join(
          dir.path,
          n == 1
              ? name
              : '${p.basenameWithoutExtension(name)} ($n)${p.extension(name)}',
        ),
      );
      try {
        await target.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        await file.openRead().pipe(target.openWrite());
        if (await target.length() != size) {
          throw const FormatException('缓存文件已变更');
        }
        return target.path;
      } catch (_) {
        await target.delete();
        rethrow;
      }
    }
  }
}
