import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/book_export_service.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/export_directory_preferences.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/txt_text_pipeline.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xml/xml.dart';

class _RecordingTxtSink implements TxtSink, ByteTxtSink {
  String? fileName;
  String? text;
  Uint8List? bytes;

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    this.fileName = fileName;
    this.text = text;
    return ExportTarget(
      path: '/storage/emulated/0/Download/$fileName',
      uri: 'content://downloads/$fileName',
      isPublic: true,
    );
  }

  @override
  Future<ExportTarget> saveBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    this.fileName = fileName;
    this.bytes = bytes;
    return ExportTarget(
      path: '/storage/emulated/0/Download/$fileName',
      uri: 'content://downloads/$fileName',
      isPublic: true,
    );
  }
}

class _RecordingEpubSink implements EpubSink {
  String? fileName;
  Uint8List? bytes;

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    this.fileName = fileName;
    this.bytes = bytes;
    return ExportTarget(
      path: '/storage/emulated/0/Download/$fileName',
      uri: 'content://downloads/$fileName',
      isPublic: true,
    );
  }
}

const _samplePng = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xDE,
  0x00,
  0x00,
  0x00,
  0x0C,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xD7,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0x00,
  0x00,
  0x03,
  0x01,
  0x01,
  0x00,
  0x18,
  0xDD,
  0x8D,
  0xB0,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const downloadsChannel = MethodChannel('fqapp/downloads');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ExportDirectoryPreferences.instance.resetForTest();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(downloadsChannel, null);
    ExportDirectoryPreferences.instance.resetForTest();
  });

  group('ExportDirectoryPreferences', () {
    test('persists custom directory across reload and resets cleanly', () async {
      final releasedUris = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(downloadsChannel, (call) async {
            switch (call.method) {
              case 'pickExportDirectory':
                return {
                  'uri': 'content://com.android.externalstorage/tree/Books',
                  'displayPath': '/storage/emulated/0/Documents/Books',
                };
              case 'releaseExportDirectory':
                final args = call.arguments as Map;
                releasedUris.add(args['uri'] as String);
                return true;
              case 'getDefaultExportDirectory':
                return '/storage/emulated/0/Download';
              default:
                return null;
            }
          });

      await ExportDirectoryPreferences.instance.load();
      expect(ExportDirectoryPreferences.instance.value.isCustom, isFalse);
      expect(
        await ExportDirectoryPreferences.defaultDirectoryDisplay(),
        '/storage/emulated/0/Download',
      );

      final picked = await ExportDirectoryPreferences.instance
          .pickAndSaveCustomDirectory();
      expect(picked, isNotNull);
      expect(ExportDirectoryPreferences.instance.value.isCustom, isTrue);
      expect(
        ExportDirectoryPreferences.instance.value.uri,
        'content://com.android.externalstorage/tree/Books',
      );
      expect(
        ExportDirectoryPreferences.instance.value.displayPath,
        '/storage/emulated/0/Documents/Books',
      );

      // Simulate restart by resetting in-memory cache and reloading SharedPreferences.
      ExportDirectoryPreferences.instance.resetForTest();
      await ExportDirectoryPreferences.instance.reload();
      expect(ExportDirectoryPreferences.instance.value.isCustom, isTrue);
      expect(
        ExportDirectoryPreferences.instance.value.uri,
        'content://com.android.externalstorage/tree/Books',
      );
      expect(
        ExportDirectoryPreferences.instance.value.displayPath,
        '/storage/emulated/0/Documents/Books',
      );

      await ExportDirectoryPreferences.instance.resetToDefault();
      expect(ExportDirectoryPreferences.instance.value.isCustom, isFalse);
      expect(releasedUris, [
        'content://com.android.externalstorage/tree/Books',
      ]);
    });

    test('cancelling directory picker preserves previous choice', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(downloadsChannel, (call) async {
            if (call.method == 'pickExportDirectory') return null;
            return null;
          });

      await ExportDirectoryPreferences.instance.setCustomDirectory(
        uri: '/custom/books',
        displayPath: '/custom/books',
      );
      final picked = await ExportDirectoryPreferences.instance
          .pickAndSaveCustomDirectory();
      expect(picked, isNull);
      expect(ExportDirectoryPreferences.instance.value.uri, '/custom/books');
    });
  });

  group('BookExportRange', () {
    final chapters = [
      for (var i = 1; i <= 5; i++)
        Chapter(itemId: 'c$i', title: '第$i章 章节$i', volumeName: ''),
    ];
    final cached = {'c2', 'c4'};

    test('all mode selects all chapters with 1-based numbers', () {
      const range = BookExportRange.all();
      expect(
        range.validate(chapters.length, cachedCount: cached.length),
        isNull,
      );
      final selection = range.selectChapters(chapters, cached);
      expect(selection.chapters.map((c) => c.itemId), [
        'c1',
        'c2',
        'c3',
        'c4',
        'c5',
      ]);
      expect(selection.chapterNumbers, [1, 2, 3, 4, 5]);
      expect(
        range.fileNameFor(
          '大奉打更人',
          BookExportFormat.txt,
          totalChapters: 5,
          selectedCount: 5,
        ),
        '大奉打更人.txt',
      );
      expect(
        range.fileNameFor(
          '大奉打更人',
          BookExportFormat.epub,
          totalChapters: 5,
          selectedCount: 5,
        ),
        '大奉打更人.epub',
      );
    });

    test('cached mode selects only cached chapters preserving numbers', () {
      const range = BookExportRange.cached();
      expect(
        range.validate(chapters.length, cachedCount: cached.length),
        isNull,
      );
      final selection = range.selectChapters(chapters, cached);
      expect(selection.chapters.map((c) => c.itemId), ['c2', 'c4']);
      expect(selection.chapterNumbers, [2, 4]);
      expect(
        range.fileNameFor(
          '大奉打更人',
          BookExportFormat.txt,
          totalChapters: 5,
          selectedCount: 2,
        ),
        '大奉打更人_已缓存.txt',
      );
      expect(range.validate(chapters.length, cachedCount: 0), isNotNull);
    });

    test('custom mode validates bounds and slices with range filename', () {
      expect(
        const BookExportRange.custom(
          start: 0,
          end: 3,
        ).validate(chapters.length, cachedCount: cached.length),
        isNotNull,
      );
      expect(
        const BookExportRange.custom(
          start: 4,
          end: 2,
        ).validate(chapters.length, cachedCount: cached.length),
        isNotNull,
      );
      expect(
        const BookExportRange.custom(
          start: 1,
          end: 6,
        ).validate(chapters.length, cachedCount: cached.length),
        isNotNull,
      );

      const range = BookExportRange.custom(start: 2, end: 4);
      expect(
        range.validate(chapters.length, cachedCount: cached.length),
        isNull,
      );
      final selection = range.selectChapters(chapters, cached);
      expect(selection.chapters.map((c) => c.itemId), ['c2', 'c3', 'c4']);
      expect(selection.chapterNumbers, [2, 3, 4]);
      expect(
        range.fileNameFor(
          '大奉打更人',
          BookExportFormat.epub,
          totalChapters: 5,
          selectedCount: 3,
        ),
        '大奉打更人_第2-4章.epub',
      );
      expect(
        const BookExportRange.custom(start: 3, end: 3).fileNameFor(
          '大奉打更人',
          BookExportFormat.txt,
          totalChapters: 5,
          selectedCount: 1,
        ),
        '大奉打更人_第3章.txt',
      );
    });
  });

  group('BookExportRunner TXT & EPUB', () {
    final chapters = [
      Chapter(itemId: 'c1', title: '第一章 风起', volumeName: ''),
      Chapter(itemId: 'c2', title: '第二章 失落', volumeName: ''),
      Chapter(itemId: 'c3', title: '第三章 归途', volumeName: ''),
    ];

    test(
      'TXT export fetches uncached chapters and reports failed chapters',
      () async {
        final sink = _RecordingTxtSink();
        final catalog = BookExportCatalog(
          readerId: 'book-1',
          title: '沧海记',
          author: '测试作者',
          cover: '',
          chapters: chapters,
          cachedChapterIds: const {'c1'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (chapter, _) async {
            if (chapter.itemId == 'c2') {
              throw StateError('网络超时');
            }
            return '${chapter.title} 的完整正文内容。\n第二段正文。';
          },
        );

        final progressEvents = <BookExportProgress>[];
        final runner = BookExportRunner(txtSinkFactory: (_) => sink);
        runner.addListener(() => progressEvents.add(runner.value));
        addTearDown(runner.dispose);

        final result = await runner.run(
          catalog: catalog,
          format: BookExportFormat.txt,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
          txtOptions: const TxtExportOptions(encoding: TxtEncoding.utf8),
        );

        expect(result.succeeded, isTrue);
        expect(result.exportedCount, 2);
        expect(result.totalSelected, 3);
        expect(result.failedChapters, hasLength(1));
        expect(result.failedChapters.single.chapterNumber, 2);
        expect(result.failedChapters.single.title, '第二章 失落');
        expect(result.failedChapters.single.reason, contains('网络超时'));
        expect(result.target?.path, '/storage/emulated/0/Download/沧海记.txt');
        expect(result.target?.uri, 'content://downloads/沧海记.txt');

        final decoded = utf8.decode(sink.bytes!);
        expect(decoded, contains('# 第一章 风起'));
        expect(decoded, contains('第一章 风起 的完整正文内容。'));
        expect(decoded, contains('# 第三章 归途'));
        expect(decoded, contains('第三章 归途 的完整正文内容。'));
        expect(decoded, isNot(contains('第二章 失落 的完整正文内容')));
        expect(progressEvents.any((p) => p.completed > 0), isTrue);
      },
    );

    test(
      'EPUB export embeds cover, TOC, chapters, reports failures, and round-trips',
      () async {
        final sink = _RecordingEpubSink();
        final catalog = BookExportCatalog(
          readerId: 'book-2',
          title: '星海漫游',
          author: '林澈',
          cover: 'https://example.com/cover.png',
          chapters: chapters,
          cachedChapterIds: const {'c1', 'c2', 'c3'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (chapter, _) async {
            if (chapter.itemId == 'c3') {
              return '   '; // empty chapter should be reported as failed
            }
            return '<p>正文：${chapter.title}</p><p>第二段内容。</p>';
          },
        );

        final runner = BookExportRunner(
          epubSinkFactory: (_) => sink,
          coverLoader: (_) async => BookExportCover(
            bytes: Uint8List.fromList(_samplePng),
            extension: 'png',
          ),
        );
        addTearDown(runner.dispose);

        final result = await runner.run(
          catalog: catalog,
          format: BookExportFormat.epub,
          range: const BookExportRange.custom(start: 1, end: 3),
          directory: ExportDirectorySelection.defaultDirectory,
        );

        expect(result.succeeded, isTrue);
        expect(result.exportedCount, 2);
        expect(result.failedChapters, hasLength(1));
        expect(result.failedChapters.single.chapterNumber, 3);
        expect(result.failedChapters.single.title, '第三章 归途');
        expect(result.fileName, '星海漫游.epub');
        expect(result.exportedBytes, isNotNull);

        // Verify EPUB archive structure (EPUB 3 + EPUB 2 cover metadata, TOC, chapters).
        final archive = ZipDecoder().decodeBytes(sink.bytes!, verify: true);
        expect(archive.first.name, 'mimetype');
        expect(archive.first.compression, CompressionType.none);
        expect(utf8.decode(archive.first.content), 'application/epub+zip');

        final opf = utf8.decode(archive.findFile('EPUB/content.opf')!.content);
        final opfDoc = XmlDocument.parse(opf);
        expect(opf, contains('properties="cover-image"'));
        expect(opf, contains('<meta name="cover" content="cover-image"/>'));
        expect(opf, contains('<dc:creator>林澈</dc:creator>'));
        expect(opfDoc.findAllElements('itemref').length, 2);

        final nav = utf8.decode(archive.findFile('EPUB/nav.xhtml')!.content);
        expect(nav, contains('第一章 风起'));
        expect(nav, contains('第二章 失落'));
        final ncx = utf8.decode(archive.findFile('EPUB/toc.ncx')!.content);
        expect(ncx, contains('第一章 风起'));
        expect(archive.findFile('EPUB/images/cover.png'), isNotNull);

        // Verify common reader parser can open the exported EPUB cleanly.
        final parsed = parseImportedBookBytes(
          fileName: result.fileName!,
          bytes: sink.bytes!,
        );
        expect(parsed.format, 'epub');
        expect(parsed.title, '星海漫游');
        expect(parsed.author, '林澈');
        expect(parsed.chapters.map((c) => c.title), ['第一章 风起', '第二章 失落']);
        expect(parsed.cover?.bytes, isNotEmpty);
      },
    );

    test(
      'DesktopPlatform saves directly into custom directory when requested',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'book-export-dir-',
        );
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final first = await DesktopPlatform.instance
            .invoke('fqapp/downloads', 'saveText', {
              'fileName': 'novel.txt',
              'text': '第一章\n正文',
              'directoryUri': tempDir.path,
              'saveToDirectory': true,
            });
        expect(first, isA<Map>());
        final firstPath = (first as Map)['path'] as String;
        expect(File(firstPath).existsSync(), isTrue);
        expect(File(firstPath).readAsStringSync(), '第一章\n正文');

        // Second save with same name creates a unique file instead of clobbering.
        final second = await DesktopPlatform.instance
            .invoke('fqapp/downloads', 'saveText', {
              'fileName': 'novel.txt',
              'text': '第二版',
              'directoryUri': tempDir.path,
              'saveToDirectory': true,
            });
        final secondPath = (second as Map)['path'] as String;
        expect(secondPath, isNot(firstPath));
        expect(File(secondPath).readAsStringSync(), '第二版');

        // Colliding directory name must not cause write failure.
        await Directory(
          '${tempDir.path}${Platform.pathSeparator}dirbook.txt',
        ).create();
        final third = await DesktopPlatform.instance
            .invoke('fqapp/downloads', 'saveText', {
              'fileName': 'dirbook.txt',
              'text': '避让同名文件夹',
              'directoryUri': tempDir.path,
              'saveToDirectory': true,
            });
        final thirdPath = (third as Map)['path'] as String;
        expect(File(thirdPath).existsSync(), isTrue);
        expect(File(thirdPath).readAsStringSync(), '避让同名文件夹');

        // Reserved DOS names (e.g. NUL.txt) are sanitized with an underscore prefix.
        final reserved = await DesktopPlatform.instance
            .invoke('fqapp/downloads', 'saveText', {
              'fileName': 'NUL.txt',
              'text': '保留设备名测试',
              'directoryUri': tempDir.path,
              'saveToDirectory': true,
            });
        final reservedPath = (reserved as Map)['path'] as String;
        expect(reservedPath, contains('_NUL'));
        expect(File(reservedPath).existsSync(), isTrue);

        // Passing a file path as directoryUri raises directory_unavailable.
        await expectLater(
          DesktopPlatform.instance.invoke('fqapp/downloads', 'saveText', {
            'fileName': 'fail.txt',
            'text': 'bad dir',
            'directoryUri': firstPath,
            'saveToDirectory': true,
          }),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'directory_unavailable',
            ),
          ),
        );
      },
    );

    test(
      'BookExportRunner.cancel aborts hung TXT fetch and EPUB cover prep immediately without writing',
      () async {
        final txtSink = _RecordingTxtSink();
        final hungChapter = Completer<String>();
        final txtCatalog = BookExportCatalog(
          readerId: 'cancel-txt',
          title: '取消测试',
          author: '作者',
          cover: '',
          chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
          cachedChapterIds: const {},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) => hungChapter.future,
        );
        final txtRunner = BookExportRunner(txtSinkFactory: (_) => txtSink);
        addTearDown(txtRunner.dispose);

        final txtRun = txtRunner.run(
          catalog: txtCatalog,
          format: BookExportFormat.txt,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
        );
        await Future<void>.delayed(Duration.zero);
        txtRunner.cancel();
        final txtResult = await txtRun.timeout(const Duration(seconds: 2));
        expect(txtResult.succeeded, isFalse);
        expect(txtResult.cancelled, isTrue);
        expect(txtSink.bytes, isNull);
        expect(txtSink.text, isNull);

        // Also test cancellation during hung EPUB cover preparation.
        final epubSink = _RecordingEpubSink();
        final hungCover = Completer<BookExportCover?>();
        final epubCatalog = BookExportCatalog(
          readerId: 'cancel-epub',
          title: '取消封面测试',
          author: '作者',
          cover: 'https://example.invalid/cover.jpg',
          chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
          cachedChapterIds: const {'1'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) async => '正文',
        );
        final epubRunner = BookExportRunner(
          epubSinkFactory: (_) => epubSink,
          coverLoader: (_) => hungCover.future,
        );
        addTearDown(epubRunner.dispose);

        final epubRun = epubRunner.run(
          catalog: epubCatalog,
          format: BookExportFormat.epub,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
        );
        await Future<void>.delayed(Duration.zero);
        epubRunner.cancel();
        final epubResult = await epubRun.timeout(const Duration(seconds: 2));
        expect(epubResult.succeeded, isFalse);
        expect(epubResult.cancelled, isTrue);
        expect(epubSink.bytes, isNull);
      },
    );

    test(
      'BookExportRunner aborts without writing when all chapters fail for both TXT and EPUB',
      () async {
        final catalog = BookExportCatalog(
          readerId: 'all-fail',
          title: '全失败测试',
          author: '作者',
          cover: '',
          chapters: [
            Chapter(itemId: '1', title: '第一章', volumeName: ''),
            Chapter(itemId: '2', title: '第二章', volumeName: ''),
          ],
          cachedChapterIds: const {},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) async => throw StateError('网络断开'),
        );

        final txtSink = _RecordingTxtSink();
        final txtRunner = BookExportRunner(txtSinkFactory: (_) => txtSink);
        addTearDown(txtRunner.dispose);
        final txtResult = await txtRunner.run(
          catalog: catalog,
          format: BookExportFormat.txt,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
        );
        expect(txtResult.succeeded, isFalse);
        expect(txtResult.target, isNull);
        expect(txtResult.failedChapters.length, 2);
        expect(txtSink.bytes, isNull);
        expect(txtSink.text, isNull);

        final epubSink = _RecordingEpubSink();
        final epubRunner = BookExportRunner(epubSinkFactory: (_) => epubSink);
        addTearDown(epubRunner.dispose);
        final epubResult = await epubRunner.run(
          catalog: catalog,
          format: BookExportFormat.epub,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
        );
        expect(epubResult.succeeded, isFalse);
        expect(epubResult.target, isNull);
        expect(epubResult.failedChapters.length, 2);
        expect(epubSink.bytes, isNull);
      },
    );

    test(
      'TXT reading mode strips image blocks so GBK encoding succeeds and keeps txtEncoding on result',
      () async {
        final sink = _RecordingTxtSink();
        final catalog = BookExportCatalog(
          readerId: 'gbk-reading',
          title: '图文编码',
          author: '作者',
          cover: '',
          chapters: [Chapter(itemId: '1', title: '第一章', volumeName: '')],
          cachedChapterIds: const {'1'},
          isLocal: false,
          offlineFallback: false,
          chapterLoader: (_, _) async => '原始正文',
        );
        final runner = BookExportRunner(
          txtSinkFactory: (_) => sink,
          readingBodyTransformer: (_, _) async => ChapterContent(
            blocks: const [
              ChapterParagraph('替换后的正文'),
              ChapterImage(url: 'https://example.invalid/a.png', alt: '插图'),
            ],
          ),
        );
        addTearDown(runner.dispose);

        final result = await runner.run(
          catalog: catalog,
          format: BookExportFormat.txt,
          range: const BookExportRange.all(),
          directory: ExportDirectorySelection.defaultDirectory,
          txtOptions: const TxtExportOptions(
            encoding: TxtEncoding.gbk,
            body: TxtExportBody.reading,
          ),
        );
        expect(result.succeeded, isTrue);
        expect(result.txtEncoding, TxtEncoding.gbk);
        expect(sink.bytes, isNotNull);
        final decoded = decodeTxtBytes(sink.bytes!, encoding: TxtEncoding.gbk);
        expect(decoded, contains('替换后的正文'));
        expect(decoded, isNot(contains('\uFFFC')));
      },
    );

    test(
      'EPUB export normalizes empty chapter titles, writes NCX head meta, and survives throwing imageLoader',
      () async {
        final bytes = await buildEpubArchive(
          title: '边界测试书',
          author: '测试者',
          chapters: [
            EpubExportChapter(
              id: 'c1',
              title: '   ',
              body: ChapterContent(
                blocks: const [
                  ChapterParagraph('正文第一段'),
                  ChapterImage(
                    url: 'https://example.invalid/broken.png',
                    alt: '插图替代文字',
                  ),
                ],
              ).toCacheText(),
            ),
          ],
          imageLoader: (_, _) async => throw StateError('图片下载失败'),
        );

        final archive = ZipDecoder().decodeBytes(bytes, verify: true);
        final nav = utf8.decode(archive.findFile('EPUB/nav.xhtml')!.content);
        expect(nav, contains('第1章'));
        final ncx = utf8.decode(archive.findFile('EPUB/toc.ncx')!.content);
        expect(ncx, contains('dtb:depth'));
        expect(ncx, contains('dtb:totalPageCount'));
        expect(ncx, contains('dtb:maxPageNumber'));
        expect(ncx, contains('第1章'));
        final ch1 = utf8.decode(
          archive.findFile('EPUB/text/chapter_00001.xhtml')!.content,
        );
        expect(ch1, contains('插图替代文字'));
      },
    );
  });
}
