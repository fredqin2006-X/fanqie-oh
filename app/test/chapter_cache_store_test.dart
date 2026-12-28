import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'fqapp-chapter-cache-test-',
    );
    Hive.init(directory.path);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'catalog and text survive reopening, including colliding chapter IDs',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book('a'));
      await store.saveBook(_book('b'));
      await _write(store, 'a', 'same', '第一本正文');
      await _write(store, 'b', 'same', '第二本正文');
      await Hive.close();

      final reopened = ChapterCacheStore();
      expect(await reopened.read(bookId: 'a', chapterId: 'same'), '第一本正文');
      expect(await reopened.read(bookId: 'b', chapterId: 'same'), '第二本正文');
      final books = await reopened.books();
      expect(books.map((entry) => entry.book.id), containsAll(['a', 'b']));
      expect(books.first.book.chapters.single.title, '第一章');
      expect((await reopened.stats()).chapterCount, 2);
    },
  );

  test(
    'cold reads and subsequent writes avoid decoding unrelated bodies',
    () async {
      var reads = 0;
      Hive.registerAdapter(_BodyMarkerAdapter(() => reads++), override: true);
      final store = ChapterCacheStore();
      await _write(store, 'other', 'a', '另一章正文');
      await _write(store, 'download', 'p', '离线正文', pinned: true);
      await _write(store, 'recent', 'b', '当前章节');
      await Hive.close();

      // Simulate an existing on-disk cache. The marker is decoded only if Hive
      // reads the value, independently of machine speed or disk caching.
      final seed = await Hive.openBox<dynamic>('chapter_cache_v1');
      const key = 'chapter:["other","a"]';
      await seed.put(key, {...seed.get(key) as Map, 'marker': _BodyMarker()});
      await Hive.close();
      reads = 0;

      final reopened = ChapterCacheStore(maxEntries: 3);
      expect(
        await reopened.read(bookId: 'recent', chapterId: 'missing'),
        isNull,
      );
      expect(await reopened.read(bookId: 'recent', chapterId: 'b'), '当前章节');
      expect(reads, 0);
      await _write(reopened, 'recent', 'c', '下一章');
      expect(reads, 0);
      expect(await reopened.read(bookId: 'other', chapterId: 'a'), '另一章正文');
      expect(reads, 1);

      // At capacity, a second eviction reuses metadata, not chapter text.
      await _write(reopened, 'recent', 'd', '第四章');
      final afterFirstTrim = reads;
      await _write(reopened, 'recent', 'e', '第五章');
      expect(reads, afterFirstTrim);
      expect(await reopened.cachedChapterIds('recent'), {'d', 'e'});
      expect(await reopened.cachedChapterIds('other'), {'a'});
      expect(await reopened.read(bookId: 'download', chapterId: 'p'), '离线正文');
    },
  );

  for (final mode in ['stale', 'interrupted', 'legacy']) {
    test(
      'repair automatic byte budget after same-key replacement ($mode)',
      () async {
        final store = ChapterCacheStore(maxBytes: 8);
        await _write(store, 'a', '1', 'a');
        await _write(store, 'manual', '1', 'manual', pinned: true);
        final catalog = Hive.box<dynamic>('chapter_cache_catalog_v1');
        final before = catalog.get('book:a');
        await _write(store, 'a', '1', '12345678');
        // Simulate an old catalogue surviving the replacement of the body.
        await catalog.put('book:a', before);
        if (mode == 'interrupted') await catalog.put('size:a', -1);
        if (mode == 'legacy') await catalog.delete('size:a');
        await Hive.close();

        final reopened = ChapterCacheStore(maxBytes: 8);
        await _write(reopened, 'a', '2', 'abc');
        expect(await reopened.read(bookId: 'a', chapterId: '1'), isNull);
        expect(await reopened.read(bookId: 'a', chapterId: '2'), 'abc');
        expect((await reopened.stats(bookId: 'a')).byteCount, 3);
        expect(await reopened.cachedChapterIds('a'), {'2'});
        expect(await reopened.read(bookId: 'manual', chapterId: '1'), 'manual');
        await reopened.clear(bookId: 'a');
        expect(
          Hive.box('chapter_cache_catalog_v1').containsKey('size:a'),
          isFalse,
        );
      },
    );
  }

  test('budget recovery is scoped to the affected automatic book', () async {
    var reads = 0;
    Hive.registerAdapter(_BodyMarkerAdapter(() => reads++), override: true);
    final store = ChapterCacheStore();
    await _write(store, 'other', '1', 'healthy');
    await _write(store, 'manual', '1', 'manual', pinned: true);
    await _write(store, 'stale', '1', 'a');
    final catalog = Hive.box('chapter_cache_catalog_v1');
    await catalog.put('size:stale', -1);
    final data = Hive.lazyBox('chapter_cache_v1');
    for (final key in data.keys.toList()) {
      final body = await data.get(key) as Map;
      await data.put(key, {
        ...body,
        if (body['bookId'] == 'stale') ...{
          'bytes': 8,
          'text': '12345678',
        } else
          'marker': _BodyMarker(),
      });
    }
    await Hive.close();
    reads = 0;
    final reopened = ChapterCacheStore();
    await _write(reopened, 'new', '1', 'abc');
    expect((await reopened.stats(bookId: 'stale')).byteCount, 8);
    expect(reads, 0);
    expect(await reopened.read(bookId: 'manual', chapterId: '1'), 'manual');
    expect(reads, 1);
  });

  test(
    'replacing a mismatched body charges its full size without a foreign pin',
    () async {
      final store = ChapterCacheStore(maxBytes: 8);
      await _write(store, 'a', '1', 'abc');
      final data = Hive.lazyBox('chapter_cache_v1');
      await data.put('chapter:["a","2"]', {
        'bookId': 'other',
        'chapterId': '2',
        'text': 'xxx',
        'pinned': true,
      });
      expect((await store.verifiedBooks()).single.verifiedChapterIds, {'1'});
      await _write(store, 'a', '2', '123456');
      expect(await store.cachedChapterIds('a'), {'2'});
      expect((await store.stats()).byteCount, 6);
      expect((await store.books()).single.pinned, isFalse);
    },
  );

  test('one invalid chapter does not trigger repeated full scans', () async {
    var reads = 0;
    Hive.registerAdapter(_BodyMarkerAdapter(() => reads++), override: true);
    final store = ChapterCacheStore();
    for (var i = 0; i < 4; i++) {
      await _write(store, 'b$i', '1', 'text', pinned: true);
    }
    await Hive.close();
    final seed = await Hive.openBox<dynamic>('chapter_cache_v1');
    for (final key in seed.keys.toList()) {
      await seed.put(key, {...seed.get(key) as Map, 'marker': _BodyMarker()});
    }
    await seed.put('chapter:["b0","invalid"]', {'text': 42});
    await Hive.close();

    final reopened = ChapterCacheStore();
    await reopened.read(bookId: 'b0', chapterId: '1');
    final books = await reopened.verifiedBooks();
    expect(books, hasLength(4));
    reads = 0;
    for (final summary in books) {
      expect(summary.verifiedChapterIds, {'1'});
      expect(await reopened.cachedChapterIds(summary.book.id), {'1'});
    }
    expect(reads, 0);
    // A valid replacement must immediately count towards coverage again.
    await _write(reopened, 'b0', 'invalid', 'fixed', pinned: true);
    expect(await reopened.cachedChapterIds('b0'), {'1', 'invalid'});
    expect((await reopened.stats()).chapterCount, 5);
    expect(reads, 0);
  });

  test('refreshing a pinned chapter keeps its persisted pin state', () async {
    final store = ChapterCacheStore(maxEntries: 1);
    await _write(store, 'a', '1', '下载时的正文', pinned: true);
    await _write(store, 'a', '1', '刷新后的正文');

    final box = Hive.lazyBox<dynamic>('chapter_cache_v1');
    final record = await box.get('chapter:["a","1"]') as Map;
    expect(record['text'], '刷新后的正文');
    expect(record['pinned'], isTrue);

    await _write(store, 'b', '2', '普通自动缓存');
    await _write(store, 'b', '3', '更新的自动缓存');
    expect(await store.cachedChapterIds('a'), {'1'});
    expect(await store.cachedChapterIds('b'), {'3'});
  });

  test(
    'catalogue write failure restores the previous chapter body and pin',
    () async {
      final initial = ChapterCacheStore();
      await _write(initial, 'a', '1', '旧的缓存正文', pinned: true);
      await Hive.close();

      final store = ChapterCacheStore(hive: _FailingCatalogueHive());
      await expectLater(
        _write(store, 'a', '1', '刷新后的缓存正文'),
        throwsA(isA<StateError>()),
      );

      expect(await store.read(bookId: 'a', chapterId: '1'), '旧的缓存正文');
      expect(await store.cachedChapterIds('a'), {'1'});
      expect((await store.stats(bookId: 'a')).byteCount, 18);
      final body =
          await Hive.lazyBox<dynamic>(
                'chapter_cache_v1',
              ).get('chapter:["a","1"]')
              as Map;
      expect(body['pinned'], isTrue);
    },
  );

  test(
    'legacy chapter box catalogue migrates without opening the body box',
    () async {
      final legacy = await Hive.openBox<dynamic>('chapter_cache_v1');
      await legacy.put('book:legacy', {
        'id': 'legacy',
        'title': '旧书',
        'cover': '',
        'chapters': [
          {'itemId': '1', 'title': '第一章', 'volumeName': ''},
        ],
      });
      await legacy.put('chapter:["legacy","1"]', {
        'bookId': 'legacy',
        'chapterId': '1',
        'title': '第一章',
        'text': '旧正文',
        'bytes': 9,
      });
      await legacy.close();

      final store = ChapterCacheStore();
      final books = await store.books();
      expect(books.single.book.id, 'legacy');
      expect(books.single.stats.chapterCount, 1);
      expect(books.single.stats.byteCount, 9);
      expect(Hive.isBoxOpen('chapter_cache_v1'), isFalse);
    },
  );

  test('catalogue queries do not open the chapter body box', () async {
    final store = ChapterCacheStore();
    await store.saveBook(_book('a'));
    await store.books();
    await store.savedCatalogue('a');
    await store.cachedBook('a');
    await store.cachedChapterIds('a');
    await store.stats();
    expect(Hive.isBoxOpen('chapter_cache_v1'), isFalse);
  });

  test('a reopened cache reuses the persisted byte count', () async {
    final store = ChapterCacheStore();
    await _write(store, 'a', '1', '中文正文');
    expect(store.textEncodes, 0);
    await Hive.close();

    final reopened = ChapterCacheStore();
    expect((await reopened.stats()).byteCount, 12);
    expect((await reopened.books()).single.stats.byteCount, 12);
    expect(reopened.textEncodes, 0);
  });

  test(
    'offline illustration bytes follow saved images across reopen and clear',
    () async {
      const bookIds = ['a', 'shuqi:123'];
      const url = 'https://images.example.test/chapter.png';
      final store = ChapterCacheStore();
      expect(await store.offlineIllustrationBytes(bookIds), isEmpty);
      for (final id in bookIds) {
        await store.write(
          bookId: id,
          chapterId: '1',
          title: '第一章',
          text: '中文正文',
          pinned: true,
        );
      }
      await store.saveOfflineIllustration('a', '1', url, Uint8List(7));
      await store.saveOfflineIllustration(
        'a',
        '1',
        'https://images.example.test/another.png',
        Uint8List(11),
      );
      await store.saveOfflineIllustration('shuqi:123', '1', url, Uint8List(19));
      await Hive.close();

      final reopened = ChapterCacheStore();
      expect(await reopened.offlineIllustrationBytes(bookIds), {
        'a': 18,
        'shuqi:123': 19,
      });
      expect(Hive.isBoxOpen('chapter_cache_v1'), isFalse);
      expect((await reopened.stats(bookId: 'a')).byteCount, 12);

      await reopened.saveOfflineIllustration(
        'a',
        '1',
        '$url?x-expires=99&x-signature=rotated',
        Uint8List(13),
      );
      expect(await reopened.offlineIllustrationBytes(bookIds), {
        'a': 24,
        'shuqi:123': 19,
      });
      await reopened.clear(bookId: 'a');
      expect(await reopened.offlineIllustrationBytes(bookIds), {
        'shuqi:123': 19,
      });
      await reopened.clear();
      expect(await reopened.offlineIllustrationBytes(bookIds), isEmpty);
    },
  );

  test('evicts least recently read text and enforces the byte limit', () async {
    final store = ChapterCacheStore(maxEntries: 2, maxBytes: 12);
    await _write(store, 'a', '1', 'aaaa');
    await _write(store, 'a', '2', 'bbbb');
    await store.read(bookId: 'a', chapterId: '1');
    await _write(store, 'a', '3', 'cccc');
    expect(await store.cachedChapterIds('a'), {'1', '3'});
    await _write(store, 'a', '4', 'dddddddddd');
    expect(await store.cachedChapterIds('a'), {'4'});
    expect((await store.stats()).byteCount, 10);
    await expectLater(_write(store, 'a', '5', 'x' * 13), throwsStateError);
    await _write(store, 'a', '6', 'e');
    expect(await store.cachedChapterIds('a'), {'4', '6'});
  });

  test(
    'a catalogue saved before its first chapter survives other evictions',
    () async {
      final store = ChapterCacheStore(maxEntries: 2);
      // The download sheet saves the catalogues before any chapter lands.
      await store.saveBook(_book('a'));
      await store.saveBook(_book('x'));
      await _write(store, 'x', '1', '正文一');
      await _write(store, 'x', '2', '正文二');
      // Another book's write evicts a chapter while 'x' still has text cached.
      await _write(store, 'x', '3', '正文三');
      final box = Hive.box('chapter_cache_catalog_v1');
      // A catalogue survives while any of its chapters is still cached.
      expect(box.containsKey('book:x'), isTrue);
      // The interrupted download of 'a' resumes and fills its chapters.
      await _write(store, 'a', '1', '正文一');
      expect(box.containsKey('book:x'), isTrue);
      expect(
        (await store.books()).map((entry) => entry.book.id),
        contains('a'),
      );
      // A detached catalogue is kept while it is young and within the
      // detached cap; only the TTL sweep or the cap collects it (both are
      // covered by review_fix_b02_test.dart). 'a' keeps growing and stays
      // listed, while x has no chapters left to be listed.
      await _write(store, 'a', '2', '正文二');
      await _write(store, 'a', '3', '正文三');
      expect(box.containsKey('book:x'), isTrue);
      expect(box.containsKey('book:a'), isTrue);
      expect((await store.books()).map((entry) => entry.book.id), ['a']);
    },
  );

  test(
    'clear is ordered after pending writes and preserves reading history',
    () async {
      final store = ChapterCacheStore();
      final history = await Hive.openBox('history');
      await history.put('a', {'position': 35});
      final operations = [
        store.saveBook(_book('a')),
        _write(store, 'a', 'same', '正文'),
        store.clear(bookId: 'a'),
      ];
      await Future.wait(operations);
      expect((await store.stats()).chapterCount, 0);
      expect(await store.books(), isEmpty);
      expect(history.get('a')['position'], 35);
      await _write(store, 'b', 'same', '正文二');
      await store.clear();
      expect((await store.stats()).byteCount, 0);
      expect(history.get('a')['position'], 35);
    },
  );

  test(
    'damaged metadata cannot block cache reads or defeat capacity limits',
    () async {
      final store = ChapterCacheStore(maxBytes: 8);
      await store.saveBook(_book('a'));
      await store.read(bookId: 'a', chapterId: '__open__');
      final box = Hive.lazyBox('chapter_cache_v1');
      await box.put('chapter:["a","same"]', {
        'bookId': 'a',
        'chapterId': 'same',
        'text': 'abcdef',
        'bytes': 1,
        'accessedAt': 'invalid',
        42: 'invalid map key',
      });
      expect((await store.stats()).byteCount, 6);
      expect((await store.books()).single.stats.byteCount, 6);
      expect(await store.read(bookId: 'a', chapterId: 'same'), 'abcdef');
      await _write(store, 'a', 'new', 'xyz');
      expect(await store.cachedChapterIds('a'), {'new'});
      expect((await store.stats()).byteCount, 3);
    },
  );

  test(
    'a stored count equal to the ASCII length is re-measured for CJK text',
    () async {
      final store = ChapterCacheStore(maxBytes: 8);
      await store.saveBook(_book('a'));
      await store.read(bookId: 'a', chapterId: '__open__');
      final box = Hive.lazyBox('chapter_cache_v1');
      // 1000 个汉字：UTF-16 长度 1000，真实 UTF-8 是 3000 字节。旧的
      // [len, len*3] 校验会把这个少报的 len 当成合法测量值，容量上限失效。
      await box.put('chapter:["a","same"]', {
        'bookId': 'a',
        'chapterId': 'same',
        'text': '汉' * 1000,
        'bytes': 1000,
      });
      expect((await store.stats()).byteCount, 3000);
      expect(store.textEncodes, 1);
    },
  );

  test(
    'an all-ASCII count equal to the code-unit length is still trusted',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book('a'));
      await store.read(bookId: 'a', chapterId: '__open__');
      final box = Hive.lazyBox('chapter_cache_v1');
      await box.put('chapter:["a","same"]', {
        'bookId': 'a',
        'chapterId': 'same',
        'text': 'abcdef',
        'bytes': 6,
      });
      expect((await store.stats()).byteCount, 6);
      expect(store.textEncodes, 0);
    },
  );

  test(
    'clearing a book removes damaged chapter records without touching others',
    () async {
      final store = ChapterCacheStore();
      await store.saveBook(_book('a'));
      await store.saveBook(_book('ab'));
      await _write(store, 'ab', 'same', 'Unrelated content');
      await store.read(bookId: 'a', chapterId: '__open__');
      final box = Hive.lazyBox('chapter_cache_v1');
      await box.put('chapter:["a","same"]', {'text': 42});
      await box.put('chapter:["a","truncated"]', 'truncated data');
      await store.clear(bookId: 'a');
      expect(box.containsKey('chapter:["a","same"]'), isFalse);
      expect(box.containsKey('chapter:["a","truncated"]'), isFalse);
      expect(
        await store.read(bookId: 'ab', chapterId: 'same'),
        'Unrelated content',
      );
    },
  );

  test(
    'clear fences a chapter and catalogue write already in flight',
    () async {
      final store = ChapterCacheStore();
      final book = _book('a');
      await store.saveBook(book);
      final token = store.writeToken(book.id);
      final pendingWrite = store.writeIfCurrent(
        token: token,
        bookId: book.id,
        chapterId: 'late',
        title: '迟到章节',
        text: '删除后返回的正文',
      );
      final pendingCatalogue = store.saveBookIfCurrent(book, token: token);

      await store.clear(bookId: book.id);
      expect(await pendingWrite, isFalse);
      expect(await pendingCatalogue, isFalse);
      expect(await store.read(bookId: book.id, chapterId: 'late'), isNull);
      expect(await store.cachedBook(book.id), isNull);
    },
  );

  test(
    'an access-time write failure does not hide readable offline text',
    () async {
      final store = ChapterCacheStore(hive: _ReadOnlyHive());
      expect(
        await store.read(bookId: 'a', chapterId: 'same'),
        'Readable content',
      );
    },
  );

  test(
    'clearing waits out an active pinned download without restoring it',
    () async {
      final store = ChapterCacheStore();
      final entered = Completer<void>();
      final response = Completer<String>();
      final download = ChapterDownload(
        cache: store,
        book: _book('a'),
        loader: (_) {
          entered.complete();
          return response.future;
        },
      );
      addTearDown(download.dispose);

      final running = download.start(startIndex: 0, count: 1, pin: true);
      await entered.future;
      await store.clear(bookId: 'a');
      response.complete('下载完成后的迟到正文');
      await running;

      expect(await store.read(bookId: 'a', chapterId: 'same'), isNull);
      expect(await store.cachedBook('a'), isNull);
      expect(await store.savedCatalogue('a'), isNull);
      expect(download.value.running, isFalse);
    },
  );

  test(
    'clear deliberately removes chapters the user pinned for offline use',
    () async {
      final store = ChapterCacheStore();
      await store.write(
        bookId: 'a',
        chapterId: 'same',
        title: '第一章',
        text: '固定离线章节',
        pinned: true,
      );
      expect((await store.books()).single.pinned, isTrue);

      await store.clear(bookId: 'a');

      expect(await store.cachedChapterIds('a'), isEmpty);
      expect(await store.books(), isEmpty);
    },
  );

  test(
    'an unpinned batch larger than the cap evicts its own opening chapters',
    () async {
      // Why a download has to be pinned: under the automatic budget, an uncapped
      // "download everything" deletes the chapters the reader is standing on and
      // leaves only the tail of the catalogue.
      final store = ChapterCacheStore(maxEntries: 3);
      for (var index = 1; index <= 6; index++) {
        await _write(store, 'a', '$index', '正文$index');
      }
      expect(await store.cachedChapterIds('a'), {'4', '5', '6'});
    },
  );

  test('eviction accounts for replaced bodies and reopened boxes', () async {
    final store = ChapterCacheStore(maxBytes: 6);
    await _write(store, 'a', '1', 'aa');
    await _write(store, 'a', '2', 'bb');
    await _write(store, 'a', '3', 'ccc');
    expect(await store.cachedChapterIds('a'), {'2', '3'});
    await _write(store, 'a', '2', 'bbbb');
    expect(await store.cachedChapterIds('a'), {'2'});

    await Hive.close();
    await _write(ChapterCacheStore(), 'a', '2', 'aa');
    await _write(store, 'a', '4', 'bb');
    await _write(store, 'a', '5', 'cccc');
    expect(await store.cachedChapterIds('a'), {'4', '5'});
    expect((await store.stats()).byteCount, 6);
  });

  test('a pinned download runs past the cap intact', () async {
    final store = ChapterCacheStore(maxEntries: 3);
    for (var index = 1; index <= 6; index++) {
      await _write(store, 'a', '$index', '正文$index', pinned: true);
    }
    expect(await store.cachedChapterIds('a'), {'1', '2', '3', '4', '5', '6'});
  });

  test('pinned downloads do not spend the automatic budget', () async {
    final store = ChapterCacheStore(maxEntries: 2);
    for (final id in ['p1', 'p2', 'p3']) {
      await _write(store, 'a', id, '下载$id', pinned: true);
    }
    for (final id in ['r1', 'r2', 'r3']) {
      await _write(store, 'b', id, '自动$id');
    }
    expect(await store.cachedChapterIds('a'), {'p1', 'p2', 'p3'});
    expect(await store.cachedChapterIds('b'), {'r2', 'r3'});
  });
}

