import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_mobi_parser.dart';

/// Builds a spec-compliant PalmDB + MOBI6 binary fixture for testing.
Uint8List _buildMobiFixture({
  required String title,
  required String author,
  required String htmlBody,
  bool compressPalmDoc = false,
  int encryptionType = 0,
  Uint8List? coverPng,
}) {
  final bodyBytes = Uint8List.fromList(utf8.encode(htmlBody));
  final textRec = compressPalmDoc
      ? _simplePalmDocCompress(bodyBytes)
      : bodyBytes;
  final fullNameBytes = utf8.encode(title);
  final authorBytes = utf8.encode(author);
  final titleBytes = utf8.encode(title);

  // Build EXTH header with author (100), coverOffset (201), updatedTitle (503).
  final exthBody = BytesBuilder();
  void addExth(int type, List<int> payload) {
    final hdr = ByteData(8);
    hdr.setUint32(0, type, Endian.big);
    hdr.setUint32(4, 8 + payload.length, Endian.big);
    exthBody.add(hdr.buffer.asUint8List());
    exthBody.add(payload);
  }

  addExth(100, authorBytes);
  addExth(503, titleBytes);
  if (coverPng != null) {
    final c = ByteData(4)..setUint32(0, 0, Endian.big);
    addExth(201, c.buffer.asUint8List());
  }
  final exthCount = coverPng != null ? 3 : 2;
  final exthRaw = exthBody.toBytes();
  final exthLen = 12 + exthRaw.length;
  final exthHeader = ByteData(12);
  exthHeader.setUint32(0, 0x45585448, Endian.big); // EXTH
  exthHeader.setUint32(4, exthLen, Endian.big);
  exthHeader.setUint32(8, exthCount, Endian.big);

  const mobiHeaderLen = 232;
  final fullNameOffset = 16 + mobiHeaderLen + exthLen;
  final rec0 = BytesBuilder();
  final palmDoc = ByteData(16);
  palmDoc.setUint16(0, compressPalmDoc ? 2 : 1, Endian.big);
  palmDoc.setUint32(4, bodyBytes.length, Endian.big);
  palmDoc.setUint16(8, 1, Endian.big); // 1 text record
  palmDoc.setUint16(10, 4096, Endian.big);
  palmDoc.setUint16(12, encryptionType, Endian.big);
  rec0.add(palmDoc.buffer.asUint8List());

  final mobi = ByteData(mobiHeaderLen);
  mobi.setUint32(0, 0x4d4f4249, Endian.big); // MOBI
  mobi.setUint32(4, mobiHeaderLen, Endian.big);
  mobi.setUint32(8, 2, Endian.big); // MOBI book
  mobi.setUint32(12, 65001, Endian.big); // UTF-8
  mobi.setUint32(20, 6, Endian.big); // MOBI version 6
  mobi.setUint32(68, fullNameOffset, Endian.big);
  mobi.setUint32(72, fullNameBytes.length, Endian.big);
  mobi.setUint32(
    92,
    coverPng != null ? 2 : 0xffffffff,
    Endian.big,
  ); // firstImageIndex
  mobi.setUint32(112, 0x40, Endian.big); // EXTH present
  rec0.add(mobi.buffer.asUint8List());
  rec0.add(exthHeader.buffer.asUint8List());
  rec0.add(exthRaw);
  rec0.add(fullNameBytes);

  final records = <Uint8List>[rec0.toBytes(), textRec, ?coverPng];

  final headerSize = 78 + records.length * 8;
  final pdb = ByteData(headerSize);
  final nameBytes = latin1.encode('TestMobi');
  for (var i = 0; i < nameBytes.length; i++) {
    pdb.setUint8(i, nameBytes[i]);
  }
  final bookTag = latin1.encode('BOOKMOBI');
  for (var i = 0; i < 8; i++) {
    pdb.setUint8(60 + i, bookTag[i]);
  }
  pdb.setUint16(76, records.length, Endian.big);

  var offset = headerSize;
  for (var i = 0; i < records.length; i++) {
    pdb.setUint32(78 + i * 8, offset, Endian.big);
    offset += records[i].length;
  }

  final out = BytesBuilder();
  out.add(pdb.buffer.asUint8List());
  for (final rec in records) {
    out.add(rec);
  }
  return out.toBytes();
}

