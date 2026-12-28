import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';

void main() {
  late Directory directory;
  late _Storage storage;
  late SecureKeyProvider provider;
  final key = List<int>.generate(32, (i) => i);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-hive-migration-');
    Hive.init(directory.path);
    storage = _Storage()..value = base64Encode(key);
    provider = SecureKeyProvider(storage: storage);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> encrypted(String name, Map<dynamic, dynamic> entries) async {
    final box = await Hive.openBox<dynamic>(
      '${name}_enc',
      encryptionCipher: HiveAesCipher(key),
    );
    await box.putAll(entries);
    await box.close();
  }

  test(
    'migrates every root box and preserves all nested values and key types',
    () async {
      final entries = <dynamic, dynamic>{
        7: null,
        'set': <String>{'first', 'second'},
        'record': {
          'nested': [
            1,
            true,
            '正文',
            {'value': 2.5},
          ],
        },
        for (var i = 0; i < 150; i++) 'chapter:$i': 'BODY-$i',
      };
      for (final name in ['history', 'chapter_cache_v1', 'future_store']) {
        await encrypted(name, entries);
      }
      await LegacyEncryptedHiveMigration.run(keys: provider);
      await Hive.close();
      for (final name in ['history', 'chapter_cache_v1', 'future_store']) {
        final plain = await Hive.openBox<dynamic>(name);
        expect(plain.toMap(), entries);
        expect(await Hive.boxExists('${name}_enc'), isFalse);
      }
      expect(storage.writes, 0);
      expect(storage.deletes, 0);
      expect(storage.value, base64Encode(key));
    },
  );

  test(
    'restart resumes a partial copy and keeps existing plaintext conflicts',
    () async {
      await encrypted('shelf', {
        'copied': 'old',
        'missing': 'recover',
        'conflict': 'old',
      });
      final partial = await Hive.openBox<dynamic>('shelf');
      await partial.putAll({
        'copied': 'newer',
        'conflict': null,
        'plain-only': 'keep',
      });
      await Hive.close();
      Hive.init(directory.path);
      await LegacyEncryptedHiveMigration.run(keys: provider);
      final plain = await Hive.openBox<dynamic>('shelf');
      expect(plain.toMap(), {
        'copied': 'newer',
        'missing': 'recover',
        'conflict': null,
        'plain-only': 'keep',
      });
      expect(await Hive.boxExists('shelf_enc'), isFalse);
      await plain.close();
      await LegacyEncryptedHiveMigration.run(keys: provider);
      expect((await Hive.openBox<dynamic>('shelf')).get('missing'), 'recover');
    },
  );

  test(
    'interruption after flush keeps ciphertext and restart finishes deletion',
    () async {
      await encrypted('history', {'entry': 'saved'});
      final file = File('${directory.path}/history_enc.hive');
      final original = file.readAsBytesSync();
      final ioZone = Zone.current;
      await expectLater(
        IOOverrides.runZoned(
          () => LegacyEncryptedHiveMigration.run(keys: provider),
          createFile: (path) => ioZone.run(
            () => path.replaceAll('\\', '/') == file.path.replaceAll('\\', '/')
                ? _DeleteFailure(file)
                : File(path),
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(file.readAsBytesSync(), original);
      expect((await Hive.openBox<dynamic>('history')).get('entry'), 'saved');
      await Hive.close();
      Hive.init(directory.path);
      await LegacyEncryptedHiveMigration.run(keys: provider);
      expect(await Hive.boxExists('history_enc'), isFalse);
      expect((await Hive.openBox<dynamic>('history')).get('entry'), 'saved');
    },
  );

  for (final failure in [
    'missing',
    'malformed',
    'wrong',
    'keystore',
    'corrupt-tail',
  ]) {
    test(
      '$failure preserves exact encrypted files and permits plaintext startup',
      () async {
        await encrypted('history', {'unreadable': 'old data'});
        final data = File('${directory.path}/history_enc.hive');
        final compact = File('${directory.path}/history_enc.hivec')
          ..writeAsStringSync('keep sibling');
        final lock = File('${directory.path}/history_enc.lock')
          ..writeAsStringSync('keep lock');
        switch (failure) {
          case 'missing':
            storage.value = null;
          case 'malformed':
            storage.value = 'bad-base64';
          case 'wrong':
            storage.value = base64Encode(List.filled(32, 99));
          case 'keystore':
            storage.error = PlatformException(
              code: 'KEYSTORE',
              message: 'AEADBadTagException',
            );
          case 'corrupt-tail':
            data.writeAsBytesSync([1, 2, 3], mode: FileMode.append);
        }
        final originals = {
          for (final file in [data, compact, lock])
            file.path: file.readAsBytesSync(),
        };
        await LegacyEncryptedHiveMigration.run(keys: provider);
        final plain = await Hive.openBox<dynamic>('history');
        await plain.put('new', 'works');
        expect(plain.get('unreadable'), isNull);
        for (final entry in originals.entries) {
          expect(File(entry.key).readAsBytesSync(), entry.value);
        }
        expect(storage.writes, 0);
        expect(storage.deletes, 0);
        expect(Directory('${directory.path}/quarantine').existsSync(), isFalse);
      },
    );
  }

  test(
    'plaintext-only users do not access secure storage or create encrypted boxes',
    () async {
      storage.error = StateError('must never be read');
      final plain = await Hive.openBox<dynamic>('history');
      await plain.put('existing', 'keep');
      await plain.close();
      await LegacyEncryptedHiveMigration.run(keys: provider);
      expect(storage.reads, 0);
      expect((await Hive.openBox<dynamic>('history')).get('existing'), 'keep');
      expect(await Hive.boxExists('history_enc'), isFalse);
    },
  );

  test(
    'late value decode failure preserves ciphertext and allows plaintext use',
    () async {
      Hive.registerAdapter(_OldValueAdapter());
      try {
        await encrypted('history', {'unsupported': _OldValue()});
      } finally {
        Hive.resetAdapters();
      }
      final source = File('${directory.path}/history_enc.hive');
      final original = source.readAsBytesSync();
      final existing = await Hive.openBox<dynamic>('history');
      await existing.put('unsupported', 'newer plaintext');
      await existing.close();
      await LegacyEncryptedHiveMigration.run(keys: provider);
      final plain = await Hive.openBox<dynamic>('history');
      expect(plain.get('unsupported'), 'newer plaintext');
      await plain.put('new', 'still usable');
      expect(plain.get('new'), 'still usable');
      expect(source.readAsBytesSync(), original);
    },
  );

  test(
    'compaction-only box migrates; lock-only and quarantine files stay intact',
    () async {
      await encrypted('history', {'entry': 'compacted'});
      await File(
        '${directory.path}/history_enc.hive',
      ).rename('${directory.path}/history_enc.hivec');
      final lock = File('${directory.path}/orphan_enc.lock')
        ..writeAsStringSync('keep');
      final quarantine = Directory('${directory.path}/quarantine')
        ..createSync();
      final preserved = File('${quarantine.path}/shelf_enc.hive')
        ..writeAsStringSync('user file');
      final unreadable = File('${directory.path}/shelf_enc.unreadable-123.hive')
        ..writeAsStringSync('old quarantine');
      await LegacyEncryptedHiveMigration.run(keys: provider);
      expect(
        (await Hive.openBox<dynamic>('history')).get('entry'),
        'compacted',
      );
      expect(await Hive.boxExists('history_enc'), isFalse);
      expect(lock.readAsStringSync(), 'keep');
      expect(preserved.readAsStringSync(), 'user file');
      expect(unreadable.readAsStringSync(), 'old quarantine');
    },
  );
}

class _OldValue {}

class _OldValueAdapter extends TypeAdapter<_OldValue> {
  @override
  final typeId = 77;
  @override
  _OldValue read(BinaryReader reader) => _OldValue();
  @override
  void write(BinaryWriter writer, _OldValue obj) {}
}

class _Storage implements SecureKeyStorage {
  String? value;
  Object? error;
  int reads = 0;
  int writes = 0;
  int deletes = 0;

  @override
  Future<String?> read(String key) async {
    expect(key, SecureKeyProvider.hiveBoxKeyName);
    reads++;
    if (error case final error?) throw error;
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
  }

  @override
  Future<void> delete(String key) async {
    deletes++;
  }
}

class _DeleteFailure extends Fake implements File {
  _DeleteFailure(this.file);
  final File file;
  @override
  String get path => file.path;
  @override
  bool existsSync() => file.existsSync();
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<File> copy(String newPath) => file.copy(newPath);
  @override
  Future<File> delete({bool recursive = false}) async =>
      throw FileSystemException('interrupted before ciphertext deletion', path);
}
