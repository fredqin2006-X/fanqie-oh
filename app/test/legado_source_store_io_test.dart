import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/legado_book_source.dart';
import 'package:fqapp/pages/legado_source_manager_page.dart';
import 'package:fqapp/services/legado_source_io.dart';
import 'package:fqapp/services/legado_source_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sampleJsonArray = '''
[
  {
    "bookSourceUrl": "https://example-a.test",
    "bookSourceName": "社区测试源A",
    "bookSourceGroup": "精选,玄幻",
    "bookSourceType": 0,
    "enabled": true,
    "searchUrl": "https://example-a.test/search?q={{key}}&p={{page}}",
    "exploreUrl": "玄幻::/cat/1\\n都市::/cat/2",
    "ruleSearch": {
      "bookList": ".list .item",
      "name": "h3@text",
      "author": ".author@text",
      "bookUrl": "a@href"
    },
    "ruleBookInfo": {
      "name": "h1@text",
      "tocUrl": ".toc@href"
    },
    "ruleToc": {
      "chapterList": "#chapters li a",
      "chapterName": "text",
      "chapterUrl": "href"
    },
    "ruleContent": {
      "content": "#content@html"
    },
    "customCommunityTag": "preserved-roundtrip"
  },
  {
    "bookSourceUrl": "https://dead-source.test",
    "bookSourceName": "失效测试源B",
    "bookSourceGroup": "测试",
    "bookSourceType": 0,
    "enabled": true,
    "searchUrl": "https://dead-source.test/s?k={{key}}",
    "ruleSearch": {
      "bookList": "li",
      "name": "a@text",
      "bookUrl": "a@href"
    }
  }
]
''';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegadoSourceStore.instance.resetForTest();
  });

  test(
    'LegadoBookSource parses community JSON array and preserves extra fields',
    () {
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);
      expect(sources, hasLength(2));
      expect(sources[0].bookSourceName, '社区测试源A');
      expect(sources[0].groups, ['精选', '玄幻']);
      expect(sources[0].supportsSearch, isTrue);
      expect(sources[0].supportsExplore, isTrue);
      expect(
        sources[0].extraFields['customCommunityTag'],
        'preserved-roundtrip',
      );

      final reEncoded = LegadoSourceIo.exportToJsonString(sources);
      final reparsed = LegadoBookSource.parseJsonText(reEncoded);
      expect(
        reparsed[0].extraFields['customCommunityTag'],
        'preserved-roundtrip',
      );
      expect(reparsed[0].ruleContent?.content, '#content@html');
    },
  );

  test(
    'LegadoSourceIo supports File, URL, and QR image encode/decode round-trip',
    () async {
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);

      // 1. File round-trip
      final tempDir = await Directory.systemTemp.createTemp('legado_io_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final jsonPath = '${tempDir.path}/sources.json';
      await LegadoSourceIo.exportToFile(sources, jsonPath);
      final fromFile = await LegadoSourceIo.importFromFile(jsonPath);
      expect(fromFile.map((s) => s.bookSourceUrl), [
        'https://example-a.test',
        'https://dead-source.test',
      ]);

      // 2. URL import via mock http.Client
      final client = MockClient((req) async {
        expect(req.url.toString(), 'https://cdn.example.test/shuyuan.json');
        return http.Response.bytes(utf8.encode(sampleJsonArray), 200);
      });
      final fromUrl = await LegadoSourceIo.importFromTextOrUrl(
        'https://cdn.example.test/shuyuan.json',
        client: client,
      );
      expect(fromUrl, hasLength(2));

      // 3. QR code PNG round-trip decode using zxing2
      final qrPayload = LegadoSourceIo.buildQrPayload(sources[1]);
      final qrCode = QrCode.fromData(
        data: qrPayload,
        errorCorrectLevel: QrErrorCorrectLevel.L,
      );
      final qrImage = QrImage(qrCode);
      const scale = 6;
      const margin = 4;
      final dim = (qrImage.moduleCount + margin * 2) * scale;
      final raster = img.Image(width: dim, height: dim);
      img.fill(raster, color: img.ColorRgb8(255, 255, 255));
      for (var y = 0; y < qrImage.moduleCount; y++) {
        for (var x = 0; x < qrImage.moduleCount; x++) {
          if (qrImage.isDark(y, x)) {
            img.fillRect(
              raster,
              x1: (x + margin) * scale,
              y1: (y + margin) * scale,
              x2: (x + margin + 1) * scale - 1,
              y2: (y + margin + 1) * scale - 1,
              color: img.ColorRgb8(0, 0, 0),
            );
          }
        }
      }
      final pngBytes = Uint8List.fromList(img.encodePng(raster));
      final decodedText = LegadoSourceIo.decodeQrImageBytes(pngBytes);
      final fromQr = LegadoBookSource.parseJsonText(decodedText);
      expect(fromQr, hasLength(1));
      expect(fromQr.first.bookSourceUrl, 'https://dead-source.test');
    },
  );

  test(
    'LegadoSourceStore isolates cookies, login headers, and variables per source',
    () async {
      final store = LegadoSourceStore.instance;
      final sources = LegadoBookSource.parseJsonText(sampleJsonArray);
      await store.upsertAll(sources);

      final keyA = sources[0].sourceKey;
      final keyB = sources[1].sourceKey;
      expect(keyA, isNot(equals(keyB)));

      await store.mergeCookiesFromHeader(
        keyA,
        'session=tokenA; Path=/; HttpOnly',
      );
      await store.mergeCookiesFromHeader(keyB, 'session=tokenB');
      await store.putLoginHeader(keyA, '{"Authorization":"Bearer A"}');
      await store.setSourceVariable(keyA, 'varA');

      expect(await store.getCookieHeader(keyA, key: 'session'), 'tokenA');
      expect(await store.getCookieHeader(keyB, key: 'session'), 'tokenB');
      expect(await store.getLoginHeader(keyA), '{"Authorization":"Bearer A"}');
      expect(await store.getLoginHeader(keyB), isEmpty);
      expect(await store.getSourceVariable(keyA), 'varA');
      expect(await store.getSourceVariable(keyB), isEmpty);

      await store.clearSourceSession(keyA);
      expect(await store.getCookieHeader(keyA), isEmpty);
      expect(await store.getLoginHeader(keyA), isEmpty);
      // Source B session remains intact.
      expect(await store.getCookieHeader(keyB, key: 'session'), 'tokenB');
    },
  );

  testWidgets(
    'LegadoSourceManagerPage batch-validates and disables failed sources',
    (tester) async {
      final store = LegadoSourceStore.instance;
      await store.upsertAll(LegadoBookSource.parseJsonText(sampleJsonArray));

      await tester.pumpWidget(
        MaterialApp(
          home: LegadoSourceManagerPage(
            validator: (src) async {
              final ok = src.bookSourceUrl == 'https://example-a.test';
              return LegadoSourceCheckResult(
                sourceUrl: src.bookSourceUrl,
                ok: ok,
                elapsedMs: ok ? 120 : 8000,
                stage: '搜索校验',
                message: ok ? '正常' : '连接超时',
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('社区测试源A'), findsOneWidget);
      expect(find.text('失效测试源B'), findsOneWidget);

      await tester.tap(find.byTooltip('批量校验失效源'));
      await tester.pumpAndSettle();

      expect(find.textContaining('可用 1 个，失效 1 个'), findsOneWidget);
      expect(find.textContaining('校验失败（搜索校验）：连接超时'), findsOneWidget);

      await tester.tap(find.text('禁用失效源'));
      await tester.pumpAndSettle();

      expect(store.findByUrl('https://dead-source.test')?.enabled, isFalse);
      expect(
        store.findByUrl('https://dead-source.test')?.groups,
        contains('失效'),
      );
      expect(store.findByUrl('https://example-a.test')?.enabled, isTrue);
    },
  );
}
