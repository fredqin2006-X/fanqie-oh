import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/local_azw3_parser.dart';

Uint8List _buildKf8Header({
  required String title,
  required String author,
  required int textLength,
  required int textRecordCount,
  required int mobiVersion,
  int compression = 1,
  int encryptionType = 0,
  int firstImageIndex = 0xffffffff,
  bool hasCover = false,
}) {
  final fullNameBytes = utf8.encode(title);
  final exthBody = BytesBuilder();
  void addExth(int type, List<int> payload) {
    final hdr = ByteData(8);
    hdr.setUint32(0, type, Endian.big);
    hdr.setUint32(4, 8 + payload.length, Endian.big);
    exthBody.add(hdr.buffer.asUint8List());
    exthBody.add(payload);
  }

  addExth(100, utf8.encode(author));
  addExth(503, utf8.encode(title));
  if (hasCover) {
    final c = ByteData(4)..setUint32(0, 0, Endian.big);
    addExth(201, c.buffer.asUint8List());
  }
  final exthRaw = exthBody.toBytes();
  final exthLen = 12 + exthRaw.length;
  final exthHeader = ByteData(12);
  exthHeader.setUint32(0, 0x45585448, Endian.big);
  exthHeader.setUint32(4, exthLen, Endian.big);
  exthHeader.setUint32(8, hasCover ? 3 : 2, Endian.big);

  const mobiHeaderLen = 232;
  final fullNameOffset = 16 + mobiHeaderLen + exthLen;
  final rec = BytesBuilder();
  final palmDoc = ByteData(16);
  palmDoc.setUint16(0, compression, Endian.big);
  palmDoc.setUint32(4, textLength, Endian.big);
  palmDoc.setUint16(8, textRecordCount, Endian.big);
  palmDoc.setUint16(10, 4096, Endian.big);
  palmDoc.setUint16(12, encryptionType, Endian.big);
  rec.add(palmDoc.buffer.asUint8List());

  final mobi = ByteData(mobiHeaderLen);
  mobi.setUint32(0, 0x4d4f4249, Endian.big);
  mobi.setUint32(4, mobiHeaderLen, Endian.big);
  mobi.setUint32(8, 248, Endian.big); // KF8
  mobi.setUint32(12, 65001, Endian.big);
  mobi.setUint32(20, mobiVersion, Endian.big);
  mobi.setUint32(68, fullNameOffset, Endian.big);
  mobi.setUint32(72, fullNameBytes.length, Endian.big);
  mobi.setUint32(92, firstImageIndex, Endian.big);
  mobi.setUint32(112, 0x40, Endian.big);
  rec.add(mobi.buffer.asUint8List());
  rec.add(exthHeader.buffer.asUint8List());
  rec.add(exthRaw);
  rec.add(fullNameBytes);
  return rec.toBytes();
}

Uint8List _packPdb(List<Uint8List> records) {
  final headerSize = 78 + records.length * 8;
  final pdb = ByteData(headerSize);
  final name = latin1.encode('TestAzw3');
  for (var i = 0; i < name.length; i++) {
    pdb.setUint8(i, name[i]);
  }
  final tag = latin1.encode('BOOKMOBI');
  for (var i = 0; i < 8; i++) {
    pdb.setUint8(60 + i, tag[i]);
  }
  pdb.setUint16(76, records.length, Endian.big);
  var offset = headerSize;
  for (var i = 0; i < records.length; i++) {
    pdb.setUint32(78 + i * 8, offset, Endian.big);
    offset += records[i].length;
  }
  final out = BytesBuilder()..add(pdb.buffer.asUint8List());
  for (final r in records) {
    out.add(r);
  }
  return out.toBytes();
}

