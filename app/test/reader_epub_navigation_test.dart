import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_epub_document.dart';

void main() {
  group('EPUB navigation', () {
    test('parses EPUB3 nav hierarchy and maps fragments to spine order', () {
      final parsed = parseImportedBookBytes(
        fileName: 'epub3.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine><itemref idref="two"/><itemref idref="one"/></spine>',
          ),
          extra: {
            'OEBPS/Navigation/nav.xhtml':
                '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
              <nav epub:type="landmarks"><ol>
                <li><a href="../Text/one.xhtml#landmark">Landmark</a></li>
              </ol></nav>
              <nav epub:type="toc"><ol>
                <li><a href="../Text/two.xhtml#middle%20heading">Part II</a><ol>
                  <li><a href="../Text/one.xhtml#start">First</a></li>
                  <li><a href="../../../outside.xhtml#escape">Bad archive path</a></li>
                  <li><a href="..%2F..%2F..%2Foutside.xhtml#escape">Encoded path traversal</a></li>
                  <li><a href="missing.xhtml#missing">Missing item</a></li>
                  <li><a href="../Text/one.xhtml#bad%">Malformed fragment</a></li>
                  <li><a href="https://example.test/book">External link</a></li>
                </ol></li>
              </ol></nav>
            </body></html>''',
          },
        ),
      );

      expect(parsed.chapters.map((chapter) => chapter.title), [
        'Second',
        'First',
      ]);
      expect(parsed.epub!.sections.map((section) => section.idref), [
        'two',
        'one',
      ]);
      expect(parsed.epub!.sections.map((section) => section.spineIndex), [
        0,
        1,
      ]);
      expect(parsed.epub!.navigation, hasLength(1));
      final part = parsed.epub!.navigation.single;
      expect(part.label, 'Part II');
      expect(part.sectionIndex, 0);
      expect(part.fragment, 'middle heading');
      expect(part.children.map((entry) => entry.label), ['First']);
      expect(part.children.single.sectionIndex, 1);
      expect(part.children.single.fragment, 'start');

      final transferred = ParsedReaderEpubPublication.fromTransfer(
        parsed.epub!.toTransfer(),
      );
      expect(transferred.navigation.single.children.single.fragment, 'start');
      expect(transferred.sections.map((section) => section.idref), [
        'two',
        'one',
      ]);
    });

    test('uses EPUB2 NCX when there is no EPUB3 nav document', () {
      final parsed = parseImportedBookBytes(
        fileName: 'epub2.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine toc="ncx"><itemref idref="one"/><itemref idref="two"/></spine>',
          ),
          extra: {
            'OEBPS/toc.ncx': '''<?xml version="1.0"?>
              <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/">
                <navMap><navPoint id="part" playOrder="2"><navLabel><text>Part I</text></navLabel><content src="Text/one.xhtml#opening"/>
                  <navPoint id="chapter" playOrder="1"><navLabel><text>Chapter 1</text></navLabel><content src="Text/two.xhtml#body"/></navPoint>
                </navPoint></navMap>
              </ncx>''',
          },
        ),
      );

      expect(parsed.epub!.navigation.map((entry) => entry.label), ['Part I']);
      expect(parsed.chapters.map((chapter) => chapter.title), [
        'First',
        'Second',
      ]);
      final part = parsed.epub!.navigation.single;
      expect(part.sectionIndex, 0);
      expect(part.fragment, 'opening');
      expect(part.children.single.sectionIndex, 1);
      expect(part.children.single.fragment, 'body');
    });

    test('bad or missing navigation safely falls back to the spine', () {
      final parsed = parseImportedBookBytes(
        fileName: 'fallback.epub',
        bytes: _epub(
          opf: _opf(
            '''<item id="nav" href="missing/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>''',
            '<spine><itemref idref="one"/></spine>',
          ),
        ),
      );

      expect(parsed.chapters, hasLength(1));
      expect(parsed.chapters.single.title, 'First');
      expect(parsed.epub!.sections.single.spineIndex, 0);
      expect(parsed.epub!.navigation, isEmpty);
    });

    test(
      'navigation entries without hrefs leave the classic directory intact',
      () {
        final parsed = parseImportedBookBytes(
          fileName: 'missing-hrefs.epub',
          bytes: _epub(
            opf: _opf(
              '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>''',
              '<spine><itemref idref="one"/></spine>',
            ),
            extra: {
              'OEBPS/Navigation/nav.xhtml':
                  '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
              <nav epub:type="toc"><ol><li><span>Untargeted chapter</span></li></ol></nav>
            </body></html>''',
            },
          ),
        );

        expect(parsed.epub!.navigation, isEmpty);
        expect(parsed.chapters.map((chapter) => chapter.title), ['First']);
        expect(parsed.epub!.sections.map((section) => section.idref), ['one']);
        expect(parsed.epub!.sections.single.spineIndex, 0);
      },
    );

    test(
      'binds navigation to stable chapter ids and upgrades old manifests',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'fqapp-epub-navigation-',
        );
        try {
          final bytes = _epub(
            opf: _opf(
              '''<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
               <item id="one" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
               <item id="two" href="Text/two.xhtml" media-type="application/xhtml+xml"/>''',
              '<spine><itemref idref="two"/><itemref idref="one"/></spine>',
            ),
            extra: {
              'OEBPS/Navigation/nav.xhtml':
                  '''<html><body><nav epub:type="toc"><ol>
              <li><a href="../Text/two.xhtml#middle">Part II</a><ol>
                <li><a href="../Text/one.xhtml#start">First</a></li>
              </ol></li>
            </ol></nav></body></html>''',
            },
          );
          final parsed = parseImportedBookBytes(
            fileName: 'cached.epub',
            bytes: bytes,
          );
          final source = File(
            '${root.path}${Platform.pathSeparator}source.epub',
          )..writeAsBytesSync(bytes);
          final chapters = [
            for (var index = 0; index < parsed.chapters.length; index++)
              (
                chapterId: 'legacy-chapter-$index',
                title: parsed.chapters[index].title,
                text: parsed.chapters[index].text,
              ),
          ];
          final store = ReaderEpubDocumentStore.instance;
          final document = await store.prepareSource(
            bookId: 'legacy-navigation-test',
            source: source,
            title: parsed.title,
            chapters: chapters,
            publication: parsed.epub,
          );

          expect(document.sections.map((section) => section.chapterId), [
            'legacy-chapter-0',
            'legacy-chapter-1',
          ]);
          expect(document.navigation.single.chapterId, 'legacy-chapter-0');
          expect(
            document.navigation.single.children.single.chapterId,
            'legacy-chapter-1',
          );
          expect(document.navigation.single.fragment, 'middle');

          final marker = File(
            '${root.path}${Platform.pathSeparator}epub-document-v2'
            '${Platform.pathSeparator}publication.json',
          );
          final legacyMarker =
              jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>
                ..remove('navigation');
          marker.writeAsStringSync(jsonEncode(legacyMarker));
          final reopened = await store.prepareSource(
            bookId: 'legacy-navigation-test',
            source: source,
            title: parsed.title,
            chapters: chapters,
          );

          expect(reopened.navigation.single.chapterId, 'legacy-chapter-0');
          expect(
            reopened.navigation.single.children.single.chapterId,
            'legacy-chapter-1',
          );
          expect(reopened.sections.map((section) => section.chapterId), [
            'legacy-chapter-0',
            'legacy-chapter-1',
          ]);
          final unchangedLegacyMarker =
              jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
          expect(unchangedLegacyMarker.containsKey('navigation'), isFalse);
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  });
}

Uint8List _epub({required String opf, Map<String, String> extra = const {}}) {
  final archive = Archive()
    ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
    ..addFile(
      ArchiveFile.string(
        'META-INF/container.xml',
        '''<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>''',
      ),
    )
    ..addFile(ArchiveFile.string('OEBPS/content.opf', opf));
  for (final entry in extra.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  for (final path in ['OEBPS/Text/one.xhtml', 'OEBPS/Text/two.xhtml']) {
    if (extra.containsKey(path)) continue;
    archive.addFile(
      ArchiveFile.string(
        path,
        path.endsWith('one.xhtml')
            ? '<html><body><h1>First</h1><p>one text</p></body></html>'
            : '<html><body><h1>Second</h1><p>two text</p></body></html>',
      ),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _opf(String manifest, String spine) =>
    '''<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <metadata><dc:title>Navigation Test</dc:title></metadata>
      <manifest>$manifest</manifest>
      $spine
    </package>''';
