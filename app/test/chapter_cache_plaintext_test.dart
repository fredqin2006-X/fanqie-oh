import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-chapter-plain-');
    Hive.init(directory.path);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'chapter text uses its original plaintext box and reads offline after restart',
    () async {
      const text = 'PLAINTEXT-CHAPTER-BODY-9d2e4a';
      await ChapterCacheStore().write(
        bookId: 'book1',
        chapterId: 'c1',
        title: '第一章',
        text: text,
      );
      await Hive.close();
      expect(
        utf8.decode(
          File('${directory.path}/chapter_cache_v1.hive').readAsBytesSync(),
          allowMalformed: true,
        ),
        contains(text),
      );
      expect(await Hive.boxExists('chapter_cache_v1_enc'), isFalse);
      final reopened = ChapterCacheStore();
      expect(await reopened.read(bookId: 'book1', chapterId: 'c1'), text);
      expect(await reopened.cachedChapterIds('book1'), {'c1'});
    },
  );

  test(
    'legacy encrypted chapters migrate before normal cache catalogue reconstruction',
    () async {
      final key = Hive.generateSecureKey();
      final storage = InMemorySecureKeyStorage();
      await storage.write(SecureKeyProvider.hiveBoxKeyName, base64Encode(key));
      final encrypted = await Hive.openBox<dynamic>(
        'chapter_cache_v1_enc',
        encryptionCipher: HiveAesCipher(key),
      );
      await encrypted.put('chapter:["book1","c1"]', {
        'bookId': 'book1',
        'chapterId': 'c1',
        'title': '第一章',
        'text': 'MIGRATED-BODY',
        'bytes': 13,
        'accessedAt': 0,
      });
      await encrypted.close();
      await LegacyEncryptedHiveMigration.run(
        keys: SecureKeyProvider(storage: storage),
      );
      final store = ChapterCacheStore();
      expect(
        await store.read(bookId: 'book1', chapterId: 'c1'),
        'MIGRATED-BODY',
      );
      expect(await Hive.boxExists('chapter_cache_v1'), isTrue);
      expect(await Hive.boxExists('chapter_cache_v1_enc'), isFalse);
    },
  );
}
