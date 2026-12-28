import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_build_info.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/poster_cache.dart';
import 'package:fqapp/widgets/reader/reader_illustration.dart';
import 'package:fqapp/widgets/reader/reader_illustration_diagnostics.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';

final _healthyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
  'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
  'AAAAAElFTkSuQmCC',
);
final _brokenPng = Uint8List.sublistView(_healthyPng, 0, 11);

void main() {
  for (final fromResizedCache in [false, true]) {
    final variant = fromResizedCache ? 'resized image' : 'original image';
    testWidgets('retry downloads once after a corrupt $variant', (
      tester,
    ) async {
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      const width = 128;
      const height = 256;
      final url = 'https://images.example.test/$fromResizedCache.png?sig=test';
      final resizedKey = 'resized_w128_h256_$url';
      final otherSizeKey = 'resized_w96_h96_$url';
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      final root = Directory.systemTemp.createTempSync('fqapp_reader_retry_');
      messenger.setMockMethodCallHandler(pathProvider, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(pathProvider, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        await root.delete(recursive: true);
      });

      var requests = 0;
      final transport = MockClient((request) async {
        expect(request.url.toString(), url);
        requests++;
        return http.Response.bytes(
          _healthyPng,
          200,
          headers: {'content-type': 'image/png'},
        );
      });
      addTearDown(transport.close);
      final cache = await tester.runAsync(() async {
        final cache = PosterCache.withConfig(
          Config(
            'test_images',
            repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
            fileService: HttpFileService(httpClient: transport),
          ),
        );
        await cache.putFile(
          url,
          fromResizedCache ? _healthyPng : _brokenPng,
          fileExtension: 'png',
        );
        if (fromResizedCache) {
          await cache.putFile(
            url,
            _brokenPng,
            key: resizedKey,
            fileExtension: 'png',
          );
        }
        await cache.putFile(url, _healthyPng, key: otherSizeKey);
        return cache;
      });
      expect(cache, isNotNull);

      try {
        await tester.runAsync(
          () => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 300,
                  height: 300,
                  child: ReaderIllustration(
                    image: ChapterImage(url: url),
                    cacheManager: cache,
                    maxDecodeWidth: width,
                    maxDecodeHeight: height,
                  ),
                ),
              ),
            ),
          ),
        );

        final retry = find.text('重试插图');
        await _waitFor(tester, () => retry.evaluate().isNotEmpty);
        expect(requests, 0);
        await tester.runAsync(() => tester.tap(find.text('复制诊断')));
        await _waitFor(tester, () => find.text('已复制诊断').evaluate().isNotEmpty);
        expect(copied, contains(AppBuildInfo.label));
        expect(copied, contains('尝试次数：1'));
        expect(copied, contains('地址后缀提示：PNG'));
        expect(copied, contains(fromResizedCache ? '缩放缓存：' : '原图缓存：'));
        expect(copied, contains('未过期（PNG，11 B）'));
        expect(copied, isNot(contains('sig=')));
        expect(copied, isNot(contains('images.example.test')));
        expect(copied, isNot(contains(root.path)));
        expect(requests, 0);

        await tester.runAsync(() => tester.tap(retry));
        await _waitFor(
          tester,
          () => tester
              .widgetList<RawImage>(find.byType(RawImage))
              .any((raw) => raw.image != null),
        );
        expect(requests, 1);
        expect(retry, findsNothing);

        await tester.runAsync(() async {
          final replacement = await cache!.getFileFromCache(url);
          expect(await replacement!.file.readAsBytes(), _healthyPng);
          expect(await cache.getFileFromCache(resizedKey), isNull);
          expect(await cache.getFileFromCache(otherSizeKey), isNotNull);
        });
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => cache!.dispose().timeout(const Duration(seconds: 10)),
        );
      }
    });
  }

  testWidgets('retry recovers a corrupt illustration in e-ink mode', (
    tester,
  ) async {
    final previousEink = einkModeNotifier.value;
    einkModeNotifier.value = true;
    addTearDown(() => einkModeNotifier.value = previousEink);

    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    const url = 'https://images.example.test/eink_corrupt.png?sig=test';
    final messenger = tester.binding.defaultBinaryMessenger;
    final root = Directory.systemTemp.createTempSync('fqapp_reader_eink_');
    messenger.setMockMethodCallHandler(pathProvider, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await root.delete(recursive: true);
    });

    var requests = 0;
    final transport = MockClient((request) async {
      expect(request.url.toString(), url);
      requests++;
      return http.Response.bytes(
        _healthyPng,
        200,
        headers: {'content-type': 'image/png'},
      );
    });
    addTearDown(transport.close);

    final cache = await tester.runAsync(() async {
      final cache = PosterCache.withConfig(
        Config(
          'test_eink_images',
          repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
          fileService: HttpFileService(httpClient: transport),
        ),
      );
      await cache.putFile(url, _brokenPng, fileExtension: 'png');
      return cache;
    });
    expect(cache, isNotNull);

    try {
      await tester.runAsync(
        () => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 300,
                height: 300,
                child: ReaderIllustration(
                  image: const ChapterImage(url: url),
                  cacheManager: cache,
                  maxDecodeWidth: 128,
                  maxDecodeHeight: 256,
                ),
              ),
            ),
          ),
        ),
      );

      final retry = find.text('重试插图');
      await _waitFor(tester, () => retry.evaluate().isNotEmpty);
      expect(requests, 0);

      await tester.runAsync(() => tester.tap(retry));
      await _waitFor(
        tester,
        () => tester
            .widgetList<RawImage>(find.byType(RawImage))
            .any((raw) => raw.image != null),
      );
      expect(requests, 1);
      expect(retry, findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => cache!.dispose().timeout(const Duration(seconds: 10)),
      );
    }
  });

  test(
    'diagnostics degrades on cache Error, detects MIAF AVIF and safe suffix',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final root = Directory.systemTemp.createTempSync('fqapp_diag_');
      messenger.setMockMethodCallHandler(pathProvider, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(pathProvider, null);
        await root.delete(recursive: true);
      });

      final avifBytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18, // box size = 24
        0x66, 0x74, 0x79, 0x70, // 'ftyp'
        0x6d, 0x69, 0x66, 0x31, // major 'mif1'
        0x00, 0x00, 0x00, 0x00, // minor version
        0x61, 0x76, 0x69, 0x66, // compatible 'avif'
        0x00, 0x00, 0x00, 0x00,
      ]);
      final cache = PosterCache.withConfig(
        Config(
          'test_diag_avif',
          repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
        ),
      );
      try {
        const avifUrl = 'https://images.example.test/v1.0/png';
        await cache.putFile(avifUrl, avifBytes, fileExtension: 'avif');
        final report = await illustrationDiagnostics(
          url: avifUrl,
          error: StateError('secret /tmp/path?sig=1'),
          timedOut: false,
          attempt: 1,
          heifBridge: false,
          cache: cache,
        );
        expect(report, contains('地址后缀提示：未知'));
        expect(report, contains('原图缓存：未过期（AVIF，24 B）'));
        expect(report, isNot(contains('secret')));
        expect(report, isNot(contains('images.example.test')));
        expect(report, isNot(contains(root.path)));
      } finally {
        await cache.dispose();
      }

      final failingReport = await illustrationDiagnostics(
        url: 'png',
        error: null,
        timedOut: true,
        attempt: 2,
        heifBridge: false,
        cache: _ThrowingCacheManager(),
      );
      expect(failingReport, contains('阶段：等待首帧超时'));
      expect(failingReport, contains('地址后缀提示：未知'));
      expect(failingReport, contains('原图缓存：无法检查'));
    },
  );

  testWidgets(
    'retry opens a fresh HTTP request after PosterCacheFileService times out',
    (tester) async {
      final savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = savedOverrides);

      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      final root = Directory.systemTemp.createTempSync('fqapp_reader_timeout_');
      messenger.setMockMethodCallHandler(pathProvider, (_) async => root.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(pathProvider, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        await root.delete(recursive: true);
      });

      final stalled = Completer<void>();
      var requests = 0;
      final server = (await tester.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      addTearDown(() async {
        if (!stalled.isCompleted) stalled.complete();
        await server.close(force: true);
      });
      server.listen((request) async {
        requests++;
        if (requests == 1) {
          await stalled.future;
          return;
        }
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(_healthyPng);
        await request.response.close();
      });

      final cache = await tester.runAsync(() async {
        return PosterCache.withConfig(
          Config(
            'test_timeout_retry',
            repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
            fileService: PosterCacheFileService(
              responseTimeout: const Duration(milliseconds: 300),
              chunkTimeout: const Duration(milliseconds: 300),
            ),
          ),
        );
      });
      expect(cache, isNotNull);

      final url = 'http://127.0.0.1:${server.port}/slow.png';
      try {
        await tester.runAsync(
          () => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 300,
                  height: 300,
                  child: ReaderIllustration(
                    image: ChapterImage(url: url),
                    cacheManager: cache,
                    maxDecodeWidth: 128,
                    maxDecodeHeight: 256,
                  ),
                ),
              ),
            ),
          ),
        );

        final retry = find.text('重试插图');
        await _waitFor(tester, () => retry.evaluate().isNotEmpty);
        expect(requests, 1);

        await tester.runAsync(() => tester.tap(find.text('复制诊断')));
        await _waitFor(tester, () => find.text('已复制诊断').evaluate().isNotEmpty);
        expect(copied, contains('阶段：下载超时'));

        await tester.runAsync(() => tester.tap(retry));
        await _waitFor(
          tester,
          () => tester
              .widgetList<RawImage>(find.byType(RawImage))
              .any((raw) => raw.image != null),
        );
        expect(requests, 2);
        expect(retry, findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => cache!.dispose().timeout(const Duration(seconds: 10)),
        );
      }
    },
  );
}

class _ThrowingCacheManager extends Fake implements BaseCacheManager {
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    throw StateError('closed repository');
  }
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  final timer = Stopwatch()..start();
  while (!ready() && timer.elapsed < const Duration(seconds: 8)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}
