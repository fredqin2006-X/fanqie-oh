import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/txt_text_pipeline.dart';

void main() {
  group('TXT byte codec', () {
    test('round-trips the supported output encodings at the byte layer', () {
      const text = '第一章 · 中文《测试》\nemoji 😀\n';
      for (final encoding in [
        TxtEncoding.utf8,
        TxtEncoding.utf8Bom,
        TxtEncoding.utf16Le,
        TxtEncoding.utf16Be,
      ]) {
        final bytes = encodeTxtText(text, encoding);
        expect(decodeTxtBytes(bytes), text, reason: encoding.label);
      }

      const gbkText = '第一章 · 中文《测试》\n';
      final gbkBytes = encodeTxtText(gbkText, TxtEncoding.gbk);
      expect(decodeTxtBytes(gbkBytes, encoding: TxtEncoding.gbk), gbkText);
    });

    test('rejects characters GBK cannot represent before writing', () {
      expect(
        () => encodeTxtText('中文😀', TxtEncoding.gbk),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('未写入文件'),
          ),
        ),
      );
    });

    test('auto-detects only BOM-marked UTF and strict UTF-8', () {
      expect(
        decodeTxtBytes(
          Uint8List.fromList([
            0xef,
            0xbb,
            0xbf,
            ...[0x41],
          ]),
        ),
        'A',
      );
      expect(decodeTxtBytes(encodeTxtText('标题', TxtEncoding.utf16Le)), '标题');
      expect(
        () => decodeTxtBytes(Uint8List.fromList([0xd6, 0xd0, 0xce, 0xc4])),
        throwsA(isA<TxtEncodingSelectionRequired>()),
      );
      expect(
        decodeTxtBytes(
          Uint8List.fromList([0xd6, 0xd0, 0xce, 0xc4]),
          encoding: TxtEncoding.gbk,
        ),
        '中文',
      );
    });

    test(
      'import sanitation removes BOM, controls and noncanonical newlines',
      () {
        expect(
          sanitizeTxtForImport('\uFEFF甲\u0001乙\r\n丙\r丁\u0000'),
          '甲\u200B乙\n丙\n丁',
        );
        expect(sanitizeTxtForDisplay('甲\u0001乙'), '甲\u200B乙');
      },
    );
  });
}
