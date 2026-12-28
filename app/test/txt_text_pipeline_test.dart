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
        expect(
          decodeTxtBytes(bytes, encoding: encoding),
          text,
          reason: encoding.label,
        );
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

    test('display sanitation preserves source offsets', () {
      expect(sanitizeTxtForDisplay('甲\u0001乙'), '甲\u200B乙');
    });
  });
}
