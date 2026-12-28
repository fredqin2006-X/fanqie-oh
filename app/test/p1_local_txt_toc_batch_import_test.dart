import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/txt_toc_rule.dart';
import 'package:fqapp/pages/txt_toc_rules_page.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_txt_resplitter.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/txt_toc_rule_store.dart';
import 'package:fqapp/services/txt_toc_splitter.dart';
import 'package:fqapp/widgets/reader/txt_toc_resplit_sheet.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ImportedBookStore bookStore;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlatformChannels.invoke = null;
    tempDir = await Directory.systemTemp.createTemp('p1-txt-toc-test-');
    bookStore = ImportedBookStore(rootDirectoryProvider: () async => tempDir);
    Hive.init('${tempDir.path}${Platform.pathSeparator}hive');
    ReaderBookmarkStore.hiveReady = true;
    ReaderUnderlineStore.hiveReady = true;
  });

  tearDown(() async {
    PlatformChannels.invoke = null;
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'TxtTocRuleStore persists built-ins, custom rules and Legado txtTocRule JSON round-trip',
    () async {
      final store = TxtTocRuleStore();
      await store.load();
      expect(store.rules.length, TxtTocRule.builtInRules.length);

      final legadoJson = jsonEncode([
        {
          'id': 9001,
          'name': '等号标题',
          'rule': r'^\h*===.+===\h*$',
          'example': '=== 第一节 ===',
          'serialNumber': 1,
          'enable': true,
        },
        {'id': 9002, 'name': '坏正则跳过', 'rule': '[unclosed', 'enable': true},
      ]);
      final res = await store.importLegadoJson(legadoJson);
      expect(res.imported, 1);
      expect(res.skipped, 1);
      expect(store.ruleById('9001')?.name, '等号标题');

      final exported = jsonDecode(store.exportLegadoJson()) as List;
      expect(exported.length, store.rules.length);
      expect((exported.first as Map)['id'], isA<int>());
    },
  );

  test(
    'TxtTocSplitter handles custom patterns, Java flags, preface preservation, and volume detection',
    () async {
      const sample = '''
这是一段开篇序言。

=== Part One ===
第一段正文内容。

=== Part Two ===
第二段正文内容。
''';
      final custom = await TxtTocSplitter.splitInIsolate(
        sample,
        customPattern: r'(?i)^\h*===\s*part\s+.+===\h*$',
      );
      expect(custom.chapters.map((c) => c.title).toList(), [
        '前言',
        '=== Part One ===',
        '=== Part Two ===',
      ]);

      const volumeSample = '''
第一卷 少年游

第一章 出山
少年背剑下山。

第二章 遇险
林中忽起大雾。
''';
      final volRule = TxtTocRule.builtInRules.firstWhere(
        (r) => r.id == 'builtin_volume_chapter',
      );
      final volSplit = await TxtTocSplitter.splitInIsolate(
        volumeSample,
        explicitRule: volRule,
      );
      expect(volSplit.chapters.length, 2);
      expect(volSplit.chapters[0].volumeName, '第一卷 少年游');
      expect(volSplit.chapters[1].volumeName, '第一卷 少年游');
    },
  );

  test(
    'LocalTxtResplitter resplits both new and legacy (no source.txt) TXT books and migrates progress & marks',
    () async {
      const rawTxt = '''
=== 第一节 ===
这是第一节的独特锚点句子，用于验证书签与进度迁移。

=== 第二节 ===
这是第二节的测试内容。
''';
      // Initial import with default rules -> lands as single chapter '正文'
      final book = await bookStore.importBytes(
        fileName: '自定义分章测试.txt',
        bytes: Uint8List.fromList(utf8.encode(rawTxt)),
      );
      expect(book.chapters.length, 1);

      // Simulate a legacy TXT book by deleting source.txt before resplit!
      final srcFile = File(
        '${book.directory}${Platform.pathSeparator}source.txt',
      );
      expect(await srcFile.exists(), isTrue);
      await srcFile.delete();

      final readerStore = MemoryReaderStore();
      final anchorPhrase = '独特锚点句子';
      final anchorOffset = rawTxt.indexOf(anchorPhrase);
      await readerStore.addHistory({
        'id': book.id,
        'kind': 'book',
        'chapterId': book.chapters.first.itemId,
        'episode': 0,
        'textOffset': anchorOffset,
        'positionVersion': 2,
      });

      final bookmarkStore = ReaderBookmarkStore();
      await bookmarkStore.add(
        ReaderBookmark(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          title: book.chapters.first.title,
          text: anchorPhrase,
          sourceOffset: anchorOffset,
          createdAt: 1000,
        ),
      );

      final underlineStore = ReaderUnderlineStore();
      await underlineStore.addRange(
        ReaderRangeUnderline(
          bookId: book.id,
          chapterId: book.chapters.first.itemId,
          start: anchorOffset,
          end: anchorOffset + anchorPhrase.length,
          text: anchorPhrase,
          createdAt: 1000,
        ),
      );

      final res = await LocalTxtResplitter.resplit(
        bookId: book.id,
        customPattern: r'^===.+===$',
        bookStore: bookStore,
        readerStore: readerStore,
        bookmarkStore: bookmarkStore,
        underlineStore: underlineStore,
      );

      expect(res.book.id, book.id);
      expect(res.book.chapters.length, 2);
      expect(res.book.chapters[0].title, '=== 第一节 ===');
      expect(res.book.chapters[1].title, '=== 第二节 ===');
      expect(res.newChapterIndex, 0);
      expect(res.migratedBookmarks, 1);
      expect(res.migratedUnderlines, 1);
      expect(await srcFile.exists(), isTrue);

      final migratedMarks = await bookmarkStore.loadBook(book.id);
      expect(migratedMarks.single.chapterId, res.book.chapters[0].itemId);
      final migratedRanges = await underlineStore.loadRanges(
        book.id,
        res.book.chapters[0].itemId,
      );
      expect(migratedRanges.single.text, anchorPhrase);
    },
  );

  test(
    'ImportedBookStore.importBatch streams sequentially, deduplicates by SHA-256, isolates failures and releases tokens',
    () async {
      var released = false;
      final payloads = <String, Map<String, Object>>{
        't1': {
          'name': '甲书.txt',
          'byteLength': 60,
          'text': '第一章 开头\n甲书内容。\n\n第二章 续篇\n甲书第二章。',
        },
        't2': {
          'name': '甲书副本.txt',
          'byteLength': 60,
          'text': '第一章 开头\n甲书内容。\n\n第二章 续篇\n甲书第二章。',
        },
        't3': {'name': '空书.txt', 'byteLength': 1, 'text': '   '},
        't4': {
          'name': '乙书.txt',
          'byteLength': 60,
          'text': 'Chapter 1\nHello world.\n\nChapter 2\nSecond part.',
        },
      };
      PlatformChannels.invoke = (channel, method, arguments) async {
        if (channel != 'fqapp/local_books') return null;
        if (method == 'readPickedBook') {
          final token = (arguments as Map)['token'] as String;
          return payloads[token];
        }
        if (method == 'releasePickedBooks') {
          released = true;
          return null;
        }
        return null;
      };

      final progressSteps = <int>[];
      final res = await bookStore.importBatch(const [
        PickedBookDescriptor(
          token: 't1',
          name: '甲书.txt',
          relativePath: '甲书.txt',
        ),
        PickedBookDescriptor(
          token: 't2',
          name: '甲书副本.txt',
          relativePath: '子目录/甲书副本.txt',
        ),
        PickedBookDescriptor(
          token: 't3',
          name: '空书.txt',
          relativePath: '空书.txt',
        ),
        PickedBookDescriptor(
          token: 't4',
          name: '乙书.txt',
          relativePath: '乙书.txt',
        ),
      ], onProgress: (p) => progressSteps.add(p.currentIndex));

      expect(released, isTrue);
      expect(progressSteps, [1, 2, 3, 4]);
      expect(res.imported.map((b) => b.title).toList(), ['甲书', '乙书']);
      // t4 used English Chapter rule automatically via auto-split!
      expect(res.imported[1].chapters.length, 2);
      expect(res.skippedDuplicates, ['子目录/甲书副本.txt']);
      expect(res.failures.length, 1);
      expect(res.failures.single.name, '空书.txt');
    },
  );

  testWidgets(
    'TxtTocRulesPage & showTxtTocResplitSheet render and preview live',
    (tester) async {
      final ruleStore = TxtTocRuleStore();
      await ruleStore.load();
      await tester.pumpWidget(
        MaterialApp(home: TxtTocRulesPage(store: ruleStore)),
      );
      await tester.pumpAndSettle();
      expect(find.text('综合章节（默认兼容）'), findsOneWidget);
      expect(find.text('Markdown 标题（# / ## 标题）'), findsOneWidget);

      // Import one book and open resplit sheet to verify live preview.
      final book = (await tester.runAsync(
        () => bookStore.importBytes(
          fileName: '预览书.txt',
          bytes: Uint8List.fromList(
            utf8.encode('# 第一节\n内容一\n\n# 第二节\n内容二\n\n# 第三节\n内容三'),
          ),
        ),
      ))!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTxtTocResplitSheet(
                  context: context,
                  bookId: book.id,
                  preset: ReaderThemePreset.light,
                  bookStore: bookStore,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (find
            .byKey(const ValueKey('txt-resplit-preview-summary'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
      expect(
        find.byKey(const ValueKey('txt-resplit-preview-summary')),
        findsOneWidget,
      );
      expect(find.textContaining('共 3 章'), findsOneWidget);
    },
  );

  test(
    'updateMetadata preserves TXT TOC rule metadata, source file, and SHA256 hash',
    () async {
      const source = '第一章 初见\n第一段内容。\n\n第二章 重逢\n第二段内容。';
      final imported = await bookStore.importBytes(
        fileName: '共存校验.txt',
        bytes: Uint8List.fromList(utf8.encode(source)),
      );
      expect(imported.sourceFile, isNotNull);
      expect(imported.sourceSha256, isNotNull);
      expect(imported.tocRuleId, isNotNull);

      final updated = await bookStore.updateMetadata(
        imported.id,
        title: '改名后的共存校验',
        author: '新作者',
      );
      expect(updated, isNotNull);
      expect(updated!.title, '改名后的共存校验');
      expect(updated.author, '新作者');
      expect(updated.sourceFile, imported.sourceFile);
      expect(updated.tocRuleId, imported.tocRuleId);
      expect(updated.tocRuleName, imported.tocRuleName);
      expect(updated.tocRulePattern, imported.tocRulePattern);
      expect(updated.sourceSha256, imported.sourceSha256);
      expect(updated.sourceByteLength, imported.sourceByteLength);

      final reloaded = await bookStore.book(imported.id);
      expect(reloaded?.sourceFile, imported.sourceFile);
      expect(reloaded?.sourceSha256, imported.sourceSha256);
      expect(await bookStore.readTxtSource(imported.id), contains('第一段内容'));
    },
  );
}
