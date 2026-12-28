import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/reader_marks_backup.dart';
import 'package:fqapp/pages/local_marks_rebind_page.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_backup_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/pending_local_marks_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _bookmark = ReaderBookmark(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  title: '书签标题',
  text: '文件中的摘录',
  sourceOffset: 7,
  createdAt: 123,
);
const _paragraph = ReaderUnderline(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  blockIndex: 4,
  paraIndex: 27,
  text: '段落划线',
  createdAt: 124,
  color: 0xff43a047,
  note: '伏笔',
);
const _selection = ReaderRangeUnderline(
  bookId: 'shuqi:456',
  chapterId: 'chapter',
  start: 8,
  end: 14,
  text: '选区划线',
  createdAt: 125,
  color: 0xff1e88e5,
  note: '关键对话',
);

LibraryBackup _backup({ReaderMarksBackup? marks}) => LibraryBackup.capture(
  shelf: [],
  history: [],
  watched: {},
  readingMarks: marks,
);

ReaderMarksBackup _marks() => ReaderMarksBackup(
  bookmarks: [_bookmark],
  paragraphs: [_paragraph],
  selections: [_selection],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'optional reading marks preserve old versions and source coordinates',
    () {
      expect(LibraryBackup.decode(_backup().encode()).readingMarks, isNull);
      final file = _backup(marks: _marks());
      expect(file.toJson()['version'], 1);
      final restored = LibraryBackup.decode(file.encode()).readingMarks!;
      expect(restored.toJson(), _marks().toJson());
      expect(restored.bookmarks.single.sourceOffset, 7);
      expect(restored.paragraphs.single.paraIndex, 27);
      expect(restored.paragraphs.single.color, 0xff43a047);
      expect(restored.paragraphs.single.note, '伏笔');
      expect(
        (restored.selections.single.start, restored.selections.single.end),
        (8, 14),
      );
      expect(restored.selections.single.color, 0xff1e88e5);
      expect(restored.selections.single.note, '关键对话');
    },
  );

  test('legacy underline maps default to theme color and empty note', () {
    final paragraph = _paragraph.toMap()
      ..remove('color')
      ..remove('note');
    final range = _selection.toMap()
      ..remove('color')
      ..remove('note');
    expect(ReaderUnderline.fromMap(paragraph)!.color, isNull);
    expect(ReaderUnderline.fromMap(paragraph)!.note, isEmpty);
    expect(ReaderRangeUnderline.fromMap(range)!.color, isNull);
    expect(ReaderRangeUnderline.fromMap(range)!.note, isEmpty);
  });

  test('duplicate records or invalid coordinates reject the complete file', () {
    final file = _backup(marks: _marks()).toJson();
    final section = file['readingMarks'] as Map<String, Object>;
    section['bookmarks'] = [_bookmark.toMap(), _bookmark.toMap()];
    expect(
      () => LibraryBackup.decode(utf8.encode(jsonEncode(file))),
      throwsFormatException,
    );
    section['bookmarks'] = [_bookmark.toMap()];
    section['selections'] = [
      {..._selection.toMap(), 'start': -1},
    ];
    expect(
      () => LibraryBackup.decode(utf8.encode(jsonEncode(file))),
      throwsFormatException,
    );
  });

  test(
    'readingMarks preserves local_ marks and localBooks metadata across roundtrip',
    () {
      const localBookmark = ReaderBookmark(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        title: '第一章',
        text: '本地摘录',
        sourceOffset: 2,
        createdAt: 100,
      );
      const localParagraph = ReaderUnderline(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        blockIndex: 1,
        text: '本地段落划线',
        createdAt: 101,
      );
      const localSelection = ReaderRangeUnderline(
        bookId: 'local_1700000000_aaaa',
        chapterId: 'local_1700000000_aaaa:chapter:0',
        start: 0,
        end: 3,
        text: '本地选区',
        createdAt: 102,
      );
      const localInfo = LocalBookMarksInfo(
        sourceBookId: 'local_1700000000_aaaa',
        title: '本地小说',
        format: 'txt',
        chapterCount: 2,
      );

      final backup = _backup(
        marks: ReaderMarksBackup(
          bookmarks: [_bookmark, localBookmark],
          paragraphs: [_paragraph, localParagraph],
          selections: [_selection, localSelection],
          localBooks: {localInfo.sourceBookId: localInfo},
        ),
      );
      final decoded = LibraryBackup.decode(backup.encode());
      final restored = decoded.readingMarks!;
      expect(restored.hasLocalMarks, isTrue);
      expect(restored.bookmarks, hasLength(2));
      expect(restored.paragraphs, hasLength(2));
      expect(restored.selections, hasLength(2));
      expect(restored.localBooks['local_1700000000_aaaa']?.title, '本地小说');
      expect(restored.localBooks['local_1700000000_aaaa']?.chapterCount, 2);
    },
  );

  group('isolated stores', () {
    late Directory directory;
    final bookmarks = ReaderBookmarkStore.instance;
    final underlines = ReaderUnderlineStore.instance;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      directory = await Directory.systemTemp.createTemp(
        'fqapp-reader-marks-backup-',
      );
      Hive.init(directory.path);
      ReaderBookmarkStore.hiveReady = true;
      ReaderUnderlineStore.hiveReady = true;
      PendingLocalMarksStore.hiveReady = true;
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      ReaderBookmarkStore.hiveReady = false;
      ReaderUnderlineStore.hiveReady = false;
      PendingLocalMarksStore.hiveReady = false;
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test(
      'restore fills missing marks, keeps original notes, and is idempotent',
      () async {
        await bookmarks.add(
          const ReaderBookmark(
            bookId: 'shuqi:456',
            chapterId: 'chapter',
            title: '本机书签',
            text: '本机已有摘录',
            sourceOffset: 7,
            createdAt: 333,
          ),
        );
        final service = LibraryBackupService();
        final backup = LibraryBackup.decode(_backup(marks: _marks()).encode());
        await service.restore(backup);
        expect(service.lastReadingMarksRestore, (bookmarks: 0, underlines: 2));
        expect(await bookmarks.loadBook('shuqi:456'), hasLength(1));
        expect((await bookmarks.loadBook('shuqi:456')).single.text, '本机已有摘录');
        expect(
          (await underlines.loadBook('shuqi:456')).single.key,
          _paragraph.key,
        );
        expect(
          (await underlines.loadBookRanges('shuqi:456')).single.key,
          _selection.key,
        );
        await service.restore(backup);
        expect(service.lastReadingMarksRestore, (bookmarks: 0, underlines: 0));

        final exported = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        expect(exported.readingMarks!.bookmarks.single.text, '本机已有摘录');
        expect(exported.readingMarks!.underlineCount, 2);
        expect((await service.capture(includeAi: false)).readingMarks, isNull);
      },
    );

    test(
      'over-capacity underline restore never evicts existing marks',
      () async {
        final limited = ReaderUnderlineStore(maxEntries: 1);
        await limited.add(_paragraph);
        await expectLater(
          limited.mergeBackup([], [_selection], dryRun: true),
          throwsStateError,
        );
        await expectLater(
          limited.mergeBackup([], [_selection]),
          throwsStateError,
        );
        expect(
          (await limited.loadBook('shuqi:456')).single.key,
          _paragraph.key,
        );
        expect(await limited.loadBookRanges('shuqi:456'), isEmpty);
      },
    );

    test(
      'capture degrades gracefully when bookmark store is unavailable',
      () async {
        await underlines.add(_paragraph);
        ReaderBookmarkStore.hiveReady = false;
        final service = LibraryBackupService();
        final backup = await service.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        expect(service.lastReadingMarksExportNote, contains('书签'));
        expect(backup.readingMarks, isNotNull);
        expect(backup.readingMarks!.bookmarks, isEmpty);
        expect(backup.readingMarks!.paragraphs.single.key, _paragraph.key);
      },
    );

    test(
      'local book marks export with metadata, stage on another device, and rebind bookId + chapterId',
      () async {
        final deviceADir = await Directory.systemTemp.createTemp('fqapp-devA-');
        final deviceBDir = await Directory.systemTemp.createTemp('fqapp-devB-');
        addTearDown(() async {
          await deviceADir.delete(recursive: true);
          await deviceBDir.delete(recursive: true);
        });

        const txt = '第一章 启程\n这是第一章正文内容。\n\n第二章 相遇\n这是第二章正文内容。';
        final txtBytes = utf8.encode(txt);
        final storeA = ImportedBookStore(
          rootDirectoryProvider: () async => deviceADir,
        );
        final bookA = await storeA.importBytes(
          fileName: '奇幻小说.txt',
          bytes: txtBytes,
          decodedText: txt,
          sourceByteLength: txtBytes.length,
        );
        final ch1A = bookA.chapters[1].itemId;
        await bookmarks.add(
          ReaderBookmark(
            bookId: bookA.id,
            chapterId: ch1A,
            title: bookA.chapters[1].title,
            text: '第二章正文',
            sourceOffset: 3,
            createdAt: 500,
          ),
        );
        await underlines.add(
          ReaderUnderline(
            bookId: bookA.id,
            chapterId: ch1A,
            blockIndex: 1,
            text: '这是第二章正文内容。',
            createdAt: 501,
            color: 0xff43a047,
            note: '本地段落备注',
          ),
        );
        await underlines.addRange(
          ReaderRangeUnderline(
            bookId: bookA.id,
            chapterId: ch1A,
            start: 0,
            end: 5,
            text: '这是第二章',
            createdAt: 502,
            color: 0xff1e88e5,
            note: '本地选区备注',
          ),
        );

        final serviceA = LibraryBackupService(importedBookStore: storeA);
        final exported = await serviceA.capture(
          includeAi: false,
          includeReadingMarks: true,
        );
        final encoded = exported.encode();
        expect(exported.readingMarks!.localBooks[bookA.id]?.title, '奇幻小说');
        expect(
          exported.readingMarks!.localBooks[bookA.id]?.chapterCount,
          bookA.chapters.length,
        );

        // Same-device restore: bookA already exists, so marks restore directly.
        await bookmarks.remove(
          ReaderBookmark(
            bookId: bookA.id,
            chapterId: ch1A,
            title: bookA.chapters[1].title,
            text: '第二章正文',
            sourceOffset: 3,
            createdAt: 500,
          ).key,
        );
        final sameDevice = LibraryBackupService(importedBookStore: storeA);
        await sameDevice.restore(LibraryBackup.decode(encoded));
        expect(sameDevice.lastPendingLocalMarksRestore, isNull);
        expect(sameDevice.lastReadingMarksRestore, (
          bookmarks: 1,
          underlines: 0,
        ));
        expect(await bookmarks.loadBook(bookA.id), hasLength(1));

        // New device B: re-import the same file -> gets a brand new random id.
        final storeB = ImportedBookStore(
          rootDirectoryProvider: () async => deviceBDir,
        );
        final bookB = await storeB.importBytes(
          fileName: '奇幻小说.txt',
          bytes: txtBytes,
          decodedText: txt,
          sourceByteLength: txtBytes.length,
        );
        expect(bookB.id, isNot(bookA.id));

        final pendingStore = PendingLocalMarksStore();
        final serviceB = LibraryBackupService(
          importedBookStore: storeB,
          pendingLocalMarksStore: pendingStore,
        );
        await serviceB.restore(LibraryBackup.decode(encoded));
        expect(serviceB.lastPendingLocalMarksRestore, (books: 1, marks: 3));
        final pendingList = await pendingStore.list();
        expect(pendingList, hasLength(1));
        expect(pendingList.single.title, '奇幻小说');
        expect(
          PendingLocalBookMarks.isLikelyMatch(pendingList.single, bookB),
          isTrue,
        );

        // A shorter unrelated book with fewer chapters must fail without losing pending marks.
        final shortTxt = '唯一章节\n只有一章。';
        final shortBook = await storeB.importBytes(
          fileName: '短篇.txt',
          bytes: utf8.encode(shortTxt),
          decodedText: shortTxt,
          sourceByteLength: utf8.encode(shortTxt).length,
        );
        await expectLater(
          pendingStore.rebindToLocalBook(bookA.id, shortBook),
          throwsStateError,
        );
        expect(await pendingStore.list(), hasLength(1));

        // Binding to bookB rewrites both bookId and chapterId prefix.
        final rebound = await pendingStore.rebindToLocalBook(bookA.id, bookB);
        expect(rebound, (bookmarks: 1, underlines: 2, skipped: 0));
        expect(await pendingStore.list(), isEmpty);

        final ch1B = bookB.chapters[1].itemId;
        final bBookmarks = await bookmarks.loadBook(bookB.id);
        expect(bBookmarks.single.chapterId, ch1B);
        final bParagraphs = await underlines.loadBook(bookB.id);
        expect(bParagraphs.single.chapterId, ch1B);
        expect(bParagraphs.single.color, 0xff43a047);
        expect(bParagraphs.single.note, '本地段落备注');
        final bSelections = await underlines.loadBookRanges(bookB.id);
        expect(bSelections.single.chapterId, ch1B);
        expect(bSelections.single.color, 0xff1e88e5);
        expect(bSelections.single.note, '本地选区备注');
      },
    );

    testWidgets(
      'LocalMarksRebindPage highlights recommended book and rebinds on confirm',
      (tester) async {
        final devDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('fqapp-rebind-ui-'),
        ))!;
        addTearDown(() async {
          // Hive box IO must run on the real event loop; the group tearDown
          // runs inside testWidgets' fake-async zone and would hang otherwise.
          // Boxes opened from widget callbacks live in the fake-async zone, so
          // drive both real IO and fake microtasks until Hive finishes closing.
          var closed = false;
          Object? closeError;
          unawaited(
            Hive.close().then(
              (_) => closed = true,
              onError: (Object error) {
                closeError = error;
                closed = true;
              },
            ),
          );
          for (var i = 0; i < 250 && !closed; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(closed, isTrue, reason: 'Hive.close() did not finish');
          if (closeError != null) throw closeError!;
          await tester.runAsync(() => devDir.delete(recursive: true));
        });

        const txt = '第一章 开端\n正文内容。\n\n第二章 续篇\n更多内容。';
        final txtBytes = utf8.encode(txt);
        final imported = ImportedBookStore(
          rootDirectoryProvider: () async => devDir,
        );
        final target = await tester.runAsync(
          () => imported.importBytes(
            fileName: '星海漫游.txt',
            bytes: txtBytes,
            decodedText: txt,
            sourceByteLength: txtBytes.length,
          ),
        );
        expect(target, isNotNull);

        const oldId = 'local_1700000000_dead';
        final pendingStore = PendingLocalMarksStore();
        await tester.runAsync(
          () => pendingStore.putAll([
            PendingLocalBookMarks(
              sourceBookId: oldId,
              title: '星海漫游',
              format: 'txt',
              chapterCount: target!.chapters.length,
              bookmarks: [
                ReaderBookmark(
                  bookId: oldId,
                  chapterId: '$oldId:chapter:1',
                  title: '第二章 续篇',
                  text: '更多内容',
                  sourceOffset: 0,
                  createdAt: 900,
                ),
              ],
              paragraphs: const [],
              selections: const [],
              savedAt: 900,
            ),
          ]),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: LocalMarksRebindPage(
              pendingStore: pendingStore,
              importedBookStore: imported,
              bookmarkStore: bookmarks,
              underlineStore: underlines,
            ),
          ),
        );
        Future<void> pumpUntil(Finder finder) async {
          for (var i = 0; i < 200; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
            if (finder.evaluate().isNotEmpty) return;
          }
          fail('pumpUntil timed out waiting for $finder');
        }

        await pumpUntil(find.byKey(const ValueKey('local-marks-bind-$oldId')));

        expect(find.text('星海漫游'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('local-marks-bind-$oldId')));
        await tester.pumpAndSettle();

        expect(find.text('选择目标本地书'), findsOneWidget);
        expect(find.text('推荐'), findsOneWidget);
        await tester.tap(find.text('星海漫游').last);
        await tester.pumpAndSettle();

        expect(find.text('确认绑定'), findsOneWidget);
        await tester.tap(find.text('确认绑定'));
        await pumpUntil(find.text('没有待绑定的本地书标记'));

        expect(find.text('没有待绑定的本地书标记'), findsOneWidget);
        final loaded = await tester.runAsync(
          () => bookmarks.loadBook(target!.id),
        );
        expect(loaded, hasLength(1));
        expect(loaded!.single.chapterId, target!.chapters[1].itemId);
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });
}
