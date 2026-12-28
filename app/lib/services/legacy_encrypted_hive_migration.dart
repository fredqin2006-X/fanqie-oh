import 'dart:io';

import 'package:hive_ce/hive.dart';

import 'app_log.dart';
import 'secure_key_provider.dart';

/// Startup-only migration, before any store opens a box. Keep this step for
/// users skipping releases. Existing plaintext keys win, symmetrically with
/// the old plaintext-to-encrypted migration's destination-wins merge.
class LegacyEncryptedHiveMigration {
  LegacyEncryptedHiveMigration._();

  static Future<void> run({SecureKeyProvider? keys}) async {
    final homePath = (Hive as dynamic).homePath as String?;
    if (homePath == null) throw StateError('Hive 尚未初始化');
    final home = Directory(homePath);
    final names = <String>{};
    final pattern = RegExp(r'^(.+)_enc\.(hive|hivec|lock)$');
    // Never recurse into quarantine or touch files preserved by older builds.
    for (final file in home.listSync(followLinks: false).whereType<File>()) {
      final match = pattern.firstMatch(file.uri.pathSegments.last);
      if (match != null) names.add(match[1]!);
    }
    if (names.isEmpty) return;
    final key = await (keys ?? SecureKeyProvider.instance).readHiveKey();
    if (key == null) {
      AppLog.w('hive', '旧 Hive 密钥不可用，保留加密箱原文件，以明文箱继续启动；旧数据未恢复');
      return;
    }
    for (final name in names.toList()..sort()) {
      await _migrate(home, name, key);
    }
  }

  static Future<void> _migrate(
    Directory home,
    String name,
    List<int> key,
  ) async {
    final encryptedName = '${name}_enc';
    if (Hive.isBoxOpen(name) || Hive.isBoxOpen(encryptedName)) {
      throw StateError('旧加密箱迁移必须在 store 初始化前运行：$name');
    }
    var source = File('${home.path}/$encryptedName.hive');
    if (!source.existsSync()) {
      source = File('${home.path}/$encryptedName.hivec');
    }
    if (!source.existsSync()) return; // A lone lock is not an empty database.

    // Hive may truncate damaged tails, remove .hivec siblings or rewrite lock
    // files even on open. Read a disposable ciphertext copy so an unreadable
    // source always stays byte-for-byte intact under its original filename.
    final scratch = await Directory.systemTemp.createTemp('fqapp-legacy-hive-');
    LazyBox<dynamic>? encrypted;
    LazyBox<dynamic>? plain;
    try {
      await source.copy('${scratch.path}/$encryptedName.hive');
      try {
        encrypted = await Hive.openLazyBox<dynamic>(
          encryptedName,
          path: scratch.path,
          encryptionCipher: HiveAesCipher(key),
          crashRecovery: false,
        );
      } catch (error, stack) {
        AppLog.w(
          'hive',
          '旧加密箱 $encryptedName 不可读，保留原文件；旧数据未恢复',
          error: error,
          stack: stack,
        );
        return;
      }

      plain = await Hive.openLazyBox<dynamic>(name);
      final copied = <dynamic>{};
      final batch = <dynamic, dynamic>{};
      for (final entryKey in encrypted.keys) {
        final (readable, value) = await _readEncrypted(encrypted, entryKey);
        if (!readable) return;
        // Even conflicts must decode: unreadable source data is never deleted.
        if (plain.containsKey(entryKey)) continue;
        batch[entryKey] = value;
        copied.add(entryKey);
        if (batch.length >= 64) {
          await plain.putAll(batch);
          batch.clear();
        }
      }
      if (batch.isNotEmpty) await plain.putAll(batch);
      await plain.flush();
      await plain.close();

      // Verify durable data, not the write buffer. Compare only copied values:
      // conflicts intentionally keep the destination's newer plaintext value.
      plain = await Hive.openLazyBox<dynamic>(name, crashRecovery: false);
      for (final entryKey in encrypted.keys) {
        if (!plain.containsKey(entryKey)) {
          throw StateError('旧加密箱 $encryptedName 迁移校验失败，保留原文件');
        }
        final persisted = await plain.get(entryKey);
        if (!copied.contains(entryKey)) continue;
        final (readable, value) = await _readEncrypted(encrypted, entryKey);
        if (!readable) return;
        if (!_sameValue(value, persisted)) {
          throw StateError('旧加密箱 $encryptedName 迁移校验失败，保留原文件');
        }
      }
      await plain.close();
      await encrypted.close();
      // No original ciphertext is removed until every entry is durable.
      await Hive.deleteBoxFromDisk(encryptedName);
      AppLog.i('hive', '旧加密箱 $encryptedName 已迁移至明文箱 $name');
    } finally {
      try {
        await plain?.close();
        await encrypted?.close();
      } finally {
        try {
          await scratch.delete(recursive: true);
        } catch (error, stack) {
          AppLog.w('hive', '旧加密箱迁移临时副本清理失败', error: error, stack: stack);
        }
      }
    }
  }

  // Lazy open validates frame checksums, but decoding a value can still fail.
  // Only source reads degrade; destination write/verification errors propagate.
  static Future<(bool, dynamic)> _readEncrypted(
    LazyBox<dynamic> box,
    dynamic key,
  ) async {
    try {
      return (true, await box.get(key));
    } catch (error, stack) {
      AppLog.w(
        'hive',
        '旧加密箱 ${box.name} 条目不可读，保留原文件；旧数据未完整恢复',
        error: error,
        stack: stack,
      );
      return (false, null);
    }
  }

  static bool _sameValue(dynamic a, dynamic b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every(
            (key) => b.containsKey(key) && _sameValue(a[key], b[key]),
          );
    }
    if (a is List && b is List) {
      return a.length == b.length &&
          Iterable<int>.generate(a.length).every((i) => _sameValue(a[i], b[i]));
    }
    if (a is Set && b is Set) {
      return a.length == b.length &&
          a.every((value) => b.any((other) => _sameValue(value, other)));
    }
    return a == b || (a is double && b is double && a.isNaN && b.isNaN);
  }
}
