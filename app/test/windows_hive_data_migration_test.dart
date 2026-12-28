import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/windows_hive_data_migration.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory documents;
  late Directory support;
  late Directory target;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fqapp-windows-hive-');
    documents = Directory(p.join(root.path, '用户 文档'))..createSync();
    support = Directory(p.join(root.path, 'AppData', 'Roaming', 'novel-sound'));
    target = Directory(p.join(support.path, 'hive'));
    WindowsHiveDataMigration.takePendingUserWarning();
  });

  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<WindowsHiveDataMigration> prepare() =>
      WindowsHiveDataMigration.prepare(
        documentsDirectory: () async => documents,
        supportDirectory: () async => support,
      );

  test(
    'only app-owned Hive files move; originals stay until cleanup',
    () async {
      final source = File(p.join(documents.path, 'chapter_cache_v1_enc.hive'))
        ..writeAsBytesSync(List<int>.generate(4096, (i) => i % 251));
      final lock = File(p.join(documents.path, 'chapter_cache_v1_enc.lock'))
        ..writeAsStringSync('old lock');
      for (final name in ['keep.txt', 'other_app.hive', 'other_app.lock']) {
        File(p.join(documents.path, name)).writeAsStringSync('user data');
      }
      Directory(p.join(documents.path, 'nested')).createSync();
      File(
        p.join(documents.path, 'nested', 'history.hive'),
      ).writeAsStringSync('nested');

      final migration = await prepare();
      expect(migration.directory.path, target.path);
      expect(
        File(p.join(target.path, p.basename(source.path))).readAsBytesSync(),
        source.readAsBytesSync(),
      );
      expect(source.existsSync(), isTrue);
      await migration.complete();
      expect(source.existsSync(), isFalse);
      expect(lock.existsSync(), isFalse);
      for (final name in ['keep.txt', 'other_app.hive', 'other_app.lock']) {
        expect(
          File(p.join(documents.path, name)).readAsStringSync(),
          'user data',
        );
      }
      expect(
        File(
          p.join(documents.path, 'nested', 'history.hive'),
        ).readAsStringSync(),
        'nested',
      );
    },
  );

  test(
    'old user upgrade preserves real records across decrypt and restart with inventory',
    () async {
      final records = <String, Map<dynamic, dynamic>>{
        'shelf': {
          'novel:book-661': {
            'id': 'book-661',
            'title': '升级夹具',
            'kind': 'novel',
          },
        },
        'history': {
          'book-661': {'chapterId': 'chapter-7', 'position': 73.5},
        },
        'read_time': {'book-661': 3600},
        'chapter_cache_v1': {
          'book-661/chapter-7': {'text': '完整缓存正文\n第二行', 'updatedAt': 661},
        },
        'reader_bookmarks_v1': {
          'bookmark-661': {'chapter': 'chapter-7', 'offset': 73},
        },
        'ai_settings_v1': {'model': 'fixture-model', 'enabled': true},
        'ai_formal_v1': {
          'book-661': {'summary': '持久化 AI 记录', 'revision': 3},
        },
        'ai_requests_v1': {
          'request-661': {'status': 'complete', 'tokens': 128},
        },
      };
      final key = List<int>.generate(32, (i) => i);
      final storage = InMemorySecureKeyStorage();
      await storage.write(SecureKeyProvider.hiveBoxKeyName, base64Encode(key));
      Hive.init(documents.path);
      for (final entry in records.entries) {
        final box = await Hive.openBox<dynamic>(
          '${entry.key}_enc',
          encryptionCipher: HiveAesCipher(key),
        );
        await box.putAll(entry.value);
        await box.close();
      }
      await Hive.close();
      // Old versions leave .lock metadata even after a clean process exit.
      for (final name in records.keys) {
        File(
          p.join(documents.path, '${name}_enc.lock'),
        ).writeAsStringSync('{"isolated":false}');
      }
      File(p.join(documents.path, '我的笔记.txt')).writeAsStringSync('用户自己的文档');
      final before = await _inventory(documents);

      final migration = await prepare();
      final copied = await _inventory(target);
      // Verify the actual filesystem snapshot before the old root is cleaned.
      for (final entry in before.where((e) => e['name']!.endsWith('.hive'))) {
        expect(
          copied.singleWhere((file) => file['name'] == entry['name']),
          entry,
        );
      }
      Hive.init(migration.directory.path);
      await migration.complete();
      await LegacyEncryptedHiveMigration.run(
        keys: SecureKeyProvider(storage: storage),
      );
      await Hive.close();

      // Re-enter through the production resolver, not a hardcoded new path.
      final restarted = await prepare();
      Hive.init(restarted.directory.path);
      await restarted.complete();
      for (final entry in records.entries) {
        final box = await Hive.openBox<dynamic>(
          entry.key,
          crashRecovery: false,
        );
        expect(
          box.toMap(),
          entry.value,
          reason: 'durable ${entry.key} records after restart',
        );
        await box.close();
      }
      await Hive.close();
      final after = await _inventory(documents);
      expect(after.map((e) => e['name']), ['我的笔记.txt']);
      expect(after.single, before.singleWhere((e) => e['name'] == '我的笔记.txt'));
      final afterSupport = await _inventory(target);
      final report = _report(
        before,
        copied,
        after,
        afterSupport,
        records.length,
      );
      // CI and an explicit local acceptance run retain a reproducible artifact.
      final output = Platform.environment['FQAPP_MIGRATION_EVIDENCE_DIR'];
      if (output != null) {
        final directory = Directory(output)..createSync(recursive: true);
        await File(
          p.join(directory.path, 'inventory.md'),
        ).writeAsString(report);
        await File(p.join(directory.path, 'inventory.json')).writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'platform': Platform.operatingSystem,
            'boxesVerified': records.length,
            'beforeDocuments': before,
            'copiedSupport': copied,
            'afterDocuments': after,
            'afterSupport': afterSupport,
          }),
        );
      }
      // ignore: avoid_print
      print(report);
    },
  );

  test('interrupted staging is recopied from the latest legacy data', () async {
    final source = File(p.join(documents.path, 'shelf.hive'))
      ..writeAsStringSync('latest shelf');
    final stage = Directory(p.join(support.path, '.hive-migration-v1'))
      ..createSync(recursive: true);
    File(
      p.join(stage.path, 'shelf.hive'),
    ).writeAsStringSync('partial stale copy');
    final migration = await prepare();
    expect(migration.directory.path, target.path);
    expect(
      File(p.join(target.path, 'shelf.hive')).readAsStringSync(),
      'latest shelf',
    );
    await migration.complete();
    expect(source.existsSync(), isFalse);
    expect(stage.existsSync(), isFalse);
  });

  test(
    'failed preparation uses originals and retry does not publish partial data',
    () async {
      final source = File(p.join(documents.path, 'history.hive'))
        ..writeAsStringSync('saved history');
      final obstacle = File(p.join(support.path, '.hive-migration-v1'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('not a staging directory');
      final failed = await prepare();
      expect(failed.directory.path, documents.path);
      expect(failed.warning, contains('请勿手动删除'));
      expect(source.readAsStringSync(), 'saved history');
      expect(target.existsSync(), isFalse);
      source.writeAsStringSync('newer history after fallback');
      await obstacle.delete();
      final retry = await prepare();
      expect(
        File(p.join(retry.directory.path, 'history.hive')).readAsStringSync(),
        'newer history after fallback',
      );
      await retry.complete();
      expect(source.existsSync(), isFalse);
    },
  );

  test('committed directory never falls back to changed legacy data', () async {
    final source = File(p.join(documents.path, 'history.hive'))
      ..writeAsStringSync('original');
    final first = await prepare();
    // Simulates a cleanup interruption and an old version subsequently writing.
    source.writeAsStringSync('changed old-version data');
    File(
      p.join(target.path, 'history.hive'),
    ).writeAsStringSync('new canonical data');
    final retry = await prepare();
    expect(retry.directory.path, target.path);
    await retry.complete();
    expect(source.readAsStringSync(), 'changed old-version data');
    expect(retry.warning, contains('请勿手动删除'));
    expect(
      File(p.join(first.directory.path, 'history.hive')).readAsStringSync(),
      'new canonical data',
    );
  });

  test(
    'cleanup retries delete unchanged originals even after canonical writes',
    () async {
      final source = File(p.join(documents.path, 'history.hive'))
        ..writeAsStringSync('original');
      await prepare();
      File(
        p.join(target.path, 'history.hive'),
      ).writeAsStringSync('new canonical data');
      final retry = await prepare();
      await retry.complete();
      expect(source.existsSync(), isFalse);
      expect(
        File(p.join(target.path, 'history.hive')).readAsStringSync(),
        'new canonical data',
      );
      final laterFile = File(p.join(documents.path, 'shelf.hive'))
        ..writeAsStringSync('created later');
      await (await prepare()).complete();
      expect(laterFile.readAsStringSync(), 'created later');
    },
  );

  test(
    'cleanup keeps the last original if a committed copy is missing',
    () async {
      final source = File(p.join(documents.path, 'history.hive'))
        ..writeAsStringSync('saved history');
      final migration = await prepare();
      await File(p.join(target.path, 'history.hive')).delete();
      await expectLater(
        migration.complete(),
        throwsA(isA<FileSystemException>()),
      );
      expect(source.readAsStringSync(), 'saved history');
      await expectLater(prepare(), throwsA(isA<FileSystemException>()));
      expect(File(p.join(target.path, 'history.hive')).existsSync(), isFalse);
    },
  );

  test(
    'cleanup removes its recreated lock after an old process deleted metadata',
    () async {
      File(
        p.join(documents.path, 'history.hive'),
      ).writeAsStringSync('saved history');
      final lock = File(p.join(documents.path, 'history.lock'))
        ..writeAsStringSync('{"isolated":false}');
      await prepare();
      await lock.delete();
      final retry = await prepare();
      await retry.complete();
      expect(documents.listSync(), isEmpty);
      expect(retry.warning, isNull);
    },
  );

  for (final encrypted in [false, true]) {
    test(
      'cleanup retry follows ${encrypted ? "encrypted" : "plain"} compaction after reopen',
      () async {
        final name = encrypted ? 'history_enc' : 'history';
        final key = List<int>.generate(32, (i) => i);
        Hive.init(documents.path);
        final box = await Hive.openBox<dynamic>(
          name,
          encryptionCipher: encrypted ? HiveAesCipher(key) : null,
        );
        await box.put('book-661', 'saved history');
        await Hive.close();
        await File(
          p.join(documents.path, '$name.hive'),
        ).rename(p.join(documents.path, '$name.hivec'));
        await prepare(); // Simulate exit before cleanup.
        Hive.init(target.path);
        if (encrypted) {
          final storage = InMemorySecureKeyStorage();
          await storage.write(
            SecureKeyProvider.hiveBoxKeyName,
            base64Encode(key),
          );
          await LegacyEncryptedHiveMigration.run(
            keys: SecureKeyProvider(storage: storage),
          );
        }
        final reopened = await Hive.openBox<dynamic>('history');
        expect(reopened.get('book-661'), 'saved history');
        await Hive.close();
        await (await prepare()).complete();
        expect(documents.listSync(), isEmpty);
      },
    );
  }

  test(
    'active old Hive writer prevents copying and cleanup',
    () async {
      final source = File(p.join(documents.path, 'history.hive'))
        ..writeAsStringSync('saved history');
      final lockFile = File(p.join(documents.path, 'history.lock'));
      var writer = await lockFile.open(mode: FileMode.append);
      await writer.lock(FileLock.exclusive);
      try {
        final blocked = await prepare();
        expect(blocked.directory.path, documents.path);
        expect(target.existsSync(), isFalse);
        expect(source.readAsStringSync(), 'saved history');
      } finally {
        await writer.close();
      }
      final committed = await prepare();
      writer = await lockFile.open(mode: FileMode.append);
      await writer.lock(FileLock.exclusive);
      try {
        await committed.complete();
        expect(source.readAsStringSync(), 'saved history');
        expect(committed.warning, contains('请勿手动删除'));
      } finally {
        await writer.close();
      }
      await (await prepare()).complete();
      expect(source.existsSync(), isFalse);
    },
    skip: !Platform.isWindows,
  );

  test(
    'unreadable committed manifest fails startup instead of using stale data',
    () async {
      File(p.join(documents.path, 'history.hive')).writeAsStringSync('old');
      await prepare();
      File(
        p.join(target.path, '.migration-v1.json'),
      ).writeAsStringSync('corrupt');
      await expectLater(prepare(), throwsFormatException);
      expect(
        File(p.join(documents.path, 'history.hive')).readAsStringSync(),
        'old',
      );
    },
  );

  test(
    'unresolved support fails safely because canonical status is unknown',
    () async {
      await expectLater(
        WindowsHiveDataMigration.prepare(
          documentsDirectory: () async => documents,
          supportDirectory: () async =>
              throw const FileSystemException('unavailable'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(documents.listSync(), isEmpty);
    },
  );

  test('fresh install and restart never add Hive files to Documents', () async {
    final first = await prepare();
    Hive.init(first.directory.path);
    final shelf = await Hive.openBox<dynamic>('shelf');
    await shelf.put('book-661', 'fresh install');
    await Hive.close();
    final restarted = await prepare();
    Hive.init(restarted.directory.path);
    final reopened = await Hive.openBox<dynamic>('shelf');
    expect(reopened.get('book-661'), 'fresh install');
    await Hive.close();
    await restarted.complete();
    expect(documents.listSync(), isEmpty);
  });
}

Future<List<Map<String, String>>> _inventory(Directory directory) async {
  final result = <Map<String, String>>[];
  for (final file in directory.listSync().whereType<File>()) {
    result.add({
      'name': p.basename(file.path),
      'bytes': '${await file.length()}',
      'sha256': (await sha256.bind(file.openRead()).first).toString(),
    });
  }
  return result..sort((a, b) => a['name']!.compareTo(b['name']!));
}

String _report(
  List<Map<String, String>> before,
  List<Map<String, String>> copied,
  List<Map<String, String>> after,
  List<Map<String, String>> support,
  int count,
) {
  String table(List<Map<String, String>> files) =>
      '| 文件 | 字节 | SHA-256 |\n| --- | ---: | --- |\n${files.map((e) => '| ${e['name']} | ${e['bytes']} | ${e['sha256']} |').join('\n')}';
  return '# #661 Windows 等效路径升级验证\n\n'
      '平台：${Platform.operatingSystem}。使用临时中文/空格文档目录和 AppData/Roaming/novel-sound/hive；'
      '未接触真实用户目录。真实 Hive AES 加密文件 → 生产迁移器 → 既有解密迁移 → 关闭并重新启动 → '
      '$count 个数据盒的所有记录逐项一致。安全存储密钥为注入的固定测试值，未验证系统 DPAPI。\n\n'
      '## 迁移前 Documents（${before.length} 个文件）\n\n${table(before)}\n\n'
      '## 清理前 Support/hive 副本（${copied.length} 个文件）\n\n${table(copied)}\n\n'
      '## 迁移后 Documents（${after.length} 个文件，仅用户自己的文档）\n\n${table(after)}\n\n'
      '## 解密和重启后 Support/hive（${support.length} 个文件）\n\n${table(support)}\n';
}
