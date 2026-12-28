import 'dart:io';
import 'dart:math';
import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import 'package:path_provider/path_provider.dart';

/// Owns the single imported novel-reader background image.
class ReaderBackgroundStore {
  static ReaderBackgroundStore? _instance;

  static ReaderBackgroundStore get instance =>
      debugInstance ?? (_instance ??= ReaderBackgroundStore());

  @visibleForTesting
  static ReaderBackgroundStore? debugInstance;

  ReaderBackgroundStore({Future<Directory> Function()? rootDirectoryProvider})
    : _rootDirectoryProvider =
          rootDirectoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _rootDirectoryProvider;
  Future<Directory>? _directoryFuture;
  static final _random = Random.secure();

  Future<Directory> _directory() => _directoryFuture ??= _createDirectory();

  Future<Directory> _createDirectory() async {
    final root = await _rootDirectoryProvider();
    return Directory(
      '${root.path}${Platform.pathSeparator}reader-backgrounds',
    ).create(recursive: true);
  }

  /// Copies source bytes unchanged. The selected source path is never retained.
  Future<String> importFile(String sourcePath, String name) async {
    return importBytes(await File(sourcePath).readAsBytes(), name);
  }

  Future<String> importBytes(Uint8List bytes, String name) async {
    final directory = await _directory();
    final safeName = name
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .characters
        .take(120)
        .join();
    final suffix = List.generate(
      12,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    final target = File(
      '${directory.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}-$suffix-${safeName.isEmpty ? 'background' : safeName}',
    );
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  }

  Future<void> delete(String path) async {
    if (path.isEmpty) return;
    try {
      final directory = await _directory();
      final expected = await directory.absolute.resolveSymbolicLinks();
      final file = File(path).absolute;
      final parent = await file.parent.resolveSymbolicLinks();
      if (parent != expected) return;
      await file.delete();
    } on FileSystemException {
      // Missing is already the desired state.
    }
  }

  Future<bool> exists(String path) async {
    if (path.isEmpty) return false;
    try {
      final directory = await _directory();
      final expected = await directory.absolute.resolveSymbolicLinks();
      final file = File(path).absolute;
      return await file.parent.resolveSymbolicLinks() == expected &&
          await file.exists();
    } on FileSystemException {
      return false;
    }
  }
}