/// Uses PalmDOC space+char (0xC0..0xFF) and literal-run (0x01..0x08) opcodes
/// plus a real LZ77 back-reference to exercise the full decompressor.
Uint8List _simplePalmDocCompress(Uint8List input) {
  final out = <int>[];
  var i = 0;
  while (i < input.length) {
    // Emit a real back-reference when a 4-byte match occurs within 128 bytes.
    var matchedDist = 0;
    var matchedLen = 0;
    if (i >= 4) {
      final windowStart = i > 128 ? i - 128 : 0;
      for (var pos = windowStart; pos < i; pos++) {
        var len = 0;
        while (len < 10 &&
            i + len < input.length &&
            input[pos + len] == input[i + len]) {
          len++;
        }
        if (len >= 4 && len > matchedLen) {
          matchedLen = len;
          matchedDist = i - pos;
        }
      }
    }
    if (matchedLen >= 4) {
      final pair = 0x8000 | (matchedDist << 3) | (matchedLen - 3);
      out.add((pair >> 8) & 0xff);
      out.add(pair & 0xff);
      i += matchedLen;
    } else if (input[i] == 0x20 &&
        i + 1 < input.length &&
        input[i + 1] >= 0x40 &&
        input[i + 1] <= 0x7f) {
      out.add(input[i + 1] | 0x80);
      i += 2;
    } else if (input[i] >= 0x80 || (input[i] >= 0x01 && input[i] <= 0x08)) {
      final chunk = <int>[];
      while (chunk.length < 8 &&
          i < input.length &&
          (input[i] >= 0x80 || (input[i] >= 0x01 && input[i] <= 0x08))) {
        chunk.add(input[i++]);
      }
      out.add(chunk.length);
      out.addAll(chunk);
    } else {
      out.add(input[i++]);
    }
  }
  return Uint8List.fromList(out);
}

final Uint8List _samplePng = Uint8List.fromList(const [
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
  0x0d,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseLocalMobiBytes', () {
    test(
      'parses PalmDOC compressed multi-chapter UTF-8 MOBI with EXTH metadata and cover',
      () {
        const html = '''
<html><body>
<h1>第一章 远航</h1>
<p>清晨的港湾微风轻拂，Alpha01 准备启航，Alpha01 再次确认航线。</p>
<mbp:pagebreak/>
<h1>第二章 迷雾</h1>
<p>海峡被浓雾笼罩，远方的灯塔隐约可见。</p>
</body></html>
''';
        final bytes = _buildMobiFixture(
          title: '远航记',
          author: '林舟',
          htmlBody: html,
          compressPalmDoc: true,
          coverPng: _samplePng,
        );
        final parsed = parseLocalMobiBytes(
          fallbackTitle: 'fallback',
          bytes: bytes,
        );
        expect(parsed.title, '远航记');
        expect(parsed.author, '林舟');
        expect(parsed.coverExtension, 'png');
        expect(parsed.coverBytes, _samplePng);
        expect(parsed.chapters, hasLength(2));
        expect(parsed.chapters[0].title, '第一章 远航');
        expect(parsed.chapters[0].text, contains('Alpha01 再次确认航线'));
        expect(parsed.chapters[1].title, '第二章 迷雾');
        expect(parsed.chapters[1].text, contains('远方的灯塔'));
      },
    );

    test('rejects DRM-encrypted MOBI honestly without bypass', () {
      final bytes = _buildMobiFixture(
        title: '加密书',
        author: '作者',
        htmlBody: '<p>secret</p>',
        encryptionType: 2,
      );
      expect(
        () => parseLocalMobiBytes(fallbackTitle: 'enc', bytes: bytes),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('DRM'),
          ),
        ),
      );
    });
  });

  group('ImportedBookStore MOBI preservation', () {
    late Directory tempDir;
    late ImportedBookStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('mobi_store_test_');
      store = ImportedBookStore(rootDirectoryProvider: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'imports MOBI, preserves untouched source.mobi, and keeps TXT path intact',
      () async {
        final mobiBytes = _buildMobiFixture(
          title: '风起长林',
          author: '海晏',
          htmlBody:
              '<h1>第一章 序</h1><p>长林军驻守北境。</p><mbp:pagebreak/><h1>第二章 归</h1><p>冬雪初霁。</p>',
          compressPalmDoc: true,
        );
        final book = await store.importBytes(
          fileName: 'fengqi.mobi',
          bytes: mobiBytes,
        );
        expect(book.format, 'mobi');
        expect(book.title, '风起长林');
        expect(book.author, '海晏');
        expect(book.chapters, hasLength(2));
        expect(
          await store.chapterText(book.id, book.chapters[0].itemId),
          contains('长林军驻守北境'),
        );
        final source = File(
          '${book.directory}${Platform.pathSeparator}source.mobi',
        );
        expect(await source.exists(), isTrue);
        expect(await source.readAsBytes(), mobiBytes);

        final txtBook = await store.importBytes(
          fileName: 'plain.txt',
          bytes: Uint8List.fromList(utf8.encode('第一章\n普通文本不受影响。')),
        );
        expect(txtBook.format, 'txt');
      },
    );
  });
}
