import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/services/book_epub_export.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/platform_channel.dart';

void main() {
  group('buildEpubArchive', () {
    test(
      'writes a valid EPUB with safe metadata and available online images',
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
                    url: 'https://example.invalid/images/cover.png',
                    alt: '插图 "封面" & 文字',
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
          coverBytes: png,
          coverExtension: 'png',
          imageLoader: (_, url) async =>
              url == 'https://example.invalid/images/cover.png' ? png : null,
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
      },
    );
  });

  group('BookEpubExport', () {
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
        expect(sink.fileNames.single, '在线作品.epub');
        expect(sink.files.single, isNotEmpty);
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