class _BodyMarker {}

class _BodyMarkerAdapter extends TypeAdapter<_BodyMarker> {
  const _BodyMarkerAdapter(this.onRead);

  final void Function() onRead;

  @override
  final int typeId = 97;

  @override
  _BodyMarker read(BinaryReader reader) {
    onRead();
    return _BodyMarker();
  }

  @override
  void write(BinaryWriter writer, _BodyMarker obj) {}
}

class _ReadOnlyHive extends Fake implements HiveInterface {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      return Future<Box<dynamic>>.value(_ReadOnlyCatalogue());
    }
    if (invocation.memberName == #openLazyBox) {
      return Future<LazyBox<dynamic>>.value(_ReadOnlyBox());
    }
    if (invocation.memberName == #isBoxOpen) {
      return false;
    }
    if (invocation.memberName == #boxExists) {
      return Future<bool>.value(false);
    }
    return super.noSuchMethod(invocation);
  }
}

class _ReadOnlyCatalogue extends Fake implements Box<dynamic> {
  @override
  bool get isOpen => true;
}

class _ReadOnlyBox extends Fake implements LazyBox<dynamic> {
  @override
  bool get isOpen => true;

  @override
  Future<dynamic> get(dynamic key, {dynamic defaultValue}) async => {
    'bookId': 'a',
    'chapterId': 'same',
    'text': 'Readable content',
    'accessedAt': 0,
  };