final Uint8List _sampleJpg = Uint8List.fromList(const [
  0xff,
  0xd8,
  0xff,
  0xe0,
  0x00,
  0x10,
  0x4a,
  0x46,
  0x49,
  0x46,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseLocalAzw3Bytes', () {
    test(
      'parses standalone KF8 AZW3 with multi-document HTML chapters and cover',
      () {
        final html = utf8.encode(
          '<html><body><h1>第一章 启示</h1><p>星门在零点开启。</p></body></html>'
          '<html><body><h1>第二章 回响</h1><p>远航队穿越星环。</p></body></html>',
        );
        final rec0 = _buildKf8Header(
          title: '星环纪事',
          author: '陈星',
          textLength: html.length,
          textRecordCount: 1,
          mobiVersion: 8,
          firstImageIndex: 2,
          hasCover: true,
        );
        final bytes = _packPdb([rec0, Uint8List.fromList(html), _sampleJpg]);

        final parsed = parseLocalAzw3Bytes(
          fallbackTitle: 'fallback',
          bytes: bytes,
        );
        expect(parsed.title, '星环纪事');
        expect(parsed.author, '陈星');
        expect(parsed.coverExtension, 'jpg');
        expect(parsed.coverBytes, _sampleJpg);
        expect(parsed.chapters, hasLength(2));
        expect(parsed.chapters[0].title, '第一章 启示');
        expect(parsed.chapters[0].text, contains('星门在零点开启'));
        expect(parsed.chapters[1].title, '第二章 回响');
        expect(parsed.chapters[1].text, contains('远航队穿越星环'));
      },
    );

    test('parses combo MOBI6 + BOUNDARY + KF8 AZW3 using KF8 stream', () {
      final mobi6Html = utf8.encode('<p>legacy mobi6</p>');
      final kf8Html = utf8.encode(
        '<html><body><h1>KF8 第一章</h1><p>来自 BOUNDARY 后的 KF8 正文。</p></body></html>'
        '<html><body><h1>KF8 第二章</h1><p>第二章正文内容。</p></body></html>',
      );
      final rec0 = _buildKf8Header(
        title: '旧标题',
        author: '旧作者',
        textLength: mobi6Html.length,
        textRecordCount: 1,
        mobiVersion: 6,
      );
      final boundary = Uint8List.fromList(latin1.encode('BOUNDARY'));
      final kf8Header = _buildKf8Header(
        title: '组合版 KF8',
        author: '新作者',
        textLength: kf8Html.length,
        textRecordCount: 1,
        mobiVersion: 8,
      );
      final bytes = _packPdb([
        rec0,
        Uint8List.fromList(mobi6Html),
        boundary,
        kf8Header,
        Uint8List.fromList(kf8Html),
      ]);

      final parsed = parseLocalAzw3Bytes(fallbackTitle: 'combo', bytes: bytes);
      expect(parsed.title, '组合版 KF8');
      expect(parsed.author, '新作者');
      expect(parsed.chapters, hasLength(2));
      expect(parsed.chapters[0].text, contains('来自 BOUNDARY 后的 KF8 正文'));
    });

    test('rejects DRM-encrypted AZW3 honestly without bypass', () {
      final html = utf8.encode('<p>drm</p>');
      final rec0 = _buildKf8Header(
        title: '加密 AZW3',
        author: '作者',
        textLength: html.length,
        textRecordCount: 1,
        mobiVersion: 8,
        encryptionType: 2,
      );
      final bytes = _packPdb([rec0, Uint8List.fromList(html)]);
      expect(
        () => parseLocalAzw3Bytes(fallbackTitle: 'drm', bytes: bytes),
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

  group('ImportedBookStore AZW3 preservation', () {
    late Directory tempDir;
    late ImportedBookStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('azw3_store_test_');
      store = ImportedBookStore(rootDirectoryProvider: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'imports AZW3, preserves untouched source.azw3, and keeps TXT path intact',
      () async {
        final html = utf8.encode(
          '<html><body><h1>卷一</h1><p>保留原始 AZW3 字节。</p></body></html>'
          '<html><body><h1>卷二</h1><p>章节映射稳定。</p></body></html>',
        );
        final rec0 = _buildKf8Header(
          title: '天工开物',
          author: '宋应星',
          textLength: html.length,
          textRecordCount: 1,
          mobiVersion: 8,
        );
        final azw3Bytes = _packPdb([rec0, Uint8List.fromList(html)]);

        final book = await store.importBytes(
          fileName: 'tiangong.azw3',
          bytes: azw3Bytes,
        );
        expect(book.format, 'azw3');
        expect(book.title, '天工开物');
        expect(book.author, '宋应星');
        expect(book.chapters, hasLength(2));
        expect(
          await store.chapterText(book.id, book.chapters[0].itemId),
          contains('保留原始 AZW3 字节'),
        );
        final source = File(
          '${book.directory}${Platform.pathSeparator}source.azw3',
        );
        expect(await source.exists(), isTrue);
        expect(await source.readAsBytes(), azw3Bytes);
      },
    );
  });
}
