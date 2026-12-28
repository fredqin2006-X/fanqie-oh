import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:xml/xml.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/widgets/shelf/shelf_book_edit_sheet.dart';

void main() {
  group('buildEpubArchive', () {
    test(
      'writes a valid round-trip EPUB with safe metadata and local images',
      () async {
        final png = _tinyPng();
        final zip = await buildEpubArchive(
          title: '作品 <名> & "引号"\u0001',
          author: '作者 & <笔名>',
          chapters: [
            EpubExportChapter(
              id: 'chapter:1',
              title: '第一章 <起点> & 前进',
              body: ChapterContent(
                blocks: [
                  const ChapterParagraph('正文 <tag> & "text"'),
                  const ChapterImage(
                    url: 'epub-resource:/OPS/images/cover.png',
                    alt: '本地插图 "封面" & 文字',
                  ),
                  const ChapterCodeBlock('  const x = "<";\n'),
                  ChapterTableBlock(
                    [
                      ['列 <一>', '列 & 二'],
                      ['值 1', '值 2'],
                    ],
                    headerRows: {0},
                  ),
                ],
              ).toCacheText(),
            ),
            EpubExportChapter(
              id: 'chapter:2',
              title: '第二章',
              body: ChapterContent.fromPlainText('第二章\n后续正文').toCacheText(),
            ),
          ],
          sourceResources: {'OPS/images/cover.png': png},
          coverBytes: png,
          coverExtension: 'png',
        );

        final archive = _verifyZip(zip, chapters: 2);
        expect(archive.findFile('EPUB/images/image_00001.png'), isNotNull);
        expect(archive.findFile('EPUB/images/cover.png'), isNotNull);
        final opf = utf8.decode(archive.findFile('EPUB/content.opf')!.content);
        expect(opf, contains('application/x-dtbncx+xml'));
        expect(opf, contains('properties="nav"'));
        expect(opf, contains('properties="cover-image"'));
        expect(opf, contains('作品 &lt;名&gt; &amp; "引号"'));
        expect(opf, contains('作者 &amp; &lt;笔名&gt;'));

        final imported = parseImportedBookBytes(
          fileName: 'roundtrip.epub',
          bytes: zip,
        );
        expect(imported.format, 'epub');
        expect(imported.chapters.map((chapter) => chapter.title), [
          '第一章 <起点> & 前进',
          '第二章',
        ]);
        final first = ChapterContent.fromCacheText(
          imported.chapters.first.text,
        );
        expect(
          first.blocks
              .whereType<ChapterParagraph>()
              .firstWhere((paragraph) => paragraph.text.contains('正文 <tag>'))
              .text,
          '正文 <tag> & "text"',
        );
        expect(
          first.blocks.whereType<ChapterImage>().single.alt,
          '本地插图 "封面" & 文字',
        );
        expect(
          first.blocks.whereType<ChapterCodeBlock>().single.text,
          contains('const x'),
        );
        expect(first.blocks.whereType<ChapterTableBlock>().single.rows.first, [
          '列 <一>',
          '列 & 二',
        ]);
      },
    );

    test(
      'does not emit unsafe, remote-only or invalid XML resources',
      () async {
        final zip = await buildEpubArchive(
          title: '书',
          author: '',
          chapters: [
            EpubExportChapter(
              id: 'one',
              title: '章',
              body: ChapterContent(
                blocks: const [
                  ChapterImage(
                    url: 'https://example.invalid/image.png',
                    alt: '远程图',
                  ),
                  ChapterImage(
                    url: 'epub-resource:/../../secret.png',
                    alt: '无效路径',
                  ),
                ],
              ).toCacheText(),
            ),
          ],
        );

        final archive = _verifyZip(zip, chapters: 1);
        expect(archive.findFile('EPUB/images/image_00001.png'), isNull);
        final roundTrip = parseImportedBookBytes(
          fileName: 'safe.epub',
          bytes: zip,
        );
        final body = ChapterContent.fromCacheText(
          roundTrip.chapters.single.text,
        );
        expect(body.blocks.whereType<ChapterImage>(), isEmpty);
        expect(body.blocks.whereType<ChapterParagraph>().map((p) => p.text), [
          '章',
          '远程图',
          '无效路径',
        ]);
      },
    );
  });

  group('BookEpubExport', () {
    test(
      'exports an imported TXT from its real chapter files without changing source',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'fqapp-epub-export-',
        );
        final store = ImportedBookStore(
          rootDirectoryProvider: () async => root,
        );
        final sink = _MemoryEpubSink();
        try {
          final imported = await store.importBytes(
            fileName: '本地原书.txt',
            bytes: Uint8List.fromList(
              utf8.encode('第一章\n源正文 & 标点\n\n第二章\n续章正文'),
            ),
          );
          final source = await loadImportedBookEpubSource(store, imported.id);
          expect(source, isNotNull);
          expect(source!.chapters.map((chapter) => chapter.title), [
            '第一章',
            '第二章',
          ]);
          final chapterPaths = [
            for (final file in imported.chapterFiles)
              File('${imported.directory}${Platform.pathSeparator}$file'),
          ];
          final originalChapterBytes = [
            for (final file in chapterPaths) await file.readAsBytes(),
          ];

          final exporter = BookEpubExport(sink: sink);
          await exporter.start(
            bookId: source.book.id,
            title: source.book.title,
            author: source.book.author,
            directoryLoader: (_) async => source.chapters,
            chapterLoader: (chapter) async =>
                source.chapterBodies[chapter.itemId]!,
          );

          expect(exporter.value.target, isNotNull);
          expect(sink.fileNames.single, '本地原书.epub');
          final roundTrip = parseImportedBookBytes(
            fileName: sink.fileNames.single,
            bytes: sink.files.single,
          );
          expect(roundTrip.chapters.map((chapter) => chapter.title), [
            '第一章',
            '第二章',
          ]);
          expect(roundTrip.chapters.first.text, contains('源正文 & 标点'));
          for (var index = 0; index < chapterPaths.length; index++) {
            expect(
              await chapterPaths[index].readAsBytes(),
              originalChapterBytes[index],
            );
          }

          final restored = await store.importBytes(
            fileName: sink.fileNames.single,
            bytes: sink.files.single,
          );
          expect(restored.chapters.map((chapter) => chapter.title), [
            '第一章',
            '第二章',
          ]);
          expect(
            await store.chapterText(restored.id, restored.chapters.last.itemId),
            contains('续章正文'),
          );
          exporter.dispose();
        } finally {
          if (await root.exists()) await root.delete(recursive: true);
        }
      },
    );

    test(
      'uses the retained EPUB spine, source resources, and cached chapter files read-only',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'fqapp-epub-source-',
        );
        final store = ImportedBookStore(
          rootDirectoryProvider: () async => root,
        );
        final sink = _MemoryEpubSink();
        final original = _sourceEpub();
        try {
          final imported = await store.importBytes(
            fileName: '源书.epub',
            bytes: original,
          );
          expect(imported.format, 'epub');
          expect(imported.chapters.map((chapter) => chapter.title), [
            '第一章 & 序',
          ]);
          final source = await loadImportedBookEpubSource(store, imported.id);
          expect(source, isNotNull);
          expect(source!.chapters.map((chapter) => chapter.itemId), [
            imported.chapters.single.itemId,
          ]);
          expect(source.resources['OPS/images/pic.png'], isNotNull);

          final sourceFile = File(
            '${imported.directory}${Platform.pathSeparator}source.epub',
          );
          final chapterFile = File(
            '${imported.directory}${Platform.pathSeparator}${imported.chapterFiles.single}',
          );
          final sourceBefore = await sourceFile.readAsBytes();
          final chapterBefore = await chapterFile.readAsBytes();
          final exporter = BookEpubExport(sink: sink);
          await exporter.start(
            bookId: source.book.id,
            title: source.book.title,
            author: source.book.author,
            directoryLoader: (_) async => source.chapters,
            chapterLoader: (chapter) async =>
                source.chapterBodies[chapter.itemId]!,
            sourceResources: source.resources,
          );

          expect(exporter.value.target, isNotNull);
          expect(await sourceFile.readAsBytes(), sourceBefore);
          expect(await chapterFile.readAsBytes(), chapterBefore);
          final archive = _verifyZip(sink.files.single, chapters: 1);
          expect(archive.findFile('EPUB/images/image_00001.png'), isNotNull);
          final roundTrip = parseImportedBookBytes(
            fileName: sink.fileNames.single,
            bytes: sink.files.single,
          );
          expect(roundTrip.chapters.single.title, '第一章 & 序');
          final blocks = ChapterContent.fromCacheText(
            roundTrip.chapters.single.text,
          ).blocks;
          expect(
            blocks.whereType<ChapterParagraph>().map(
              (paragraph) => paragraph.text,
            ),
            contains('源 EPUB 正文'),
          );
          expect(blocks.whereType<ChapterImage>().single.alt, '本地插图');
          exporter.dispose();
        } finally {
          if (await root.exists()) await root.delete(recursive: true);
        }
      },
    );

    test(
      'uses the exact online directory and loader, skips unavailable chapters, and saves the actual ZIP',
      () async {
        final sink = _MemoryEpubSink();
        final requestedBooks = <String>[];
        final requestedChapters = <String>[];
        final first = Chapter(
          itemId: 'source-a:1',
          title: '线上第一章',
          volumeName: '',
        );
        final unavailable = Chapter(
          itemId: 'source-a:2',
          title: '线上缺章',
          volumeName: '',
        );
        final exporter = BookEpubExport(sink: sink);

        await exporter.start(
          bookId: 'source-a:book-7',
          title: '在线作品',
          directoryLoader: (bookId) async {
            requestedBooks.add(bookId);
            return [first, unavailable];
          },
          chapterLoader: (chapter) async {
            requestedChapters.add(chapter.itemId);
            if (chapter.itemId == unavailable.itemId) {
              throw StateError('not available');
            }
            return ChapterContent.fromPlainText('线上第一章\n已缓存正文').toCacheText();
          },
        );

        expect(requestedBooks, ['source-a:book-7']);
        expect(requestedChapters, ['source-a:1', 'source-a:2']);
        expect(exporter.value.failed, 1);
        expect(exporter.value.message, contains('1 章正文不可用，已跳过'));
        final roundTrip = parseImportedBookBytes(
          fileName: sink.fileNames.single,
          bytes: sink.files.single,
        );
        expect(roundTrip.chapters.map((chapter) => chapter.title), ['线上第一章']);
        expect(roundTrip.chapters.single.text, contains('已缓存正文'));
        exporter.dispose();
      },
    );

    test(
      'directory or all chapter failures never call the save sink',
      () async {
        final sink = _MemoryEpubSink();
        final exporter = BookEpubExport(sink: sink);
        await exporter.start(
          bookId: 'online-book',
          title: '无目录',
          directoryLoader: (_) async => throw StateError('offline'),
          chapterLoader: (_) async => 'unreachable',
        );
        expect(exporter.value.target, isNull);
        expect(sink.files, isEmpty);

        await exporter.start(
          bookId: 'online-book',
          title: '无正文',
          directoryLoader: (_) async => [
            Chapter(itemId: '1', title: '第一章', volumeName: ''),
          ],
          chapterLoader: (_) async => throw StateError('missing'),
        );
        expect(exporter.value.target, isNull);
        expect(sink.files, isEmpty);
        expect(exporter.value.message, contains('未写入文件'));
        exporter.dispose();
      },
    );

    test(
      'platform sink passes ZIP bytes unchanged and reports cancellation as failure',
      () async {
        final bytes = Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0x00, 0xff]);
        dynamic submitted;
        PlatformChannels.invoke = (channel, method, arguments) async {
          expect(channel, 'fqapp/downloads');
          expect(method, 'saveBytes');
          submitted = arguments;
          return {'path': '/Downloads/book.epub', 'public': true};
        };
        try {
          final target = await const PlatformEpubSink().saveEpub(
            fileName: 'book.epub',
            bytes: bytes,
          );
          expect(submitted['fileName'], 'book.epub');
          expect(submitted['bytes'], bytes);
          expect(target.path, '/Downloads/book.epub');
          expect(target.isPublic, isTrue);

          PlatformChannels.invoke = (_, _, _) async =>
              throw PlatformException(code: 'cancelled');
          await expectLater(
            const PlatformEpubSink().saveEpub(
              fileName: 'book.epub',
              bytes: bytes,
            ),
            throwsA(
              isA<ExportWriteException>().having(
                (e) => e.cancelled,
                'cancelled',
                isTrue,
              ),
            ),
          );
        } finally {
          PlatformChannels.invoke = null;
        }
      },
    );
  });

  test(
    'EPUB filename strips paths and control characters while retaining extension',
    () {
      expect(epubExportFileName('../book: <one>\u0001'), '_book_ _one_.epub');
      expect(epubExportFileName('  '), 'book.epub');
      expect(epubExportFileName('a' * 100), '${'a' * 80}.epub');
    },
  );

  testWidgets('the shelf exposes EPUB export for local imports only', (
    tester,
  ) async {
    Object? chosen;
    final local = MediaItem(
      id: 'local_123_abcd',
      title: '本地书',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                chosen = await showShelfBookQuickActions(
                  context,
                  item: local,
                  pinned: false,
                );
              },
              child: const Text('actions'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('actions'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf-quick-export-epub')), findsOneWidget);
    await tester.tap(find.byKey(const Key('shelf-quick-export-epub')));
    await tester.pumpAndSettle();
    expect(chosen, ShelfQuickAction.exportEpub);
  });
}

Archive _verifyZip(Uint8List bytes, {required int chapters}) {
  expect(bytes, isNotEmpty);
  final archive = ZipDecoder().decodeBytes(bytes, verify: true);
  expect(archive.first.name, 'mimetype');
  expect(archive.first.compression, CompressionType.none);
  expect(utf8.decode(archive.first.content), 'application/epub+zip');
  expect(bytes.sublist(8, 10), [0, 0]);
  expect(archive.findFile('META-INF/container.xml'), isNotNull);
  expect(archive.findFile('EPUB/content.opf'), isNotNull);
  expect(archive.findFile('EPUB/nav.xhtml'), isNotNull);
  expect(archive.findFile('EPUB/toc.ncx'), isNotNull);
  for (var index = 1; index <= chapters; index++) {
    final path = 'EPUB/text/chapter_${index.toString().padLeft(5, '0')}.xhtml';
    final file = archive.findFile(path);
    expect(file, isNotNull);
    XmlDocument.parse(utf8.decode(file!.content));
  }
  XmlDocument.parse(
    utf8.decode(archive.findFile('META-INF/container.xml')!.content),
  );
  XmlDocument.parse(utf8.decode(archive.findFile('EPUB/content.opf')!.content));
  XmlDocument.parse(utf8.decode(archive.findFile('EPUB/nav.xhtml')!.content));
  XmlDocument.parse(utf8.decode(archive.findFile('EPUB/toc.ncx')!.content));
  return archive;
}

Uint8List _tinyPng() => Uint8List.fromList([
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x00,
]);

Uint8List _sourceEpub() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.noCompress(
        'mimetype',
        'application/epub+zip'.length,
        utf8.encode('application/epub+zip'),
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '''<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OPS/package.opf',
        '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0"><metadata><dc:identifier>source-id</dc:identifier><dc:title>保留源书</dc:title><dc:creator>源作者</dc:creator></metadata><manifest><item id="chapter" href="text/chapter.xhtml" media-type="application/xhtml+xml"/><item id="pic" href="images/pic.png" media-type="image/png"/></manifest><spine><itemref idref="chapter"/></spine></package>''',
      ),
    )
    ..addFile(
      ArchiveFile.string(
        'OPS/text/chapter.xhtml',
        '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>第一章 &amp; 序</h1><p>源 EPUB 正文</p><img src="../images/pic.png" alt="本地插图"/></body></html>''',
      ),
    )
    ..addFile(ArchiveFile.bytes('OPS/images/pic.png', _tinyPng()));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

class _MemoryEpubSink implements EpubSink {
  final fileNames = <String>[];
  final files = <Uint8List>[];

  @override
  Future<ExportTarget> saveEpub({
    required String fileName,
    required Uint8List bytes,
  }) async {
    fileNames.add(fileName);
    files.add(Uint8List.fromList(bytes));
    return ExportTarget(path: '/Downloads/$fileName', isPublic: true);
  }
}