  @override
  Future<void> put(dynamic key, dynamic value) async =>
      throw StateError('Disk is read-only');
}

class _FailingCatalogueHive extends Fake implements HiveInterface {
  bool _failCatalogueWrite = true;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      final name = invocation.positionalArguments.first as String;
      final opened = Hive.openBox<dynamic>(name);
      if (name != 'chapter_cache_catalog_v1') return opened;
      return opened.then<Box<dynamic>>(
        (box) => _FailingCatalogueBox(
          box,
          shouldFailPut: (key) {
            if (!_failCatalogueWrite || key != 'book:a') return false;
            _failCatalogueWrite = false;
            return true;
          },
        ),
      );
    }
    if (invocation.memberName == #boxExists) {
      return Hive.boxExists(invocation.positionalArguments.first as String);
    }
    if (invocation.memberName == #openLazyBox) {
      return Hive.openLazyBox<dynamic>(
        invocation.positionalArguments.first as String,
      );
    }
    if (invocation.memberName == #lazyBox) {
      return Hive.lazyBox<dynamic>(
        invocation.positionalArguments.first as String,
      );
    }
    if (invocation.memberName == #isBoxOpen) {
      return Hive.isBoxOpen(invocation.positionalArguments.first as String);
    }
    return super.noSuchMethod(invocation);
  }
}

class _FailingCatalogueBox extends Fake implements Box<dynamic> {
  final Box<dynamic> _delegate;
  final bool Function(dynamic key) _shouldFailPut;

  _FailingCatalogueBox(this._delegate, {required this._shouldFailPut});

  @override
  bool get isOpen => _delegate.isOpen;

  @override
  bool get isNotEmpty => _delegate.isNotEmpty;

  @override
  Iterable<dynamic> get keys => _delegate.keys;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _delegate.get(key, defaultValue: defaultValue);

  @override
  bool containsKey(dynamic key) => _delegate.containsKey(key);

  @override
  Future<void> put(dynamic key, dynamic value) {
    if (_shouldFailPut(key)) {
      throw StateError('Injected catalogue write failure');
    }
    return _delegate.put(key, value);
  }
}

CachedBook _book(String id) => CachedBook(
  id: id,
  title: '书籍$id',
  chapters: [Chapter(itemId: 'same', title: '第一章', volumeName: '正文')],
);

Future<void> _write(
  ChapterCacheStore store,
  String book,
  String chapter,
  String text, {
  bool pinned = false,
}) => store.write(
  bookId: book,
  chapterId: chapter,
  title: chapter,
  text: text,
  pinned: pinned,
);
